import Foundation
import Observation
import AppKit
import DIShared
import CryptoKit
import CompanionShared

// MARK: - Session Grouping & Filtering

enum SessionGrouping: String, CaseIterable, Identifiable {
    case none
    case agentType
    case workspace
    case status
    case date

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return L10n.groupNone
        case .agentType: return L10n.groupAgentType
        case .workspace: return L10n.groupWorkspace
        case .status: return L10n.groupStatus
        case .date: return L10n.groupDate
        }
    }
}

enum SessionFilter: Equatable {
    case all
    case agentType(AgentType)
    case status(SessionStatus)
    case text(String)

    static func == (lhs: SessionFilter, rhs: SessionFilter) -> Bool {
        switch (lhs, rhs) {
        case (.all, .all): return true
        case (.agentType(let a), .agentType(let b)): return a == b
        case (.status(let a), .status(let b)): return a == b
        case (.text(let a), .text(let b)): return a == b
        default: return false
        }
    }
}

struct SessionGroup: Identifiable {
    let id: String
    let title: String
    let sessions: [AgentSession]
}

// MARK: - SessionManager

// SourceKit 的惰性跨模块索引会省略宏合成的协议声明。显式声明供 SwiftUI 测试目标使用。
@Observable
@MainActor
final class SessionManager: Observable {
    private enum ApprovalGraphSessionResolution {
        case success(AgentSession)
        case failure(ApprovalGraphResponsePayload)
    }

    /// PreToolUse 到达后暂存的工具意图。PermissionRequest 本身没有 tool_use_id，
    /// 只能用 session + tool + tool_input 哈希 + agent_id 找唯一对应的前置调用。
    private struct ToolIntent {
        let tool: String
        let inputHash: String
        let agentID: String?
        let toolCallID: String
        let timestamp: Date
    }
    var sessions: [AgentSession] = []
    let quickReply = QuickReplyController()
    @ObservationIgnored private var copilotDeliveries: [String: TimeInterval] = [:]
    var selectedSessionId: String?
    var focusedInteraction: InteractionFocus?
    /// O(1) 查找索引：session ID → sessions 数组下标
    private var sessionIndex: [String: Int] = [:]
    /// 缓存 mirrored session 后缀，避免重复字符串解析
    private var suffixCache: [String: String] = [:]
    /// 预计算 subagent 关系：parentId → [childSession]
    private var subagentMap: [String: [AgentSession]] = [:]
    /// 原生后台 hook 可能在退出后迟到；关闭记录必须比 UI 会话存活更久。
    private var closedDeepSeekSessionIDs: Set<String> = []
    private var closedAmazonQWrapperIDs: Set<String> = []
    var audioEngine: AudioEngine?
    var persistenceManager: SessionPersistenceManager?
    /// 测试可注入临时快照存储；正式运行默认落到 `~/.xisland`。
    @ObservationIgnored var approvalMapSnapshotStore: ApprovalContextMapSnapshotStore?
    /// MCP 写入的显式任务图；与审批决定、文件操作完全分离。
    private(set) var approvalGraphDocuments: [String: ApprovalGraphDocument] = [:]
    @ObservationIgnored var approvalGraphStore: ApprovalGraphStore? = ApprovalGraphStore.defaultStore()
    /// 本地审批决定账本；测试可注入临时文件，隔离运行默认不落盘。
    @ObservationIgnored var approvalAuditStore: ApprovalAuditStore?
    @ObservationIgnored private var approvalAuditCache: [String: [ApprovalAuditRecord]] = [:]
    /// 每个会话最多保留 12 个尚未完成的 PreToolUse 关联线索，10 分钟后自动失效。
    @ObservationIgnored private var recentToolIntents: [String: [ToolIntent]] = [:]
    private static let maxToolIntents = 12
    private static let toolIntentTTL: TimeInterval = 10 * 60
    @ObservationIgnored private var loadedApprovalGraphSessions: Set<String> = []
    @ObservationIgnored private var approvalGraphLoadErrors: [String: String] = [:]
    @ObservationIgnored var onIntegrationActivity: ((AgentType) -> Void)?
    @ObservationIgnored var onTaskAttention: ((TaskAttentionEvent) -> Void)?
    @ObservationIgnored private var taskAttentionEvents: [String: [TaskAttentionEvent.Kind: TaskAttentionEvent]] = [:]
    @ObservationIgnored private var planAttentionNativeIDs: [String: (requestID: UUID, nativeID: String)] = [:]
    private(set) var unsavedSessionIDs: Set<String> = []
    @ObservationIgnored private var unsavedKimiBackgroundTasks: [String: [String: DINativeBackgroundTask]] = [:]
    /// 诊断回执计数；包含被忽略的消息，只在处理和真实持久化完成后递增。
    @ObservationIgnored private(set) var handledMessageCount: UInt64 = 0
    private struct PersistenceCommand {
        let write: @MainActor () async -> Bool
        let complete: @MainActor (Bool) -> Void
    }
    private struct PersistenceOperation {
        let reduce: @MainActor () -> Void
        let complete: (@MainActor () -> Void)?
        let replySessionID: String?
    }
    @ObservationIgnored private var persistenceOperations: [PersistenceOperation?] = []
    @ObservationIgnored private var persistenceOperationHead = 0
    @ObservationIgnored private var persistenceOperationTask: Task<Void, Never>?
    @ObservationIgnored private var collectedPersistenceCommands: [PersistenceCommand]?
    @ObservationIgnored private var pendingCheckpointCounts: [String: Int] = [:]
    @ObservationIgnored private var queuedReplyUpdates: [String: Int] = [:]
    @ObservationIgnored private var acceptsPersistenceOperations = true
    @ObservationIgnored private var isLicenseSuspended = false
    @ObservationIgnored private var museObservationGeneration: UInt64 = 0
    @ObservationIgnored private var inFlightInteractionDeliveries = 0
    @ObservationIgnored private var persistenceWaiters: [CheckedContinuation<Void, Never>] = []

    /// reducer 不跨挂起点；只有提交完成后才执行依赖耐久结果的回调。
    private func performPersistedOperation(
        allowAfterStop: Bool = false,
        replySessionID: String? = nil,
        onRejected: (() -> Void)? = nil,
        completion: (@MainActor () -> Void)? = nil,
        _ reduce: @escaping @MainActor () -> Void
    ) {
        if collectedPersistenceCommands != nil {
            reduce()
            completion?()
            return
        }
        guard acceptsPersistenceOperations || allowAfterStop else { onRejected?(); return }
        guard persistenceManager?.usesBackgroundWrites == true else {
            reduce()
            completion?()
            return
        }
        // 新提示可能正排在另一笔磁盘写入之后。收到事件即拦住对应会话的旧草稿。
        if let id = replySessionID { queuedReplyUpdates[id, default: 0] += 1 }
        persistenceOperations.append(PersistenceOperation(reduce: reduce, complete: completion, replySessionID: replySessionID))
        guard persistenceOperationTask == nil else { return }
        persistenceOperationTask = Task { [self] in
            while persistenceOperationHead < persistenceOperations.count {
                let operation = persistenceOperations[persistenceOperationHead]!
                persistenceOperations[persistenceOperationHead] = nil
                persistenceOperationHead += 1
                // UI 删除和保留期清理也使用持久化队列；恢复读取不能越过它们。
                _ = await persistenceManager?.flushPendingWrites()
                collectedPersistenceCommands = []
                if let id = operation.replySessionID, let count = queuedReplyUpdates[id] {
                    queuedReplyUpdates[id] = count > 1 ? count - 1 : nil
                }
                operation.reduce()
                let commands = collectedPersistenceCommands ?? []
                collectedPersistenceCommands = nil
                for command in commands {
                    let saved = await command.write()
                    command.complete(saved)
                }
                operation.complete?()
                // 无写入的回放也分批让出执行器，避免突发消息独占界面线程。
                if persistenceOperationHead.isMultiple(of: 32) { await Task.yield() }
            }
            persistenceOperations.removeAll()
            persistenceOperationHead = 0
            persistenceOperationTask = nil
            notifyPersistenceWaiters()
        }
    }

    func stopAcceptingPersistenceOperations() {
        acceptsPersistenceOperations = false
    }

    func resumeAcceptingPersistenceOperations() {
        isLicenseSuspended = false
        acceptsPersistenceOperations = true
    }

    /// 停止接收后，已发出的 socket 审批回执仍须进入队列并落盘。
    func drainPersistenceOperations() async -> Bool {
        while persistenceOperationTask != nil || inFlightInteractionDeliveries > 0 {
            if let task = persistenceOperationTask { await task.value }
            else { await withCheckedContinuation { persistenceWaiters.append($0) } }
        }
        let flushed = await persistenceManager?.flushPendingWrites() ?? true
        return flushed && unsavedSessionIDs.isEmpty && kimiCodeOrphanObservations.isEmpty
            && unsavedKimiBackgroundTasks.isEmpty
    }

    private func notifyPersistenceWaiters() {
        let waiters = persistenceWaiters
        persistenceWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    var currentIslandState: IslandState = .collapsed
    /// 会话分组模式，持久化到 UserDefaults
    var grouping: SessionGrouping {
        get {
            SessionGrouping(rawValue: AppPreferences.defaults.string(forKey: "sessionGrouping") ?? "") ?? .none
        }
        set {
            AppPreferences.defaults.set(newValue.rawValue, forKey: "sessionGrouping")
        }
    }
    var activeFilter: SessionFilter = .all
    var searchText: String = ""

    var bypassMode: Bool {
        get { AppPreferences.defaults.bool(forKey: "bypassMode") }
        set { AppPreferences.defaults.set(newValue, forKey: "bypassMode") }
    }

    private var kimiCodeOrphanObservations: [String: KimiCodeApprovalObservation] = [:]
    private var kimiCodeProjectionTransactions: [String: KimiCodeApprovalObservation] = [:]
    /// 与可见会话对象分离，隐藏再恢复不会丢失本次 App 已知的回合顺序。
    @ObservationIgnored private var nativeTurns: [String: (current: String?, observed: Set<String>)] = [:]

    /// Incremented to force SwiftUI to re-evaluate `visibleSessions` after linger expires.
    var visibleSessionsVersion: Int = 0
    private var cleanupTimer: Timer?
    private var workspaceObserver: Any?
    private let allowsExternalApplicationAccess: Bool
    private let captureWindowNumber: (AgentType, String) -> Int?
    private var observationLeases = ObservationLeaseLedger()
    @ObservationIgnored private var observationTimer: Timer?
    private let observationClock: () -> TimeInterval
    private let observationWallClock: () -> Date

    init(
        testConfiguration: AppTestConfiguration = .current(),
        captureWindowNumber: @escaping (AgentType, String) -> Int? = {
            TerminalJumpManager.captureFrontWindowNumber(for: $0, terminal: $1)
        },
        observationClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        observationWallClock: @escaping () -> Date = Date.init,
        approvalAuditStore: ApprovalAuditStore? = ApprovalAuditStore.defaultStore()
    ) {
        self.approvalAuditStore = approvalAuditStore
        allowsExternalApplicationAccess = !testConfiguration.isEnabled && !AppPreferences.isIsolated
        self.captureWindowNumber = captureWindowNumber
        self.observationClock = observationClock
        self.observationWallClock = observationWallClock
    }

    deinit { observationTimer?.invalidate() }

    /// Debounces the "Session complete" (`sessionEnd`) chime when assistant text arrives via `statusUpdate`
    /// (Notification hook) as well as `sessionEnd`, so streaming updates do not spam sounds.
    private var lastAssistantReplySoundAt: [String: TimeInterval] = [:]
    private let assistantReplySoundMinInterval: TimeInterval = 1.8

    var completedLingerDuration: TimeInterval {
        let val = AppPreferences.defaults.double(forKey: "completedLingerDuration")
        if val == 0 || val < 0 { return .infinity }  // 「永久」选项（兼容旧版 -1.0）
        return val
    }

    var activeSessions: [AgentSession] {
        sessions.filter { $0.status != .completed && $0.status != .observationUnavailable }
    }

    /// 主会话运行中，或主回复未确认但仍观察到子代理在运行。
    var trulyActiveSessions: [AgentSession] {
        sessions.filter { $0.status == .active || $0.status == .thinking || $0.status == .compacting
            || ($0.status == .completionUnconfirmed && $0.hasRunningSubagents) }
    }

    /// 获取指定会话的 subagent 列表（O(1) 查询）
    func subagents(of session: AgentSession) -> [AgentSession] {
        subagentMap[session.id] ?? []
    }

    /// Among sessions shown in the expanded list (`visibleSessions`), the one that most recently received a message/activity (notch-obscured island leading icon).
    var latestMessagedVisibleSession: AgentSession? {
        visibleSessions.max(by: { $0.lastActivityTime < $1.lastActivityTime })
    }

    /// 展开列表显示所有会话（含已完成），提供全局视角
    var visibleSessions: [AgentSession] {
        _ = visibleSessionsVersion
        // A5 自动隐藏只作用于展开列表；`pendingInteractionSessions` 直接读 `sessions`，
        // 保证待审批/待回答的会话永远不会被隐藏。
        let governor = SessionLifecycleGovernor.shared
        let hidden = governor.hiddenSessionIDs.union(governor.supersededSessionIDs)
        guard !hidden.isEmpty else { return sessions }
        return sessions.filter { !hidden.contains($0.id) }
    }

    /// 过滤后的会话列表：基于 activeFilter 和 searchText
    /// 手动保留/取消保留：保留的会话不受活跃时间窗口限制。
    func togglePinnedActive(sessionID: String) {
        let pinned = SessionActivityPreferences.isPinned(sessionID)
        SessionActivityPreferences.setPinned(sessionID, pinned: !pinned)
        visibleSessionsVersion += 1
    }

    var filteredSessions: [AgentSession] {
        // 搜索时绕过 A5 的显示层隐藏，保证被隐藏的会话仍能被找回（与设置页文案一致）。
        var result = searchText.isEmpty ? visibleSessions : sessions

        // 应用 activeFilter
        switch activeFilter {
        case .all:
            break
        case .agentType(let type):
            result = result.filter { $0.agentType == type || (type == .glm && $0.usesGLMModel) }
        case .status(let status):
            result = result.filter { $0.status == status }
        case .text(let text):
            let lower = text.lowercased()
            result = result.filter { session in
                session.prompt.lowercased().contains(lower)
                    || session.workspaceName.lowercased().contains(lower)
                    || session.terminal.lowercased().contains(lower)
                    || session.tokenUsage.model.lowercased().contains(lower)
            }
        }

        // 活跃窗口：默认只显示最近有对话的会话；搜索时绕过，保证旧会话仍能被找回。
        if searchText.isEmpty {
            let hours = SessionActivityPreferences.windowHours()
            let pinned = SessionActivityPreferences.pinnedIDs()
            result = result.filter {
                SessionActivityPreferences.isActive($0, windowHours: hours, pinned: pinned)
            }
        }

        // 应用搜索文本（与 filter 交叉）
        if !searchText.isEmpty {
            let lower = searchText.lowercased()
            result = result.filter { session in
                session.prompt.lowercased().contains(lower)
                    || session.workspaceName.lowercased().contains(lower)
                    || session.terminal.lowercased().contains(lower)
                    || session.tokenUsage.model.lowercased().contains(lower)
            }
        }

        // 排序：待审批 > 完成待查看 > 运行中 > 静止；同档按最近活动时间降序。
        result.sort { a, b in
            let rankA = Self.sortRank(a)
            let rankB = Self.sortRank(b)
            if rankA != rankB { return rankA < rankB }
            return a.lastActivityTime > b.lastActivityTime
        }

        // 面板展开期间使用冻结顺序：状态/时间变化不再重排，避免点击瞬间列表位移导致点错会话。
        if let frozen = frozenSessionOrder {
            let positions = Dictionary(uniqueKeysWithValues: frozen.enumerated().map { ($0.element, $0.offset) })
            result.sort { a, b in
                let positionA = positions[a.id] ?? Int.max
                let positionB = positions[b.id] ?? Int.max
                if positionA != positionB { return positionA < positionB }
                // 冻结期间出现的新会话没有位置，用最近活动时间做确定性 tie-breaker。
                return a.lastActivityTime > b.lastActivityTime
            }
        }

        return result
    }

    private var frozenSessionOrder: [String]?

    /// 面板展开时锁定列表顺序；新出现的会话排在末尾，已有会话保持原位。
    func freezeSessionOrder() {
        guard frozenSessionOrder == nil else { return }
        frozenSessionOrder = filteredSessions.map(\.id)
    }

    func unfreezeSessionOrder() {
        frozenSessionOrder = nil
    }
    var groupedSessions: [SessionGroup] {
        let sessions = filteredSessions
        switch grouping {
        case .none:
            return [SessionGroup(id: "__all__", title: "", sessions: sessions)]
        case .agentType:
            let grouped = Dictionary(grouping: sessions) { $0.agentType.rawValue }
            return grouped
                .sorted { $0.key < $1.key }
                .map { SessionGroup(id: $0.key, title: AgentType(rawValue: $0.key)?.shortName ?? $0.key, sessions: $0.value) }
        case .workspace:
            let grouped = Dictionary(grouping: sessions) { $0.workspaceName }
            return grouped
                .sorted { $0.key < $1.key }
                .map { SessionGroup(id: $0.key, title: $0.key, sessions: $0.value) }
        case .status:
            let grouped = Dictionary(grouping: sessions) { $0.status.rawValue }
            let order: [SessionStatus] = [.active, .thinking, .compacting, .waitingPermission, .waitingAnswer, .waitingPlanReview, .idle, .completionUnconfirmed, .completed, .error, .observationUnavailable]
            return order.compactMap { status in
                guard let items = grouped[status.rawValue], !items.isEmpty else { return nil }
                return SessionGroup(id: status.rawValue, title: status.displayName, sessions: items)
            }
        case .date:
            let calendar = Calendar.current
            let now = Date()
            let today = calendar.startOfDay(for: now)
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
            let weekAgo = calendar.date(byAdding: .day, value: -7, to: today)!

            var todaySessions: [AgentSession] = []
            var yesterdaySessions: [AgentSession] = []
            var weekSessions: [AgentSession] = []
            var olderSessions: [AgentSession] = []

            for session in sessions {
                let start = calendar.startOfDay(for: session.startTime)
                if calendar.compare(start, to: today, toGranularity: .day) == .orderedSame {
                    todaySessions.append(session)
                } else if calendar.compare(start, to: yesterday, toGranularity: .day) == .orderedSame {
                    yesterdaySessions.append(session)
                } else if start >= weekAgo {
                    weekSessions.append(session)
                } else {
                    olderSessions.append(session)
                }
            }

            var groups: [SessionGroup] = []
            if !todaySessions.isEmpty {
                groups.append(SessionGroup(id: "today", title: L10n.dateGroupToday, sessions: todaySessions))
            }
            if !yesterdaySessions.isEmpty {
                groups.append(SessionGroup(id: "yesterday", title: L10n.dateGroupYesterday, sessions: yesterdaySessions))
            }
            if !weekSessions.isEmpty {
                groups.append(SessionGroup(id: "thisWeek", title: L10n.dateGroupThisWeek, sessions: weekSessions))
            }
            if !olderSessions.isEmpty {
                groups.append(SessionGroup(id: "older", title: L10n.dateGroupOlder, sessions: olderSessions))
            }
            return groups
        }
    }

    func startCleanupTimer() {
        guard !isLicenseSuspended else { return }
        cleanupTimer?.invalidate()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cleanupStaleSessions()
                self?.checkProcessesAlive()
            }
        }
        observeAppTermination()
        startObservationTimerIfNeeded()
    }

    /// 授权失效时停止监控并取消未处理交互，保留历史与已接受的持久化写入。
    func suspendForLicense() {
        isLicenseSuspended = true
        quickReply.reset()
        copilotDeliveries.removeAll()
        for session in sessions { session.quickReplyTarget = nil }
        endMuseObservation()
        stopAcceptingPersistenceOperations()
        cleanupTimer?.invalidate()
        cleanupTimer = nil
        observationTimer?.invalidate()
        observationTimer = nil
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }
        for session in sessions { cancelPendingInteractions(session) }
    }

    // MARK: - Desktop App Termination

    private func observeAppTermination() {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleId = app.bundleIdentifier else { return }
            Task { @MainActor in
                self?.handleAppTerminated(bundleId: bundleId)
            }
        }
    }

    func handleAppTerminated(bundleId: String) {
        guard let agentType = AgentType.fromBundleId(bundleId) else { return }
        handleDeadAgents([agentType])
    }

    // MARK: - CLI Process Checking

    private func checkProcessesAlive() {
        let checks = cliProcessChecks()
        guard !checks.isEmpty else { return }

        Task.detached(priority: .utility) { [checks] in
            let deadAgents = checks.compactMap { check -> AgentType? in
                let (agentType, names) = check
                guard Self.isAnyProcessRunning(names: names) == false else { return nil }
                return agentType
            }
            guard !deadAgents.isEmpty else { return }
            await MainActor.run {
                AppDelegate.shared?.sessionManager.handleDeadAgents(deadAgents)
            }
        }
    }

    @MainActor
    func checkProcessesAlive(processStatus: @escaping @Sendable ([String]) -> Bool?) {
        let checks = cliProcessChecks()
        let deadAgents = checks.compactMap { check -> AgentType? in
            let (agentType, names) = check
            return processStatus(names) == false ? agentType : nil
        }
        handleDeadAgents(deadAgents)
    }

    private func cliProcessChecks() -> [(AgentType, [String])] {
        activeSessions
            .filter { !$0.agentType.isDesktopApp && !$0.agentType.processNames.isEmpty }
            .reduce(into: [(AgentType, [String])]()) { result, session in
                if !result.contains(where: { $0.0 == session.agentType }) {
                    result.append((session.agentType, session.agentType.processNames))
                }
            }
    }

    private func handleDeadAgents(_ deadAgents: [AgentType]) {
        performPersistedOperation { [self] in handleDeadAgentsImmediately(deadAgents) }
    }

    private func handleDeadAgentsImmediately(_ deadAgents: [AgentType]) {
        guard !deadAgents.isEmpty else { return }

        for agentType in deadAgents {
            for session in activeSessions where session.agentType == agentType {
                if agentType == .muse && session.status == .error { continue }
                markObservationUnavailable(session)
            }
        }

        selectNextInteraction()
        reSelectIfCurrentCompleted()
        scheduleLingerCleanup()
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    /// If the currently selected session has been completed, pick the next active session.
    private func reSelectIfCurrentCompleted() {
        guard let sid = selectedSessionId,
              let status = sessions.first(where: { $0.id == sid })?.status,
              status == .completed || status == .observationUnavailable
        else { return }
        selectedSessionId = activeSessions.first?.id
    }

    /// 检测失败时返回 nil，不能把无法查询进程当成确认退出。
    private nonisolated static func isAnyProcessRunning(names: [String]) -> Bool? {
        var detectionFailed = false
        for name in names {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            task.arguments = ["-x", name]
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            do {
                try task.run()
                task.waitUntilExit()
                guard task.terminationReason == .exit else {
                    detectionFailed = true
                    continue
                }
                if task.terminationStatus == 0 { return true }
                if task.terminationStatus != 1 { detectionFailed = true }
            } catch {
                detectionFailed = true
            }
        }
        return detectionFailed ? nil : false
    }

    func cleanupStaleSessions() {
        performPersistedOperation { [self] in cleanupStaleSessionsImmediately() }
    }

    private func cleanupStaleSessionsImmediately() {
        expireObservationSources()
        expirePermissionLeases()
        reSelectIfCurrentCompleted()
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
        purgeOrphanedCacheEntries()
    }

    /// hook 的 `PermissionRequest` 超时是 300 秒；bridge 退出后 socket 不会回传
    /// “已超时”，岛上的卡片必须靠自己的租约释放，否则会永久悬空。
    /// 这不是探测原生提示是否已回答，只是给待审批状态一个与客户端超时对齐的上界。
    private func expirePermissionLeases(now: Date = Date()) {
        var changed = false
        for session in sessions {
            let expiredQueued = session.pendingPermissionQueue.filter { $0.expiresAt <= now }
            if !expiredQueued.isEmpty {
                expiredQueued.forEach { request in
                    recordApprovalDecision(request, session: session, decision: .expired, at: now)
                    request.cancel?()
                }
                session.pendingPermissionQueue.removeAll { $0.expiresAt <= now }
                changed = true
            }

            guard let current = session.pendingPermission, current.expiresAt <= now else { continue }
            recordApprovalDecision(current, session: session, decision: .expired, at: now)
            current.cancel?()
            session.pendingPermission = nil
            promoteQueuedPermissionIfNeeded(session)
            if session.pendingPermission == nil {
                session.status = session.pendingQuestion != nil ? .waitingAnswer
                    : session.pendingPlanReview != nil ? .waitingPlanReview : .active
            }
            changed = true
        }

        guard changed else { return }
        selectNextInteraction()
        publishToCompanion()
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    /// 面板排序档位：0 出错、1–3 待审批、4 完成待查看、5–7 运行中、8–9 静止。
    /// `completed` 需按 `completionNeedsReview` 区分「待查看」与「已看完」，不能只看状态枚举。
    private static func sortRank(_ session: AgentSession) -> Int {
        switch session.status {
        case .error: return 0
        case .waitingPermission: return 1
        case .waitingAnswer: return 2
        case .waitingPlanReview: return 3
        case .completionUnconfirmed: return 4
        case .completed: return session.completionNeedsReview ? 4 : 9
        case .active: return 5
        case .thinking: return 6
        case .compacting: return 7
        case .idle: return 8
        case .observationUnavailable: return 10
        }
    }

    var selectedSession: AgentSession? {        guard let id = selectedSessionId else { return activeSessions.first }
        return sessions.first { $0.id == id }
    }

    var pendingInteractionSessions: [AgentSession] {
        sessions.filter(\.hasPendingInteraction).sorted {
            if $0.status.statusPriority != $1.status.statusPriority {
                return $0.status.statusPriority < $1.status.statusPriority
            }
            if $0.lastActivityTime != $1.lastActivityTime { return $0.lastActivityTime < $1.lastActivityTime }
            return $0.id < $1.id
        }
    }

    var hasInteraction: Bool { sessions.contains(where: \.hasPendingInteraction) }

    private struct ActivityRevision: Equatable {
        let instance: ObjectIdentifier
        let revision: UInt
    }
    @ObservationIgnored private var activityRevisions: [ActivityRevision] = []
    @ObservationIgnored private var activityCache: [(session: AgentSession, event: ToolEvent)] = []
    @ObservationIgnored private(set) var activitySelectionCount = 0

    var recentActivityEvents: [(session: AgentSession, event: ToolEvent)] {
        let current = sessions.map { ActivityRevision(instance: ObjectIdentifier($0), revision: $0.activityRevision) }
        if current != activityRevisions {
            activityCache = RecentActivitySelection.latest(in: sessions)
            activityRevisions = current
            activitySelectionCount += 1
        }
        return activityCache
    }

    var protectsInteraction: Bool {
        // 只读接入的等待也需要留在屏幕上；这不代表可以在岛内执行原端审批。
        sessions.contains {
            $0.hasPendingInteraction || [.waitingPermission, .waitingAnswer, .waitingPlanReview].contains($0.status)
        }
    }

    var prioritizedInteractionSession: AgentSession? {
        if let focus = focusedInteraction,
           let session = sessions.first(where: { $0.id == focus.sessionID }),
           requestID(in: session, kind: focus.kind) == focus.requestID { return session }
        return pendingInteractionSessions.first
    }

    func focusInteraction(session: AgentSession, kind: InteractionKind, requestID: UUID? = nil) {
        guard let id = self.requestID(in: session, kind: kind), requestID == nil || requestID == id else { return }
        focusedInteraction = InteractionFocus(sessionID: session.id, kind: kind, requestID: id)
        selectedSessionId = session.id
        switch kind {
        case .permission: currentIslandState = .permission(session.id)
        case .question: currentIslandState = .question(session.id)
        case .plan: currentIslandState = .planReview(session.id)
        }
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    private func requestID(in session: AgentSession, kind: InteractionKind) -> UUID? {
        switch kind {
        case .permission: return session.pendingPermission?.id
        case .question: return session.pendingQuestion?.id
        case .plan: return session.pendingPlanReview?.id
        }
    }

    @discardableResult
    func handleInteractionShortcut(_ key: String) -> Bool {
        selectNextInteraction()
        guard let focus = focusedInteraction,
              let session = sessions.first(where: { $0.id == focus.sessionID }) else { return false }
        switch (focus.kind, key) {
        case (.permission, "y"), (.permission, "n"):
            submitPermission(session: session, approved: key == "y", requestID: focus.requestID)
        case (.plan, "y"), (.plan, "n"):
            let draft = session.pendingPlanReview?.state.draftFeedback ?? ""
            respondToPlan(session: session, approved: key == "y", feedback: draft.isEmpty ? nil : draft,
                          requestID: focus.requestID)
        case (.question, "1"), (.question, "2"), (.question, "3"):
            guard let digit = Int(key), let question = session.pendingQuestion,
                  question.options.indices.contains(digit - 1) else { return false }
            if question.allowsMultipleAnswers {
                guard question.state.canSubmit else { return false }
                let option = question.options[digit - 1]
                if question.state.selectedAnswers.contains(option) { question.state.selectedAnswers.remove(option) }
                else { question.state.selectedAnswers.insert(option) }
            } else {
                answerQuestion(session: session, answer: question.options[digit - 1], requestID: focus.requestID)
            }
        default: return false
        }
        return true
    }

    func collapseFocusedInteractionDetail() -> Bool {
        guard let focus = focusedInteraction,
              let session = sessions.first(where: { $0.id == focus.sessionID }) else { return false }
        let state: InteractionRequestState?
        switch focus.kind {
        case .permission: state = session.pendingPermission?.state
        case .question: state = session.pendingQuestion?.state
        case .plan: state = session.pendingPlanReview?.state
        }
        guard let state, state.isExpanded else { return false }
        state.isExpanded = false
        return true
    }

    private func selectNextInteraction() {
        if let focus = focusedInteraction,
           let session = sessions.first(where: { $0.id == focus.sessionID }),
           requestID(in: session, kind: focus.kind) == focus.requestID { return }
        focusedInteraction = nil
        guard let session = pendingInteractionSessions.first else { return }
        let kind: InteractionKind = session.pendingPermission != nil ? .permission
            : session.pendingQuestion != nil ? .question : .plan
        focusInteraction(session: session, kind: kind)
    }

    var diagnosticsIslandState: String {
        NotchContentView
            .diagnosticsIslandState(for: self, currentState: currentIslandState)
            .diagnosticsValue
    }

    func handleMessage(_ message: DIMessage, verifiedCursorPrompt: Bool = false) {
        performPersistedOperation(replySessionID: message.sessionId, completion: { [self] in
            handledMessageCount += 1
            AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
            // 会话状态已落盘，同步给伴端。未启用或无连接时内部直接返回，零开销。
            publishToCompanion()
        }) { [self] in handleMessageImmediately(message, verifiedCursorPrompt: verifiedCursorPrompt) }
    }

    /// Muse 文件只能提供有限的状态。不把报告正文当作命令、对话、工具或可操作的权限请求。
    func handleMuseReport(_ report: MuseTaskReport) {
        let generation = museObservationGeneration
        performPersistedOperation(completion: { [self] in
            publishToCompanion()
            AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
        }) { [self] in
            guard generation == museObservationGeneration, !isLicenseSuspended,
                  ZeroConfigManager.acceptsActivity(from: .muse) else { return }
            var message = DIMessage(type: report.state == .completed ? .sessionEnd : .statusUpdate,
                                    sessionId: report.sessionID)
            message.agentType = AgentType.muse.rawValue
            message.terminal = TerminalApp.muse.rawValue
            message.nativeEvent = "muse.report." + report.state.rawValue
            message.prompt = report.title
            message.statusIsAssistantReply = false
            message.status = report.state.label(chinese: L10n.effectiveLanguage.hasPrefix("zh"))
            message.observedState = report.state.sessionStatus.rawValue
            guard restoreArchivedSessionIfNeeded(message) else { return }
            let session = findOrCreateSession(message)
            guard session.agentType == .muse, session.status != .completed, session.status != .error else { return }
            // 任务可在监听暂停期间继续。恢复后第一份有效报告可能直接给出最终结果。
            if session.status == .observationUnavailable { _ = resumeSession(session) }
            if report.state == .completed {
                endSession(message)
            } else {
                handleStatus(message)
                persistSession(session)
            }
        }
    }

    /// 伴端同步的唯一入口。
    ///
    /// 刻意做成一个方法而不是到处直接调 `CompanionPublisher.shared.publish`：
    /// 会话变更路径不止一条（新消息、用户关闭、超时淘汰），分散调用必然会漏。
    /// 上一轮就漏了两条删除路径，导致手机上残留已消失的会话。
    func publishToCompanion() {
        CompanionPublisher.shared.publish(sessions)
        // A 类自动化共用同一个会话变更入口。router 未启动（如单元测试）时零开销。
        if ASuiteEventRouter.shared.started {
            ASuiteEventRouter.shared.sessionsDidChange(sessions)
        }
    }

    /// A5：观察型来源已报告结束、但交互仍挂起时，撤销该交互。
    ///
    /// 不删除会话、不动历史——只对「用户可能对着幽灵请求点批准」这一风险做最小处理。
    func reapStaleInteractionSessions(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var changed = false
        for session in sessions where ids.contains(session.id) {
            guard session.hasPendingInteraction else { continue }
            cancelPendingInteractions(session)
            session.status = .observationUnavailable
            session.statusText = ""
            session.lastActivityTime = Date()
            changed = true
        }
        guard changed else { return }
        selectNextInteraction()
        publishToCompanion()
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    func cancelInteractionsForDisabledSource(_ agent: AgentType) {
        guard !ZeroConfigManager.acceptsActivity(from: agent) else { return }
        for session in sessions where session.agentType == agent {
            session.quickReplyTarget = nil
            quickReply.relay.revoke(session.id)
        }
        if agent == .muse { endMuseObservation() }
        // 与切换开关同步释放当前及排队连接，不能等异步配置文件清理完成。
        let affected = sessions.filter { $0.agentType == agent && $0.hasPendingInteraction }
        reapStaleInteractionSessions(Set(affected.map(\.id)))
        var changed = false
        for session in sessions where session.agentType != agent && session.hasPendingInteraction {
            guard cancelPendingInteractions(session, from: agent) else { continue }
            restorePendingStatus(session)
            changed = true
        }
        if changed {
            selectNextInteraction()
            publishToCompanion()
            AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
        }
    }

    func endMuseObservation() {
        // 先使等待前一笔后台写入的旧报告失效，再排队收尾，避免关开之间把旧报告记作新活动。
        museObservationGeneration &+= 1
        performPersistedOperation { [self] in
            guard activeSessions.contains(where: { $0.agentType == .muse && $0.status != .error }) else { return }
            handleDeadAgentsImmediately([.muse])
            publishToCompanion()
        }
    }

    private static let pairedCompactionAgents: Set<AgentType> = [.qwen, .qoder, .grokTerminal]

    private func handleMessageImmediately(_ message: DIMessage, verifiedCursorPrompt: Bool) {
        // 历史结束事件不能关闭新一轮活动或重新制造待查看完成。
        if message.type == .sessionEnd, message.nativeMessageReplay == true { return }
        if !message.hasObservationMetadata, sessionById(message.sessionId)?.sourceInstanceId != nil { return }
        if !message.hasObservationMetadata, message.type == .subagentStart || message.type == .subagentEnd,
           let parent = message.parentSessionId, sessionById(parent)?.sourceInstanceId != nil { return }
        let sourceAgent = resolvedAgentType(for: message)
        guard sourceAgent != .muse else { return } // 仅接收本地专用目录的类型化报告。
        var message = message
        if sourceAgent == .codex, message.type == .sessionStart, let prompt = message.prompt {
            // 兼容仍发送原始包装的旧桥接；在创建会话、追加历史和保存之前处理。
            message.prompt = CodexPromptText.normalized(prompt)
        }
        if sourceAgent == .amazonQ, message.sessionId.hasPrefix("amazonq-wrapper-") {
            if closedAmazonQWrapperIDs.contains(message.sessionId) { return }
            if message.nativeEvent == "amazonq_wrapper_end" { closedAmazonQWrapperIDs.insert(message.sessionId) }
        }
        guard ZeroConfigManager.acceptsActivity(from: sourceAgent, message: message) else { return }
        if sourceAgent == .copilotCli, let key = message.nativeDeliveryID, key.utf8.count == 44 {
            let now = ProcessInfo.processInfo.systemUptime
            if let last = copilotDeliveries[key], now - last < 5 { return }
            if copilotDeliveries.count >= 256 {
                copilotDeliveries = copilotDeliveries.filter { now - $0.value < 5 }
                if copilotDeliveries.count >= 256, let oldest = copilotDeliveries.min(by: { $0.value < $1.value }) {
                    copilotDeliveries.removeValue(forKey: oldest.key)
                }
            }
            copilotDeliveries[key] = now
        }
        if message.nativeEvent == "PostCompact", Self.pairedCompactionAgents.contains(sourceAgent),
           sessionById(message.sessionId) == nil { return }
        if sourceAgent == .cursor {
            let known = nativeTurns[message.sessionId]
            if message.nativeEvent == "beforeSubmitPrompt", let turn = message.nativeTurnId,
               known?.observed.contains(turn) == true { return }
            if message.nativeEvent == "stop" {
                if let state = (sessionById(message.sessionId) ?? sessionMatchingMirror(of: message))?.status,
                   state == .completed || state == .observationUnavailable { return }
                if let turn = message.nativeTurnId, let known, known.current != turn,
                   known.current != nil || known.observed.contains(turn) { return }
            }
        }
        if sourceAgent == .hermes, let turn = message.nativeTurnId,
           let known = nativeTurns[message.sessionId], known.current != turn {
            // 仅新提示能建立下一轮。旧轮的完成、中断和工具回执不得更改当前任务。
            guard message.nativeEvent == "pre_llm_call", !known.observed.contains(turn) else { return }
        }
        if message.hasObservationMetadata {
            expireObservationSources()
            switch observationLeases.accept(message, now: observationClock(), wallTime: observationWallClock()) {
            case .rejected: return
            case .ended(let source):
                endObservation(source)
                return
            case .heartbeat:
                startObservationTimerIfNeeded()
                return
            case .event:
                startObservationTimerIfNeeded()
            }
        }
        if resolvedAgentType(for: message) == .deepseek, let nativeEvent = message.nativeEvent {
            if nativeEvent == "session_start" {
                closedDeepSeekSessionIDs.remove(message.sessionId)
            } else if nativeEvent == "session_end" {
                closedDeepSeekSessionIDs.insert(message.sessionId)
            } else if closedDeepSeekSessionIDs.contains(message.sessionId) {
                return
            }
        }

        if handleKimiCodeBackgroundTask(message) || handleKimiCodeApprovalObservation(message) {
            AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
            return
        }

        if resolvedAgentType(for: message) == .codex,
           message.nativeEvent == "UserPromptSubmit", let turnID = message.nativeTurnId,
           let known = nativeTurns[message.sessionId],
           known.current != turnID, known.observed.contains(turnID) { return }

        if isCodexTurnObservation(message) {
            // 结果观察不能重建历史会话；未见当前回合时也不猜测事件归属。
            guard let session = sessionById(message.sessionId), let turnID = message.nativeTurnId,
                  !session.hasPendingInteraction,
                  ![SessionStatus.completed, .observationUnavailable, .error,
                    .waitingPermission, .waitingAnswer, .waitingPlanReview].contains(session.status) else { return }
            if message.nativeEvent == "PreCompact" {
                // 压缩开始本身就是活动证据，不要求伪造一个先行的用户提示。
                // 只拒绝本次运行已见过且被新回合取代的 ID；跨重启的未知 ID 无法排序。
                if let known = nativeTurns[session.id], known.current != turnID,
                   known.observed.contains(turnID) { return }
            } else if nativeTurns[session.id]?.current != turnID { return }
        }

        guard restoreArchivedSessionIfNeeded(message) else {
            AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
            return
        }
        if shouldIgnoreMirroredSession(message) {
            return
        }
        if sourceAgent == .claudeCode,
           ["Stop", "SubagentStop"].contains(message.nativeEvent ?? ""),
           message.nativeMessageReplay != true {
            resolvePermissionsOnClaudeTurnEnd(message)
        }

        let tracksKimiApproval = isKimiCodeMessage(message)
            || sessionById(message.sessionId)?.kimiCodeApprovalObservation != nil
        if tracksKimiApproval, !beginKimiCodeProjection(message) { return }
        defer {
            if tracksKimiApproval { finishKimiCodeProjection(message) }
        }

        switch message.type {
        case .sessionStart:
            startSession(message)
        case .sessionEnd:
            endSession(message)
        case .toolStart:
            handleToolStart(message)
        case .toolComplete:
            handleToolComplete(message)
        case .statusUpdate, .progress:
            handleStatus(message)
        case .subagentStart:
            handleSubagentStart(message)
        case .subagentEnd:
            handleSubagentEnd(message)
        case .contextCompact:
            handleContextCompact(message)
        case .recap:
            handleRecap(message)
        case .interactionResolved:
            handleInteractionResolved(message)
        default:
            break
        }

        if let session = sessionById(message.sessionId) {
            // 只有经过同一串行队列、旧回合和镜像过滤的原生新提示可以作为提交证据。
            if verifiedCursorPrompt, session.agentType == .cursor, session.status == .active {
                quickReply.relay.observeCursorPrompt(message)
            }
            rememberNativeTurn(message, session: session)
        }

        if message.hasObservationMetadata, let session = sessionById(message.sessionId) {
            session.sourceNamespace = message.sourceNamespace
            session.sourceInstanceId = message.sourceInstanceId
            session.nativeTaskId = message.nativeTaskId
        }

        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    private func isKimiCodeMessage(_ message: DIMessage) -> Bool {
        resolvedAgentType(for: message) == .kimi && message.nativeEvent?.hasPrefix("kimi_code.") == true
    }

    /// 只由消息的接受分支调用；历史加载和默认来源推断不能证明客户端已接通。
    private func reportIntegrationActivity(_ message: DIMessage, session: AgentSession) {
        guard message.nativeMessageReplay != true, session.status != .observationUnavailable else { return }
        let identifiers = [message.sessionId, message.nativeTurnId, message.nativeMessageId, message.nativeAgentId,
                           message.nativeRequestId].compactMap { $0 }
        guard identifiers.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }) else { return }
        let source: AgentType?
        if let explicit = message.agentType { source = AgentType.from(explicit) }
        else {
            source = message.sessionId.split(separator: "-", maxSplits: 1).first
                .flatMap { AgentType(rawValue: String($0)) }
        }
        guard let source, source.isSupported, source != .glm else { return }
        let agent = resolvedAgentType(for: message)
        guard agent == session.agentType else { return }
        if agent == .codex, let turn = message.nativeTurnId, let known = nativeTurns[session.id],
           known.current != turn {
            let beginsNewTurn = ["UserPromptSubmit", "PreCompact"].contains(message.nativeEvent ?? "")
                && !known.observed.contains(turn)
            guard beginsNewTurn else { return }
        }
        if session.agentType.quickReplyCapability == .send {
            updateQuickReplyTarget(message, session: session)
        }
        onIntegrationActivity?(agent)
    }

    private func updateQuickReplyTarget(_ message: DIMessage, session: AgentSession) {
        // Claude 的 idle_prompt 与 OpenCode 重复的 idle 回执都不代表新回合。
        if let previous = session.quickReplyTarget, !session.hasPendingInteraction,
           previous.agent == session.agentType, previous.directory == session.workingDirectory {
            if message.observedState == "idle", message.type == .statusUpdate { return }
            // SessionEnd 可能没有 turn_id。沿用刚核对的 Stop，不能扩大到任意最新回合。
            if message.type == .sessionEnd, message.quickReply?.kind == .resumable,
               message.quickReply?.nativeID == previous.nativeID, message.workingDir == previous.directory,
               message.nativeTurnId == nil || message.nativeTurnId == previous.turnID { return }
        }
        if message.type == .sessionStart || message.type == .sessionEnd || message.type == .toolStart
            || session.hasPendingInteraction || message.observedState != nil {
            if session.quickReplyTarget?.requestID != nil { quickReply.relay.revoke(session.id) }
            session.quickReplyTarget = QuickReplyTarget(message, session: session)
            session.acceptedReplyID = nil
            if session.status == .completionUnconfirmed, let target = session.quickReplyTarget,
               !(message.status ?? "").isEmpty {
                scheduleReplyAttention(target)
            }
        }
    }

    private func isCodexTurnObservation(_ message: DIMessage) -> Bool {
        resolvedAgentType(for: message) == .codex
            && ["Interrupt", "PreCompact", "PostCompact"].contains(message.nativeEvent ?? "")
    }

    private func rememberNativeTurn(_ message: DIMessage, session: AgentSession) {
        if session.agentType == .cursor && [.sessionStart, .sessionEnd].contains(message.type) {
            nativeTurns[session.id]?.current = nil
        }
        guard let turnID = message.nativeTurnId, message.nativeMessageReplay != true,
              session.agentType == resolvedAgentType(for: message) else { return }
        switch session.agentType {
        case .cursor:
            guard message.nativeEvent == "beforeSubmitPrompt" else { return }
        case .hermes:
            guard message.nativeEvent == "pre_llm_call" else { return }
        case .codex:
            // 新提示或压缩开始确认活动，其他事件只补齐首次观测。
            let event = message.nativeEvent ?? ""
            guard ["UserPromptSubmit", "PreCompact"].contains(event)
                || (nativeTurns[session.id]?.current == nil && nativeTurns[session.id]?.observed.contains(turnID) != true
                    && ["PreToolUse", "PostToolUse", "PermissionRequest", "Stop"].contains(event))
                else { return }
        default: return
        }
        nativeTurns[session.id, default: (current: turnID, observed: [])].observed.insert(turnID)
        nativeTurns[session.id]?.current = turnID
    }

    private func kimiCodeRequest(_ message: DIMessage) -> KimiCodeApprovalObservation.Request? {
        KimiCodeApprovalObservation.Request(id: message.nativeRequestId, agentID: message.nativeAgentId,
            turnID: message.nativeTurnId, toolCallID: message.toolCallId)
    }

    /// TaskStarted 和通知以任务 ID 关联，不借用模型工具 ID 或名称型子代理身份。
    private func handleKimiCodeBackgroundTask(_ message: DIMessage) -> Bool {
        guard isKimiCodeMessage(message), let task = message.nativeBackgroundTask,
              ["kimi_code.TaskStarted", "kimi_code.Notification"].contains(message.nativeEvent ?? "") else { return false }
        do {
            let visible = sessionById(message.sessionId)
            let stored = visible == nil ? try persistenceManager?.restoreSession(sessionId: message.sessionId) : nil
            let existing = visible ?? stored
            if existing == nil, persistenceManager != nil {
                unsavedKimiBackgroundTasks.removeValue(forKey: message.sessionId)
                unsavedSessionIDs.remove(message.sessionId)
            }
            if let existing {
                guard existing.agentType == .kimi, existing.sourceNamespace == message.sourceNamespace,
                      existing.sourceInstanceId == message.sourceInstanceId, existing.nativeTaskId == message.nativeTaskId else { return true }
            }
            var observation = existing?.kimiCodeApprovalObservation
                ?? KimiCodeApprovalObservation(baseStatus: existing?.status ?? .idle, baseStatusText: existing?.statusText ?? "")
            if let orphan = try loadKimiCodeOrphan(message.sessionId) {
                observation.merge(orphan)
                if existing == nil, orphan.baseStatus == .completed { observation.endSession() }
            }
            mergeUnsavedKimiBackgroundTasks(into: &observation, sessionID: message.sessionId)
            let previousTask = observation.backgroundTasks?[task.id]
            observation.observeBackgroundTask(task)
            guard let recorded = observation.backgroundTasks?[task.id] else { return true }
            if let existing {
                let closed = existing.status == .completed || existing.status == .observationUnavailable
                if closed { observation.markBackgroundTasksUnconfirmed() }
                existing.kimiCodeApprovalObservation = observation
                synchronizeKimiCodeBackgroundTasks(existing)
                applyKimiCodeProjection(existing)
                // 已在历史中的结束事实只更新历史；正在运行的新任务才能重新显示会话。
                if visible == nil, !closed, recorded.kind == "agent", recorded.status == "running" {
                    sessions.append(existing)
                    updateIndexForAppend(existing, at: sessions.count - 1)
                }
                persistSession(existing) { [self, existing] saved in
                    if !saved, visible == nil {
                        // 命令持有隐藏对象直到提交结束，失败事实随后保留供重试。
                        unsavedKimiBackgroundTasks[existing.id] = existing.kimiCodeApprovalObservation?.backgroundTasks ?? [:]
                    }
                }
                let handled = recorded.kind == "agent" || visible == nil || closed
                if handled, !closed, sessionById(existing.id) != nil, previousTask != recorded {
                    reportIntegrationActivity(message, session: existing)
                }
                return handled
            }
            if recorded.status != "running" || observation.baseStatus == .completed {
                persistKimiCodeOrphan(observation, sessionID: message.sessionId)
                return true
            }
            if recorded.kind != "agent" {
                persistKimiCodeOrphan(observation, sessionID: message.sessionId)
                return false
            }
            let session = findOrCreateSession(message)
            observation.baseStatus = session.status
            session.kimiCodeApprovalObservation = observation
            synchronizeKimiCodeBackgroundTasks(session)
            applyKimiCodeProjection(session)
            persistSession(session)
            reportIntegrationActivity(message, session: session)
        } catch {
            print("[SessionManager] Kimi background task facts could not be loaded: \(error.localizedDescription)")
        }
        return true
    }

    private func synchronizeKimiCodeBackgroundTasks(_ session: AgentSession) {
        let tasks = session.kimiCodeApprovalObservation?.backgroundTasks ?? [:]
        for task in tasks.values.sorted(by: { ($0.startedAtMilliseconds ?? 0, $0.id) < ($1.startedAtMilliseconds ?? 0, $1.id) }) {
            guard task.kind == "agent" else { continue }
            let eventID = KimiCodeApprovalObservation.backgroundTaskEventID(sessionID: session.id, taskID: task.id)
            let index = session.events.firstIndex { $0.id == eventID }
            let timestamp = task.startedAtMilliseconds.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date()
            // 不设置 toolCallId：它属于模型可选择的命名空间，不能用字符串前缀隔离。
            var event = index.map { session.events[$0] } ?? ToolEvent(tool: "Subagent", id: eventID, timestamp: timestamp)
            event.input = task.description
            event.isComplete = ["completed", "failed", "timed_out", "killed"].contains(task.status)
            event.completionUnconfirmed = ["lost", "unconfirmed"].contains(task.status)
            event.result = task.result ?? (event.isComplete ? "Background task: " + task.status : nil)
            if let index {
                let previous = session.events[index]
                if previous.input == event.input, previous.isComplete == event.isComplete,
                   previous.completionUnconfirmed == event.completionUnconfirmed, previous.result == event.result { continue }
                session.replaceEvent(at: index, with: event)
            }
            else { session.appendEvent(event) }
        }
        if !tasks.isEmpty, session.currentTool == "Subagent", !session.hasRunningSubagents {
            session.currentTool = session.events.last(where: { $0.isRunning })?.tool
        }
    }

    private func mergeUnsavedKimiBackgroundTasks(into observation: inout KimiCodeApprovalObservation, sessionID: String) {
        for task in (unsavedKimiBackgroundTasks[sessionID] ?? [:]).values {
            observation.observeBackgroundTask(task)
        }
    }

    /// 被动结果只更新已知事实；即使历史已归档，也不能借此恢复可见活动。
    private func handleKimiCodeApprovalObservation(_ message: DIMessage) -> Bool {
        guard isKimiCodeMessage(message), let event = message.nativeEvent else { return false }
        if event == "kimi_code.SessionHeartbeat" { return true }
        if event == "kimi_code.UserPromptSubmit", let session = sessionById(message.sessionId),
           session.status == .completed || session.status == .observationUnavailable { return true }
        let isRequest = event == "kimi_code.PermissionRequest"
        let isResult = event == "kimi_code.PermissionResult"
        let isArchivedEnd = event == "kimi_code.SessionEnd" && sessionById(message.sessionId) == nil
        guard isRequest || isResult || isArchivedEnd else { return false }
        guard message.nativeMessageReplay != true else { return true }
        do {
            let visible = sessionById(message.sessionId)
            let stored: AgentSession?
            if visible == nil { stored = try persistenceManager?.restoreSession(sessionId: message.sessionId) }
            else { stored = nil }
            let existing = visible ?? stored
            if let existing {
                guard existing.agentType == .kimi, existing.sourceNamespace == message.sourceNamespace,
                      existing.sourceInstanceId == message.sourceInstanceId, existing.nativeTaskId == message.nativeTaskId else { return true }
                let closed = existing.status == .completed || existing.status == .observationUnavailable
                if isRequest, closed { return true }
                if isArchivedEnd {
                    existing.kimiCodeApprovalObservation?.endSession()
                    synchronizeKimiCodeBackgroundTasks(existing)
                    if existing.status != .completed { existing.completionNeedsReview = true }
                    existing.status = .completed
                    existing.completedAt = existing.completedAt ?? Date()
                    persistSession(existing)
                    return true
                }
                var observation = existing.kimiCodeApprovalObservation
                    ?? KimiCodeApprovalObservation(baseStatus: existing.status, baseStatusText: existing.statusText)
                let previous = observation
                if isRequest { observation.observeRequest(kimiCodeRequest(message)) }
                else { observation.observeResult(kimiCodeRequest(message)) }
                existing.kimiCodeApprovalObservation = observation
                applyKimiCodeProjection(existing)
                if isRequest, visible == nil, observation.hasPendingApproval {
                    sessions.append(existing)
                    updateIndexForAppend(existing, at: sessions.count - 1)
                }
                persistSession(existing)
                if !closed, sessionById(existing.id) != nil, let request = kimiCodeRequest(message) {
                    let acceptedRequest = isRequest && observation.pending[request.id] == request
                        && previous.pending[request.id] != request
                    let acceptedResult = isResult && previous.pending[request.id] == request
                        && observation.resolved[request.id] == request
                    if acceptedRequest || acceptedResult { reportIntegrationActivity(message, session: existing) }
                    if acceptedRequest, existing.status == .waitingPermission, !existing.hasPendingInteraction {
                        recordTaskAttention(TaskAttentionEvent(sessionID: existing.id, kind: .permission,
                            nativeRequestID: request.id))
                    }
                }
                return true
            }
            var observation = try loadKimiCodeOrphan(message.sessionId)
                ?? KimiCodeApprovalObservation(baseStatus: .idle)
            if isArchivedEnd {
                observation.endSession()
                persistKimiCodeOrphan(observation, sessionID: message.sessionId)
                return true
            }
            if isResult {
                guard let request = kimiCodeRequest(message) else { return true }
                observation.observeResult(request)
                persistKimiCodeOrphan(observation, sessionID: message.sessionId)
                return true
            }
            guard observation.baseStatus != .completed else { return true }
            observation.observeRequest(kimiCodeRequest(message))
            // 已结束 ID 的迟到 Request 只读事实，不新建等待会话。
            guard observation.hasPendingApproval else { return true }
            let session = findOrCreateSession(message)
            session.kimiCodeApprovalObservation = observation
            applyKimiCodeProjection(session)
            persistSession(session)
            if let request = kimiCodeRequest(message), observation.pending[request.id] == request {
                reportIntegrationActivity(message, session: session)
                if session.status == .waitingPermission, !session.hasPendingInteraction {
                    recordTaskAttention(TaskAttentionEvent(sessionID: session.id, kind: .permission,
                        nativeRequestID: request.id))
                }
            }
        } catch {
            // 历史/ledger 读取失败时保留磁盘事实，不能退回空状态继续处理。
            print("[SessionManager] Kimi approval observation could not be restored: \(error.localizedDescription)")
        }
        return true
    }

    private func loadKimiCodeOrphan(_ sessionID: String) throws -> KimiCodeApprovalObservation? {
        var observation = try persistenceManager?.kimiCodeApprovalOrphan(sessionId: sessionID)
        if let cached = kimiCodeOrphanObservations[sessionID] {
            if observation == nil { observation = cached }
            else {
                observation?.merge(cached)
                if cached.baseStatus == .completed { observation?.endSession() }
            }
        }
        return observation
    }

    private func persistKimiCodeOrphan(_ observation: KimiCodeApprovalObservation, sessionID: String) {
        kimiCodeOrphanObservations[sessionID] = observation
        guard let persistenceManager else { return }
        let complete: @MainActor (Bool) -> Void = { [self] saved in
            // 较早命令不能清除本 reducer 随后记录的更新事实。
            if saved, kimiCodeOrphanObservations[sessionID] == observation {
                kimiCodeOrphanObservations.removeValue(forKey: sessionID)
            }
        }
        if collectedPersistenceCommands != nil {
            collectedPersistenceCommands?.append(PersistenceCommand(write: {
                await persistenceManager.saveKimiCodeApprovalOrphanAsync(sessionId: sessionID, observation: observation)
            }, complete: complete))
        } else {
            complete(persistenceManager.saveKimiCodeApprovalOrphan(sessionId: sessionID, observation: observation))
        }
    }

    private func beginKimiCodeProjection(_ message: DIMessage) -> Bool {
        do {
            let session = sessionById(message.sessionId)
            var observation = session?.kimiCodeApprovalObservation
                ?? KimiCodeApprovalObservation(baseStatus: session?.status ?? .idle, baseStatusText: session?.statusText ?? "")
            if let orphan = try loadKimiCodeOrphan(message.sessionId) {
                if session == nil, orphan.baseStatus == .completed {
                    // 没有历史父记录的关闭事实也需要恢复门禁；结果或通知不算新活动。
                    guard message.nativeEvent == "kimi_code.SessionStart" || message.nativeEvent == "kimi_code.TurnStarted"
                        || message.type == .toolStart || message.type == .contextCompact else { return false }
                }
                observation.merge(orphan)
            }
            mergeUnsavedKimiBackgroundTasks(into: &observation, sessionID: message.sessionId)
            kimiCodeProjectionTransactions[message.sessionId] = observation
            if let session {
                session.kimiCodeApprovalObservation = observation
                if !session.hasPendingInteraction, session.status != .completed, session.status != .observationUnavailable {
                    session.status = observation.baseStatus
                    session.statusText = observation.baseStatusText
                }
            }
            return true
        } catch {
            print("[SessionManager] Kimi approval facts could not be loaded: \(error.localizedDescription)")
            return false
        }
    }

    private func finishKimiCodeProjection(_ message: DIMessage) {
        guard var observation = kimiCodeProjectionTransactions.removeValue(forKey: message.sessionId),
              let session = sessionById(message.sessionId) else { return }
        if let current = session.kimiCodeApprovalObservation { observation.merge(current) }
        if message.nativeEvent == "kimi_code.SessionEnd" { observation.endSession() }
        if message.nativeEvent == "kimi_code.Interrupt" { observation.observeInterrupt() }
        // 提交可被其他 hook 阻断；只有 TurnStarted 等执行证据改变基础状态。
        if message.nativeEvent != "kimi_code.UserPromptSubmit", message.type != .interactionResolved {
            if !session.hasPendingInteraction {
                observation.baseStatus = session.status
                observation.baseStatusText = session.statusText
            } else if message.type == .toolStart {
                observation.baseStatus = .active
            } else if message.type == .contextCompact {
                observation.baseStatus = .compacting
            } else if let raw = message.observedState, let state = SessionStatus(rawValue: raw),
                      [.active, .idle, .completionUnconfirmed, .error].contains(state) {
                observation.baseStatus = state
                observation.baseStatusText = message.status ?? observation.baseStatusText
            }
        }
        session.kimiCodeApprovalObservation = observation
        synchronizeKimiCodeBackgroundTasks(session)
        applyKimiCodeProjection(session)
        persistSession(session)
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    private func applyKimiCodeProjection(_ session: AgentSession) {
        guard let observation = session.kimiCodeApprovalObservation,
              session.status != .completed, session.status != .observationUnavailable else { return }
        if session.hasPendingInteraction {
            session.status = session.pendingPermission != nil ? .waitingPermission
                : session.pendingQuestion != nil ? .waitingAnswer : .waitingPlanReview
            return
        }
        session.status = observation.displayedStatus ?? observation.baseStatus
        session.statusText = observation.displayedText ?? observation.baseStatusText
    }

    private func startObservationTimerIfNeeded() {
        guard !isLicenseSuspended, observationTimer == nil, observationLeases.hasLiveSources else { return }
        observationTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.expireObservationSources() }
        }
    }

    func expireObservationSources() {
        performPersistedOperation { [self] in expireObservationSourcesImmediately() }
    }

    private func expireObservationSourcesImmediately() {
        for source in observationLeases.expire(now: observationClock()) { endObservation(source) }
        if !observationLeases.hasLiveSources {
            observationTimer?.invalidate()
            observationTimer = nil
        }
    }

    private func endObservation(_ source: ObservationSource) {
        for session in sessions where session.agentType.rawValue == source.agent
            && session.sourceNamespace == source.namespace && session.sourceInstanceId == source.instance
            && session.status != .completed {
            markObservationUnavailable(session)
        }
        selectNextInteraction()
        reSelectIfCurrentCompleted()
        scheduleLingerCleanup()
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    private func markObservationUnavailable(_ session: AgentSession) {
        cancelPendingInteractions(session)
        session.status = .observationUnavailable
        session.statusText = L10n.observationInterrupted
        session.currentTool = nil
        session.observationEndedAt = session.observationEndedAt ?? observationWallClock()
        session.kimiCodeApprovalObservation?.markBackgroundTasksUnconfirmed()
        synchronizeKimiCodeBackgroundTasks(session)
        persistSession(session)
    }

    private func shouldIgnoreMirroredSession(_ message: DIMessage) -> Bool {
        guard message.type == .sessionStart || message.type == .sessionEnd,
              mirrorSource(for: message) == .claudeCode,
              let session = sessionById(message.sessionId) ?? sessionMatchingMirror(of: message) else { return false }
        return isCursorFamily(session.agentType)
    }

    /// 保留已有 IDE 与 Claude hook 的镜像兼容；IDE 之间不能仅凭相同后缀合并。
    private func isCursorFamily(_ agentType: AgentType) -> Bool {
        agentType == .cursor || agentType == .trae || agentType == .windsurf
    }

    private func mirroredSessionSuffix(from sessionId: String) -> String? {
        guard let separator = sessionId.firstIndex(of: "-") else {
            return nil
        }
        let suffix = String(sessionId[sessionId.index(after: separator)...])
        return suffix.isEmpty ? nil : suffix
    }

    private func resolvedAgentType(for message: DIMessage) -> AgentType {
        if mirrorSource(for: message) == .claudeCode,
           let mirrored = sessionById(message.sessionId) ?? sessionMatchingMirror(of: message),
           isCursorFamily(mirrored.agentType) {
            return mirrored.agentType
        }

        if let explicit = AgentType.from(message.agentType) {
            return explicit
        }

        if let prefix = message.sessionId.split(separator: "-", maxSplits: 1).first,
           let inferred = AgentType.from(String(prefix)) {
            return inferred
        }

        if let terminal = message.terminal, let app = TerminalApp.detect(from: terminal) {
            switch app {
            case .cursor:
                return .cursor
            case .windsurf:
                return .windsurf
            case .trae, .traeCn, .traeWorkCn:
                return .trae
            case .codex:
                return .codex
            default:
                break
            }
        }

        if let existing = sessions.first(where: { $0.id == message.sessionId }) {
            return existing.agentType
        }

        return .claudeCode
    }

    private func mirrorSource(for message: DIMessage) -> AgentType? {
        guard let prefix = message.sessionId.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first,
              let source = AgentType(rawValue: String(prefix)),
              source == .claudeCode || isCursorFamily(source),
              message.agentType == nil || AgentType.from(message.agentType) == source else { return nil }
        return source
    }

    /// 只有来源明确的 Claude/IDE 配对才共享后缀；Claude 先到时记录已绑定的 IDE。
    private func sessionMatchingMirror(of message: DIMessage) -> AgentSession? {
        guard let source = mirrorSource(for: message),
              let suffix = mirroredSessionSuffix(from: message.sessionId),
              sessionById(message.sessionId) == nil else { return nil }
        let matchingSuffix = sessions.filter { suffixCache[$0.id] == suffix }
        let candidates = matchingSuffix.filter { session in
            if source == .claudeCode {
                return isCursorFamily(session.agentType)
                    && session.id.hasPrefix(session.agentType.rawValue + "-")
            }
            return session.id.hasPrefix("claude_code-")
                && (session.agentType == .claudeCode || session.agentType == source)
        }
        guard candidates.count == 1, let session = candidates.first else { return nil }
        if source != .claudeCode {
            if session.agentType == .claudeCode,
               matchingSuffix.contains(where: { isCursorFamily($0.agentType) && $0.agentType != source }) {
                return nil
            }
            session.agentType = source
        }
        return session
    }

    /// 排队中的请求也要按当前开关判断，早于自动批准与恢复历史。
    private func acceptsInteraction(_ message: DIMessage) -> Bool {
        !isLicenseSuspended && message.nativeMessageReplay != true && !message.hasObservationMetadata
            && resolvedAgentType(for: message) != .muse
            && sessionById(message.sessionId)?.sourceInstanceId == nil
            && ZeroConfigManager.acceptsActivity(from: resolvedAgentType(for: message), message: message)
    }

    func handlePermissionRequest(_ message: DIMessage, delivery: InteractionDelivery? = nil, cancel: (@Sendable () -> Void)? = nil, respond: @escaping @Sendable (Bool) -> Void) {
        performPersistedOperation(replySessionID: message.sessionId, onRejected: cancel) { [self] in
            handlePermissionRequestImmediately(message, delivery: delivery, cancel: cancel, respond: respond)
        }
    }

    private func handlePermissionRequestImmediately(_ message: DIMessage, delivery: InteractionDelivery? = nil, cancel: (@Sendable () -> Void)? = nil, respond: @escaping @Sendable (Bool) -> Void) {
        // 不让已被新提示替代的回合在当前会话弹卡，也不对迟到的审批作出决定。
        if resolvedAgentType(for: message) == .codex, let turn = message.nativeTurnId,
           let known = nativeTurns[message.sessionId], known.current != turn, known.observed.contains(turn) {
            cancel?()
            return
        }
        guard acceptsInteraction(message),
              restoreArchivedSessionIfNeeded(message, activate: !bypassMode) else { cancel?(); return }
        if bypassMode {
            if let session = sessionById(message.sessionId) { rememberNativeTurn(message, session: session) }
            respond(true)
            return
        }

        let realAgent = resolvedAgentType(for: message)
        let session = findOrCreateSessionForInteraction(message)
        rememberNativeTurn(message, session: session)
        var request = PendingPermission(
            requestingAgent: realAgent,
            tool: message.tool ?? "unknown",
            description: message.permDescription ?? "",
            diff: message.diff,
            filePath: message.filePath,
            respond: respond,
            delivery: delivery,
            cancel: cancel,
            nativeRequestId: message.nativeRequestId,
            toolInput: message.toolInput,
            originAgentID: message.nativeAgentId,
            canApprove: realAgent != .cursor
        )
        request.state.sourceAgent = AgentType.from(message.agentType) ?? realAgent
        request.toolInputHash = message.toolInputHash
        request.diffPreview = PermissionDiffPreview.make(
            tool: request.tool, filePath: request.filePath, toolInput: request.toolInput)
        if let direct = message.toolCallId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !direct.isEmpty {
            request.nativeToolCallID = direct
        } else {
            request.nativeToolCallID = takeToolIntent(
                sessionID: session.id, tool: request.tool,
                inputHash: message.toolInputHash, agentID: message.nativeAgentId
            )?.toolCallID
        }
        let duplicateReminder = session.pendingPermission.map {
            Self.samePermissionRequest($0, as: request)
        } ?? false
            || session.pendingPermissionQueue.contains { Self.samePermissionRequest($0, as: request) }

        if session.pendingPermission == nil {
            let refreshCheckpoint = resumeSession(session, as: .waitingPermission)
            session.pendingPermission = request
            if refreshCheckpoint { persistSession(session) }
            selectNextInteraction()
            audioEngine?.play(.permissionRequest, session: session)
            AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)

            if !duplicateReminder {
                recordTaskAttention(TaskAttentionEvent(sessionID: session.id, kind: .permission,
                    requestID: session.pendingPermission?.id, nativeRequestID: message.nativeRequestId))
                forwardToCompanionApproval(session: session, request: request)
            }
        } else if duplicateReminder || session.pendingPermissionQueue.count >= Self.maxQueuedPermissions {
            // 重复事件和队列上限都不能再占一个阻塞 hook；关闭新连接，让客户端走自己的兜底。
            cancel?()
        } else {
            // AgentBar 的请求队列语义：后来者排队，不取消已经把 socket 阻塞住的前一个请求。
            session.pendingPermissionQueue.append(request)
            recordTaskAttention(TaskAttentionEvent(sessionID: session.id, kind: .permission,
                requestID: request.id, nativeRequestID: message.nativeRequestId))
            forwardToCompanionApproval(session: session, request: request)
            AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
        }
        if message.type == .permissionRequest,
           [message.tool, message.permDescription, message.nativeRequestId].compactMap({ $0 })
            .contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            reportIntegrationActivity(message, session: session)
        }
    }

    /// Stage-3 companion bridge (default off, env-gated): mirror the
    /// enqueued permission to mac-host so the phone can decide; the
    /// signed decision routes back by exact requestID. Island UI and
    /// native prompts remain authoritative; a dead mac-host is silent.
    private func forwardToCompanionApproval(session: AgentSession,
                                            request: PendingPermission) {
        CompanionApprovalAdapter.shared.forward(
            sessionId: session.id, request: request
        ) { [weak self, weak session] kind, text in
            guard let self = self, let session = session else { return false }
            switch kind {
            case "approve":
                guard request.canApprove else { return false }
                return self.approvePermission(session: session, requestID: request.id)
            case "deny":
                self.denyPermission(session: session, requestID: request.id,
                                    message: text)
                return true
            default:
                // modify/answer are not permission decisions; never guess.
                return false
            }
        }
    }

    func handleQuestionRequest(_ message: DIMessage, delivery: InteractionDelivery? = nil, respond: @escaping @Sendable (String) -> Void, cancel: (@Sendable () -> Void)? = nil) {
        performPersistedOperation(replySessionID: message.sessionId, onRejected: cancel) { [self] in
            handleQuestionRequestImmediately(message, delivery: delivery, respond: respond, cancel: cancel)
        }
    }

    private func handleQuestionRequestImmediately(_ message: DIMessage, delivery: InteractionDelivery? = nil, respond: @escaping @Sendable (String) -> Void, cancel: (@Sendable () -> Void)? = nil) {
        guard acceptsInteraction(message) else { cancel?(); return }
        let text = message.questionText ?? ""
        let options = message.options ?? []
        // Skip stub events (e.g. OpenCode fires a placeholder "Question" with no options
        // before the real question arrives). Close the fd so the di-bridge exits cleanly.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty && !(trimmed == "Question" && options.isEmpty
            && message.nativeRequestId == nil && message.allowsCustomAnswer != true) else {
            cancel?()
            return
        }
        let bypassesQuestion = bypassMode && message.allowsMultipleAnswers != true && options.first != nil
        guard restoreArchivedSessionIfNeeded(message, activate: !bypassesQuestion) else { cancel?(); return }
        if bypassMode, message.allowsMultipleAnswers != true, let firstOption = message.options?.first {
            respond(firstOption)
            return
        }
        let realAgent = resolvedAgentType(for: message)
        let session = findOrCreateSessionForInteraction(message)

        let duplicateReminder = session.pendingQuestion.map { previous in
            Self.sameNativeRequest(previous.nativeRequestId, message.nativeRequestId)
                && previous.requestingAgent == realAgent && previous.text == text && previous.options == options
                && previous.allowsCustomAnswer == (message.allowsCustomAnswer == true)
                && previous.allowsMultipleAnswers == (message.allowsMultipleAnswers == true)
        } ?? false
        // 相同文本不能证明是同一原生请求；缺少请求身份时也必须等待新的用户回答。
        // Close the previous question's fd when superseded by a newer event.
        session.pendingQuestion?.cancel?()
        let refreshCheckpoint = resumeSession(session, as: .waitingAnswer)
        session.pendingQuestion = PendingQuestion(
            requestingAgent: realAgent,
            text: text,
            options: options,
            respond: respond,
            cancel: cancel,
            delivery: delivery,
            nativeRequestId: message.nativeRequestId,
            allowsCustomAnswer: message.allowsCustomAnswer == true,
            allowsMultipleAnswers: message.allowsMultipleAnswers == true
        )
        session.pendingQuestion?.state.sourceAgent = AgentType.from(message.agentType) ?? realAgent
        if refreshCheckpoint { persistSession(session) }
        selectNextInteraction()
        audioEngine?.play(.question, session: session)
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)

        if !duplicateReminder {
            recordTaskAttention(TaskAttentionEvent(sessionID: session.id, kind: .question,
                requestID: session.pendingQuestion?.id, nativeRequestID: message.nativeRequestId))
        }
        if message.type == .question { reportIntegrationActivity(message, session: session) }
    }

    func handlePlanReview(_ message: DIMessage, delivery: InteractionDelivery? = nil, cancel: (@Sendable () -> Void)? = nil, respond: @escaping @Sendable (Bool, String?) -> Void) {
        performPersistedOperation(replySessionID: message.sessionId, onRejected: cancel) { [self] in
            handlePlanReviewImmediately(message, delivery: delivery, cancel: cancel, respond: respond)
        }
    }

    private func handlePlanReviewImmediately(_ message: DIMessage, delivery: InteractionDelivery? = nil, cancel: (@Sendable () -> Void)? = nil, respond: @escaping @Sendable (Bool, String?) -> Void) {
        guard acceptsInteraction(message),
              restoreArchivedSessionIfNeeded(message, activate: !bypassMode) else { cancel?(); return }
        if bypassMode {
            respond(true, nil)
            return
        }

        let realAgent = resolvedAgentType(for: message)
        let session = findOrCreateSessionForInteraction(message)
        let previousNativeID = planAttentionNativeIDs[session.id]
        let duplicateReminder = session.pendingPlanReview.map { previous in
            previousNativeID?.requestID == previous.id
                && Self.sameNativeRequest(previousNativeID?.nativeID, message.nativeRequestId)
                && previous.requestingAgent == realAgent && previous.markdown == (message.planMarkdown ?? "")
        } ?? false
        let refreshCheckpoint = resumeSession(session, as: .waitingPlanReview)
        session.pendingPlanReview?.cancel?()
        session.pendingPlanReview = PendingPlanReview(
            requestingAgent: realAgent,
            markdown: message.planMarkdown ?? "",
            respond: respond,
            delivery: delivery,
            cancel: cancel
        )
        session.pendingPlanReview?.state.sourceAgent = AgentType.from(message.agentType) ?? realAgent
        if refreshCheckpoint { persistSession(session) }
        selectNextInteraction()
        audioEngine?.play(.planReview, session: session)
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)

        if let nativeID = message.nativeRequestId, !nativeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let requestID = session.pendingPlanReview?.id {
            planAttentionNativeIDs[session.id] = (requestID, nativeID)
        } else {
            planAttentionNativeIDs.removeValue(forKey: session.id)
        }
        if !duplicateReminder {
            recordTaskAttention(TaskAttentionEvent(sessionID: session.id, kind: .planReview,
                requestID: session.pendingPlanReview?.id, nativeRequestID: message.nativeRequestId))
        }
        if message.type == .planReview,
           !(message.planMarkdown ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            reportIntegrationActivity(message, session: session)
        }
    }

    private func handleInteractionResolved(_ message: DIMessage) {
        guard let nativeRequestId = message.nativeRequestId,
              !nativeRequestId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let session = sessionById(message.sessionId) else { return }

        switch message.nativeRequestKind {
        case "permission":
            if let request = session.pendingPermission, request.nativeRequestId == nativeRequestId {
                recordApprovalDecision(request, session: session, decision: .nativeResolved)
                request.cancel?()
                session.pendingPermission = nil
                promoteQueuedPermissionIfNeeded(session)
            } else if let index = session.pendingPermissionQueue.firstIndex(where: {
                $0.nativeRequestId == nativeRequestId
            }) {
                let request = session.pendingPermissionQueue.remove(at: index)
                recordApprovalDecision(request, session: session, decision: .nativeResolved)
                request.cancel?()
            } else {
                return
            }
        case "question":
            guard let request = session.pendingQuestion, request.nativeRequestId == nativeRequestId else { return }
            request.cancel?()
            session.pendingQuestion = nil
        default:
            return
        }

        session.status = session.pendingPermission != nil ? .waitingPermission
            : session.pendingQuestion != nil ? .waitingAnswer
            : session.pendingPlanReview != nil ? .waitingPlanReview : .active
        applyKimiCodeProjection(session)
        selectNextInteraction()
        if !hasInteraction {
            switch currentIslandState {
            case .permission, .question, .planReview: currentIslandState = .collapsed
            default: break
            }
        }
        // 原端已处理的请求不再占用显示权，也不触发本地审批后的窗口切换。
        reportIntegrationActivity(message, session: session)
    }

    @discardableResult
    func approvePermission(session: AgentSession, requestID: UUID? = nil,
                           updatedInput: String? = nil) -> Bool {
        submitPermission(session: session, approved: true, requestID: requestID,
                         updatedInput: updatedInput)
    }

    /// 只对 Claude Code 的 Bash 请求开放“本会话允许完全相同命令”。
    /// 规则写入 `session` destination，不写 settings 文件；含通配符/换行的命令拒绝。
    @discardableResult
    func approvePermissionForSession(session: AgentSession, requestID: UUID? = nil) -> Bool {
        guard let request = session.pendingPermission, requestID == nil || request.id == requestID,
              request.requestingAgent == .claudeCode, request.tool == "Bash",
              request.originAgentID == nil,
              let command = PermissionInputEditing.exactBashCommand(toolInput: request.toolInput),
              let permissions = sessionBashPermissions(command: command) else { return false }
        return submitPermission(session: session, approved: true, requestID: requestID,
                                updatedPermissions: permissions)
    }

    /// 处理来自伴端（iPhone / Watch）的命令。
    ///
    /// 两道校验缺一不可：
    /// 1. **会话必须仍然存在**——手机上的按钮可能停留在一条已经结束的会话上
    /// 2. **必须仍处于对应的等待态**——用户可能在 Mac 上已经处理过，
    ///    此时重复下发不应再触发一次 respond（否则会向已关闭的 socket 写数据）
    ///
    /// 返回是否真的执行了，供诊断与伴端回执使用。
    @discardableResult
    func handleCompanionCommand(_ command: CompanionCommand) -> Bool {
        switch command {
        case .requestState:
            CompanionPublisher.shared.publish(sessions)
            return true

        case .approve(let sessionID), .deny(let sessionID):
            guard let session = sessionById(sessionID) else { return false }
            let approved = command == .approve(sessionId: sessionID)
            // 计划审查走 respondToPlan，权限请求走 approve/denyPermission。
            if session.pendingPlanReview != nil {
                respondToPlan(session: session, approved: approved, feedback: nil)
                return true
            }
            guard let pending = session.pendingPermission else { return false }
            if approved {
                guard pending.canApprove else { return false }
                approvePermission(session: session)
            } else {
                denyPermission(session: session)
            }
            return true

        case .answer(let sessionID, let text):
            // 与 answerQuestion 的前置条件保持一致，否则会误报"已送达"：
            // 多选题、空文本、不在选项内且不允许自定义的回答都会被丢弃。
            guard let session = sessionById(sessionID),
                  let request = session.pendingQuestion,
                  !request.allowsMultipleAnswers,
                  !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  request.acceptsAnswer(text) else { return false }
            answerQuestion(session: session, answer: text)
            return true
        }
    }

    func denyPermission(session: AgentSession, requestID: UUID? = nil, message: String? = nil,
                        interrupt: Bool = false) {
        _ = submitPermission(session: session, approved: false, requestID: requestID,
                             message: message, interrupt: interrupt)
    }

    /// 交回客户端原生确认。Cursor 的 hook 只承认 deny；Claude 兼容 hook 用空输出 abstain。
    /// 这不是“批准”，也不写任何 always-allow 规则。
    func deferPermission(session: AgentSession, requestID: UUID? = nil) {
        guard let request = session.pendingPermission, requestID == nil || request.id == requestID,
              request.canDeferToClient else { return }
        submitInteraction(session: session, kind: .permission, requestID: request.id,
                          state: request.state, delivery: request.delivery,
                          decision: .permissionDeferred, sound: .answered, onSuccess: {}) {}
    }

    @discardableResult
    private func submitPermission(session: AgentSession, approved: Bool, requestID: UUID?,
                                  message: String? = nil,
                                  updatedInput: String? = nil,
                                  updatedPermissions: String? = nil,
                                  interrupt: Bool = false) -> Bool {
        guard let request = session.pendingPermission, requestID == nil || request.id == requestID,
              approved == false || request.canApprove, request.state.canSubmit else { return false }
        let decision: InteractionDecision
        if approved, let updatedPermissions {
            // 只接受一条本会话、精确 Bash、allow 的 addRules；不把持久化 destination 带进来。
            guard request.requestingAgent == .claudeCode,
                  let normalized = normalizedUpdatedPermissions(updatedPermissions) else { return false }
            decision = .permissionRemembered(normalized)
        } else if approved, let updatedInput {
            // 只有 Claude Code 的 PermissionRequest 合同确认 allow 可携带 updatedInput；
            // 参数非法时保持卡片，绝不把“编辑失败”降级成批准原始命令。
            guard request.requestingAgent == .claudeCode,
                  let normalized = normalizedUpdatedInput(updatedInput) else { return false }
            decision = .permissionEdited(normalized)
        } else if !approved, interrupt {
            // interrupt 只在 deny 分支生效；未核实该字段的来源不伪造“停止本轮”。
            guard request.requestingAgent == .claudeCode else { return false }
            decision = .permissionInterrupted(normalizedDenyMessage(message))
        } else {
            // 没有支持 message 的回传通道时，只发送普通拒绝。
            let denyMessage = approved || !request.canDenyWithReason
                ? nil : normalizedDenyMessage(message)
            decision = approved
                ? .permission(true)
                : (denyMessage.map { .permissionDenial($0) } ?? .permission(false))
        }
        submitInteraction(session: session, kind: .permission, requestID: request.id,
                          state: request.state, delivery: request.delivery,
                          decision: decision, sound: approved ? .approved : .denied) {
            request.respond(approved)
        }
        return true
    }

    /// `PermissionRequest.decision.updatedInput` 会替换完整 tool_input；解析后再规范化，
    /// 只接受 JSON 对象，并限制体积，避免把数组、标量或超长内容发给宿主。
    private func normalizedUpdatedInput(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0), trimmed.utf8.count <= 64_000,
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              JSONSerialization.isValidJSONObject(object),
              let normalizedData = try? JSONSerialization.data(withJSONObject: object,
                                                               options: [.sortedKeys]),
              let normalized = String(data: normalizedData, encoding: .utf8),
              normalized.utf8.count <= 64_000 else { return nil }
        return normalized
    }

    /// 构造唯一允许的会话规则：一条 `addRules`、Bash 精确命令、allow、session。
    private func sessionBashPermissions(command: String) -> String? {
        let entry: [String: Any] = [
            "type": "addRules",
            "rules": [["toolName": "Bash", "ruleContent": command]],
            "behavior": "allow",
            "destination": "session"
        ]
        guard JSONSerialization.isValidJSONObject([entry]),
              let data = try? JSONSerialization.data(withJSONObject: [entry],
                                                      options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    /// 只接受本会话里单条精确 Bash allow 规则；任何其他 updatedPermissions 都拒绝。
    private func normalizedUpdatedPermissions(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0), trimmed.utf8.count <= 64_000,
              let data = trimmed.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              array.count == 1,
              let entry = array.first,
              entry["type"] as? String == "addRules",
              entry["behavior"] as? String == "allow",
              entry["destination"] as? String == "session",
              let rules = entry["rules"] as? [[String: Any]],
              rules.count == 1,
              let rule = rules.first,
              rule["toolName"] as? String == "Bash",
              let ruleContent = rule["ruleContent"] as? String,
              PermissionInputEditing.isExactBashCommand(ruleContent),
              JSONSerialization.isValidJSONObject(array),
              let normalizedData = try? JSONSerialization.data(withJSONObject: array,
                                                               options: [.sortedKeys]),
              let normalized = String(data: normalizedData, encoding: .utf8),
              normalized.utf8.count <= 64_000 else { return nil }
        return normalized
    }

    /// 限制长度并去掉 NUL；空白原因退回普通拒绝，避免把无内容字符串当成反馈。
    private func normalizedDenyMessage(_ message: String?) -> String? {
        guard let message else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else { return nil }
        return String(trimmed.prefix(1000))
    }

    func answerQuestion(session: AgentSession, answer: String, requestID: UUID? = nil) {
        guard let request = session.pendingQuestion, requestID == nil || request.id == requestID,
              !request.allowsMultipleAnswers,
              !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              request.acceptsAnswer(answer) else { return }
        submitInteraction(session: session, kind: .question, requestID: request.id,
                          state: request.state, delivery: request.delivery,
                          decision: .question(answer), sound: .answered) {
            request.respond(answer)
        }
    }

    func answerQuestion(session: AgentSession, answers: [String], requestID: UUID) {
        guard let request = session.pendingQuestion, request.id == requestID,
              !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              request.acceptsAnswers(answers), request.delivery != nil || request.respondMultiple != nil else { return }
        submitInteraction(session: session, kind: .question, requestID: request.id,
                          state: request.state, delivery: request.delivery,
                          decision: .questionSelections(answers), sound: .answered, onSuccess: {}) {
            request.respondMultiple?(answers)
        }
    }

    func respondToPlan(session: AgentSession, approved: Bool, feedback: String?, requestID: UUID? = nil) {
        guard let request = session.pendingPlanReview, requestID == nil || request.id == requestID else { return }
        submitInteraction(session: session, kind: .plan, requestID: request.id,
                          state: request.state, delivery: request.delivery,
                          decision: .plan(approved, feedback), sound: approved ? .approved : .denied) {
            request.respond(approved, feedback)
        }
    }

    private func submitInteraction(
        session: AgentSession, kind: InteractionKind, requestID: UUID,
        state: InteractionRequestState, delivery: InteractionDelivery?,
        decision: InteractionDecision, sound: SoundEvent,
        onSuccess: @escaping () -> Void = {}, legacyResponse: @escaping () -> Void
    ) {
        guard acceptsPersistenceOperations || collectedPersistenceCommands != nil,
              state.canSubmit, sessions.contains(where: { $0 === session }),
              self.requestID(in: session, kind: kind) == requestID else { return }
        // 立即预占当前请求，让排队保存期间的点击有反馈且不能重复发送。
        focusInteraction(session: session, kind: kind)
        state.phase = .sending
        performPersistedOperation { [self, session] in
            guard sessions.contains(where: { $0 === session }),
                  self.requestID(in: session, kind: kind) == requestID else { return }
            submitInteractionImmediately(session: session, kind: kind, requestID: requestID,
                state: state, delivery: delivery, decision: decision, sound: sound,
                onSuccess: onSuccess, legacyResponse: legacyResponse)
        }
    }

    private func submitInteractionImmediately(
        session: AgentSession, kind: InteractionKind, requestID: UUID,
        state: InteractionRequestState, delivery: InteractionDelivery?,
        decision: InteractionDecision, sound: SoundEvent,
        onSuccess: @escaping () -> Void, legacyResponse: () -> Void
    ) {
        guard state.phase == .sending else { return }
        let finish: @MainActor (Bool) -> Void = { [weak self, weak session] success in
            guard let self, let session,
                  self.sessions.contains(where: { $0 === session }),
                  self.requestID(in: session, kind: kind) == requestID else { return }
            state.phase = success ? .sent : .failed
            guard success else {
                AppDelegate.shared?.refreshDiagnostics(islandState: self.diagnosticsIslandState)
                return
            }
            onSuccess()
            let auditDecision: ApprovalAuditDecision? = {
                guard kind == .permission else { return nil }
                switch decision {
                case .permission(true), .permissionEdited, .permissionRemembered: return .approved
                case .permission(false), .permissionDenial, .permissionInterrupted: return .denied
                case .permissionDeferred: return .deferred
                default: return nil
                }
            }()
            if let auditDecision, let request = session.pendingPermission {
                let auditedInput: String? = {
                    if case .permissionEdited(let input) = decision { return input }
                    return request.toolInput
                }()
                self.recordApprovalDecision(request, session: session, decision: auditDecision,
                                            toolInput: auditedInput)
            }
            switch kind {
            case .permission:
                session.pendingPermission = nil
                self.promoteQueuedPermissionIfNeeded(session)
            case .question: session.pendingQuestion = nil
            case .plan: session.pendingPlanReview = nil
            }
            session.status = session.pendingPermission != nil ? .waitingPermission
                : session.pendingQuestion != nil ? .waitingAnswer
                : session.pendingPlanReview != nil ? .waitingPlanReview : .active
            self.applyKimiCodeProjection(session)
            if session.kimiCodeApprovalObservation != nil { self.persistSession(session) }
            self.audioEngine?.play(sound, session: session)
            self.selectNextInteraction()
            AppDelegate.shared?.refreshDiagnostics(islandState: self.diagnosticsIslandState)
        }
        if let delivery {
            inFlightInteractionDeliveries += 1
            Task { [self] in
                let sent = await delivery(decision)
                performPersistedOperation(allowAfterStop: true) { finish(sent) }
                inFlightInteractionDeliveries -= 1
                notifyPersistenceWaiters()
            }
        } else {
            // 测试fixture/进程内回调同步完成；真实socket必须提供异步delivery。
            legacyResponse()
            finish(true)
        }
    }

    /// 当前权限请求处理完后，把同一会话最早排队的请求晋级为可见的待审批项。
    /// 队列里每个请求仍持有自己的阻塞 socket，因此不能在这里 cancel。
    private func promoteQueuedPermissionIfNeeded(_ session: AgentSession) {
        guard session.pendingPermission == nil, !session.pendingPermissionQueue.isEmpty else { return }
        let next = session.pendingPermissionQueue.removeFirst()
        session.pendingPermission = next
        session.status = .waitingPermission
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    func dismissSession(_ session: AgentSession) {
        performPersistedOperation(replySessionID: session.id) { [self, session] in
            guard !session.hasPendingInteraction, sessions.contains(where: { $0 === session }) else { return }
            persistSession(session) { [self, session] saved in
                guard saved, !session.hasPendingInteraction, sessions.contains(where: { $0 === session }) else { return }
                forgetSessionState(session.id)
                sessions.removeAll { $0.id == session.id }
                rebuildSessionIndex()
                lastAssistantReplySoundAt.removeValue(forKey: session.id)
                taskAttentionEvents.removeValue(forKey: session.id)
                planAttentionNativeIDs.removeValue(forKey: session.id)
                if selectedSessionId == session.id { selectedSessionId = activeSessions.first?.id }
                publishToCompanion()
                AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
            }
        }
    }

    @MainActor
    func markCompletionReviewed(sessionID: String) {
        guard let session = sessionById(sessionID), session.status == .completed,
              !session.hasPendingInteraction, session.completionNeedsReview else { return }
        let completedAt = session.completedAt
        performPersistedOperation { [self, session] in
            // 排队期间可能开始并完成另一轮，旧详情的查看动作不能确认新结果。
            guard sessionById(sessionID) === session, session.status == .completed,
                  session.completedAt == completedAt, !session.hasPendingInteraction,
                  session.completionNeedsReview else { return }
            session.completionNeedsReview = false
            persistSession(session)
        }
    }

    // MARK: - 原会话回复

    func isReplySessionCurrent(_ session: AgentSession) -> Bool {
        !isLicenseSuspended && sessionById(session.id) === session && session.canComposeReply
            && ZeroConfigManager.acceptsActivity(from: session.agentType)
    }

    func canDispatchReply(to session: AgentSession) -> Bool {
        acceptsPersistenceOperations && queuedReplyUpdates[session.id] == nil && isReplySessionCurrent(session)
    }

    func acceptReplyOffer(_ message: DIMessage, channel: SocketResponseChannel) {
        // 等前一条 idle 经过同一个串行 reducer，避免后台检查点较慢时丢失回复入口。
        performPersistedOperation(replySessionID: message.sessionId, onRejected: { channel.cancel() }) { [self] in
            guard let session = sessionById(message.sessionId), isReplySessionCurrent(session),
                  let target = QuickReplyTarget(message, session: session), target.requestID != nil else {
                channel.cancel()
                return
            }
            if target.agent == .cursor {
                guard TaskAttentionSettings.cursorReplyEnabled(), let turn = target.turnID,
                      nativeTurns[session.id]?.current == turn, !session.hasRunningSubagents else {
                    channel.cancel()
                    return
                }
                nativeTurns[session.id]?.current = nil
            }
            quickReply.relay.install(target, for: session, channel: channel)
            if session.quickReplyTarget == target { scheduleReplyAttention(target) }
        }
    }

    private func canPresentReplyAttention(_ target: QuickReplyTarget, session: AgentSession) -> Bool {
        // SessionEnd 已走正式完成提醒，不能再由先到的 Stop 追加第二次展开。
        session.status != .completed && canDispatchReply(to: session) && target.matches(session)
            && !hasInteraction && !quickReply.protectsPanel && TaskAttentionSettings.shouldPresent(for: .replyAvailable)
    }

    /// Stop 可能请求继续执行。只在原目标短暂稳定后显示输入入口，保留原有完成状态语义。
    private func scheduleReplyAttention(_ target: QuickReplyTarget) {
        guard TaskAttentionSettings.shouldPresent(for: .replyAvailable) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let session = self.sessionById(target.sessionID),
                  self.canPresentReplyAttention(target, session: session) else { return }
            self.recordTaskAttention(TaskAttentionEvent(sessionID: session.id, kind: .replyAvailable,
                                                         requestID: target.generation))
        }
    }

    func quickReplyAccepted(_ target: QuickReplyTarget) {
        performPersistedOperation(replySessionID: target.sessionID) { [self] in
            // 原生事件可能比发送回执更早到达。此时不能重置新一轮、审批或完成标记。
            guard let session = sessionById(target.sessionID), isReplySessionCurrent(session),
                  target.matches(session) else { return }
            session.quickReplyTarget = nil
            session.acceptedReplyID = target.generation
            session.lastActivityTime = Date()
            _ = resumeSession(session)
            persistSession(session)
            publishToCompanion()
            if target.requestID != nil {
                // 已入队但插件断开时，不能永远显示工作中。
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(30))
                    self?.quickReplyFinished(target, success: false)
                }
            }
        }
    }

    func quickReplyFinished(_ target: QuickReplyTarget, success: Bool) {
        performPersistedOperation { [self] in
            guard let session = sessionById(target.sessionID), session.acceptedReplyID == target.generation,
                  !session.hasPendingInteraction, session.status == .active else { return }
            session.acceptedReplyID = nil
            session.status = success ? .idle : .completionUnconfirmed
            session.lastActivityTime = Date()
            persistSession(session)
            publishToCompanion()
        }
    }

    // MARK: - Agent-authored approval graph

    func approvalGraph(for sessionID: String) -> ApprovalGraphDocument? {
        approvalGraphDocuments[sessionID]
    }

    func approvalGraphError(for sessionID: String) -> String? {
        approvalGraphLoadErrors[sessionID]
    }

    func handleApprovalGraphRequest(_ request: ApprovalGraphRequest) -> ApprovalGraphResponsePayload {
        guard !isLicenseSuspended else {
            return .failure(.invalidRequest, "X Island is not accepting graph writes while licensing is suspended.")
        }
        let session: AgentSession
        switch resolveApprovalGraphSession(request.target) {
        case .success(let resolved): session = resolved
        case .failure(let response): return response
        }
        if let loadError = loadApprovalGraph(sessionID: session.id) {
            return .failure(.persistenceFailed, loadError)
        }
        let current = approvalGraphDocuments[session.id] ?? .init(sessionID: session.id)
        do {
            let updated = try ApprovalGraphEngine.apply(request, to: current)
            if request.operation != .get, updated != current {
                try approvalGraphStore?.save(updated)
                approvalGraphDocuments[session.id] = updated
            }
            return .success(updated)
        } catch let error as ApprovalGraphEngineError {
            let (code, message) = error.response
            return .failure(code, message)
        } catch {
            return .failure(.persistenceFailed, "The approval graph could not be saved.")
        }
    }

    @discardableResult
    func keepApprovalGraphNode(sessionID: String, nodeID: String,
                               expectedRevision: Int, expectedNode: ApprovalGraphNode) -> Bool {
        resolveApprovalGraphNode(sessionID: sessionID, nodeID: nodeID, decision: .keep,
                                 expectedRevision: expectedRevision, expectedNode: expectedNode)
    }

    @discardableResult
    func discardApprovalGraphNode(sessionID: String, nodeID: String,
                                  expectedRevision: Int, expectedNode: ApprovalGraphNode) -> Bool {
        resolveApprovalGraphNode(sessionID: sessionID, nodeID: nodeID, decision: .discard,
                                 expectedRevision: expectedRevision, expectedNode: expectedNode)
    }

    @discardableResult
    func addApprovalGraphComment(sessionID: String, nodeID: String,
                                 kind: ApprovalGraphCommentKind, text: String) -> Bool {
        if loadApprovalGraph(sessionID: sessionID) != nil { return false }
        let current = approvalGraphDocuments[sessionID] ?? .init(sessionID: sessionID)
        let request = ApprovalGraphRequest(
            operation: .comment,
            baseRevision: current.revision,
            nodeID: nodeID,
            commentKind: kind,
            commentText: text
        )
        do {
            let updated = try ApprovalGraphEngine.apply(request, to: current)
            try approvalGraphStore?.save(updated)
            approvalGraphDocuments[sessionID] = updated
            return true
        } catch {
            return false
        }
    }

    func removeApprovalGraph(sessionID: String) throws {
        try approvalGraphStore?.delete(sessionID: sessionID)
        approvalGraphDocuments.removeValue(forKey: sessionID)
        loadedApprovalGraphSessions.remove(sessionID)
        approvalGraphLoadErrors.removeValue(forKey: sessionID)
    }

    private func resolveApprovalGraphNode(sessionID: String, nodeID: String,
                                          decision: ApprovalGraphDecision,
                                          expectedRevision: Int,
                                          expectedNode: ApprovalGraphNode) -> Bool {
        if loadApprovalGraph(sessionID: sessionID) != nil { return false }
        guard let current = approvalGraphDocuments[sessionID],
              current.revision == expectedRevision,
              current.proposals.contains(where: { $0.node == expectedNode }) else { return false }
        let request = ApprovalGraphRequest(
            operation: .resolve,
            baseRevision: current.revision,
            nodeID: nodeID,
            decision: decision
        )
        do {
            let updated = try ApprovalGraphEngine.apply(request, to: current)
            try approvalGraphStore?.save(updated)
            approvalGraphDocuments[sessionID] = updated
            return true
        } catch {
            return false
        }
    }

    private func loadApprovalGraphIfNeeded(sessionID: String) {
        _ = loadApprovalGraph(sessionID: sessionID)
    }

    @discardableResult
    private func loadApprovalGraph(sessionID: String) -> String? {
        if loadedApprovalGraphSessions.contains(sessionID) {
            return approvalGraphLoadErrors[sessionID]
        }
        loadedApprovalGraphSessions.insert(sessionID)
        guard let store = approvalGraphStore else { return nil }
        do {
            if let document = try store.load(sessionID: sessionID) {
                approvalGraphDocuments[sessionID] = document
            }
            approvalGraphLoadErrors.removeValue(forKey: sessionID)
            return nil
        } catch {
            let message = "The saved approval graph could not be read; approval remains available."
            approvalGraphLoadErrors[sessionID] = message
            return message
        }
    }

    private func resolveApprovalGraphSession(
        _ target: ApprovalGraphTarget
    ) -> ApprovalGraphSessionResolution {
        let requestedAgent: AgentType?
        if let rawAgent = target.agentType?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawAgent.isEmpty {
            guard let parsed = AgentType.from(rawAgent) else {
                return .failure(.failure(.invalidRequest, "Unknown agent type '\(rawAgent)'."))
            }
            requestedAgent = parsed
        } else {
            requestedAgent = nil
        }
        if let sessionID = target.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sessionID.isEmpty {
            guard let session = sessionById(sessionID),
                  requestedAgent == nil || session.agentType == requestedAgent else {
                return .failure(.failure(.sessionNotFound, "No session matches session_id '\(sessionID)'."))
            }
            return .success(session)
        }

        let normalizedDirectory = target.workingDirectory.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
        }
        func matches(_ session: AgentSession) -> Bool {
            guard requestedAgent == nil || session.agentType == requestedAgent else { return false }
            if let terminal = target.terminalSessionID, !terminal.isEmpty,
               session.termSessionId == terminal {
                return true
            }
            if let directory = normalizedDirectory {
                let candidate = URL(fileURLWithPath: session.workingDirectory, isDirectory: true)
                    .standardizedFileURL.resolvingSymlinksInPath().path
                return candidate == directory
            }
            return false
        }
        if let terminal = target.terminalSessionID, !terminal.isEmpty {
            let terminalCandidates = sessions.filter {
                (requestedAgent == nil || $0.agentType == requestedAgent)
                    && $0.termSessionId == terminal
            }
            if terminalCandidates.count == 1 { return .success(terminalCandidates[0]) }
            if terminalCandidates.isEmpty {
                return .failure(.failure(.sessionNotFound,
                    "No graph session matches terminal_session_id '\(terminal)'."))
            }
            let ids = terminalCandidates.prefix(5).map(\.id).joined(separator: ", ")
            return .failure(.failure(.sessionAmbiguous,
                "More than one graph session matches the terminal. Pass one of: \(ids)"))
        }

        let candidates = sessions.filter(matches)
        if candidates.count == 1 { return .success(candidates[0]) }
        if candidates.isEmpty {
            return .failure(.failure(.sessionNotFound,
                "No graph session matches the MCP client. Pass session_id explicitly."))
        }
        let ids = candidates.prefix(5).map(\.id).joined(separator: ", ")
        return .failure(.failure(.sessionAmbiguous,
            "More than one graph session matches. Pass one of: \(ids)"))
    }

    // MARK: - Private

    /// 导航读取已有会话索引，子任务使用父会话的完整来源信息。
    func sessionForNavigation(_ sessionID: String) -> AgentSession? { sessionById(sessionID) }

    private func startSession(_ message: DIMessage) {
        let session = sessionById(message.sessionId)
            ?? sessionMatchingMirror(of: message)
            ?? createNewSession(from: message)
        loadApprovalGraphIfNeeded(sessionID: session.id)

        let duplicatePrompt = nativeChatID(message, role: .user).map { id in
            session.chatHistory.contains { $0.id == id }
        } ?? false
        // 迟到的观察副本也不能回写当前标题、活动时间或原会话回复目标。
        if duplicatePrompt, session.agentType == .workBuddy, message.nativeEvent == "workbuddy_5_7_6:UserPromptSubmit" { return }
        let acceptsActivity = message.nativeMessageReplay != true && !duplicatePrompt
        var refreshCheckpoint = false
        if acceptsActivity {
            if !isKimiCodeMessage(message) || !session.hasPendingInteraction { cancelPendingInteractions(session) }
            session.lastActivityTime = Date()
            refreshCheckpoint = resumeSession(session)
            session.statusText = message.status ?? ""
        }
        if let t = message.terminal, !t.isEmpty {
            session.terminal = t
        } else if session.terminal.isEmpty, session.agentType == .trae,
                  let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                  let app = TerminalApp.detect(from: frontBundle),
                  app == .trae || app == .traeCn || app == .traeWorkCn {
            // Trae 系 hook 不含来源客户端：消息到达瞬间的前台应用几乎必然是发消息的那个发行版。
            // 不补这一层，跳转会一律落到 forAgent(.trae) 的默认国际版。
            session.terminal = app.rawValue
        }
        if let w = message.workingDir, !w.isEmpty { session.workingDirectory = w }
        if let p = message.prompt, !p.isEmpty {
            session.prompt = p
            if let id = nativeChatID(message, role: .user), let index = session.chatHistory.firstIndex(where: { $0.id == id }) {
                session.replaceChatMessage(at: index, with: ChatMessage(id: id, timestamp: session.chatHistory[index].timestamp, role: .user, content: p))
            } else {
                if acceptsActivity { session.agentResponse = "" }
                session.appendChatMessage(ChatMessage(id: nativeChatID(message, role: .user) ?? UUID(), timestamp: Date(), role: .user, content: p))
                if acceptsActivity { audioEngine?.play(.sessionStart, session: session) }
            }
        }
        if let ts = message.termSessionId, !ts.isEmpty { session.termSessionId = ts }
        if let host = message.hostTermSessionId, !host.isEmpty { session.hostTermSessionId = host }
        if let socketPath = message.tmuxSocketPath, !socketPath.isEmpty { session.tmuxSocketPath = socketPath }
        if let pid = message.processId { session.processId = pid }
        if allowsExternalApplicationAccess, session.sourceInstanceId == nil, session.windowNumber == nil {
            session.windowNumber = captureWindowNumber(session.agentType, session.terminal)
        }
        updateTokenUsage(session: session, message: message)
        if refreshCheckpoint || [.claudeCode, .codex].contains(resolvedAgentType(for: message)) { persistSession(session) }
        if acceptsActivity {
            selectedSessionId = session.id
            selectNextInteraction()
            reportIntegrationActivity(message, session: session)
        }
    }

    private func endSession(_ message: DIMessage) {
        let agentType = resolvedAgentType(for: message)

        guard let session = sessionForEndMessage(message) else { return }
        let alreadyCompleted = session.status == .completed
        let wasUnavailable = session.status == .observationUnavailable
        cancelPendingInteractions(session)
        // 完成时会清掉 Codex 的当前回合。在此之前核对原生回合并绑定本次回复目标。
        if !alreadyCompleted, !wasUnavailable { reportIntegrationActivity(message, session: session) }
        selectNextInteraction()
        updateTokenUsage(session: session, message: message)

        if let responseText = message.status, !responseText.isEmpty {
            if message.statusIsAssistantReply != false { session.agentResponse = responseText }
            session.statusText = responseText
        }

        if message.statusIsAssistantReply != false, !session.agentResponse.isEmpty {
            if let lastIdx = session.chatHistory.indices.last, session.chatHistory[lastIdx].role == .assistant {
                session.replaceChatMessage(at: lastIdx, with: ChatMessage(
                    id: session.chatHistory[lastIdx].id, timestamp: Date(), role: .assistant, content: session.agentResponse
                ))
            } else {
                session.appendChatMessage(
                    ChatMessage(timestamp: Date(), role: .assistant, content: session.agentResponse)
                )
            }
        }

        if message.observedState == "completed" {
            if agentType == .claudeCode {
                // 拒绝权限可能不产生后置工具事件；会话关闭后不能继续显示这些调用在运行。
                // 权限请求没有调用 ID，不能把缺失的结果伪造成具体工具的成功或拒绝。
                for index in session.events.indices where session.events[index].isRunning {
                    session.updateEvent(at: index) { $0.completionUnconfirmed = true }
                }
            }
            markCompleted(session)
        } else if !agentType.processNames.isEmpty {
            session.status = .idle
            session.currentTool = nil
            if session.statusText.isEmpty {
                session.statusText = "Done"
            }
            session.lastActivityTime = Date()
        } else {
            markCompleted(session)
        }
        if !alreadyCompleted, message.statusIsAssistantReply != false {
            playAssistantReplySoundDebounced(sessionId: session.id)
        }

        if session.status == .completed, selectedSessionId == session.id {
            selectedSessionId = activeSessions.first?.id
        }
    }

    /// Claude 的 Stop 表示本轮已经结束：原生 PermissionRequest 弹窗此时不可能还开着。
    ///
    /// AgentBar 在 stop 时清整个 session 的 attention；X Island 有并发子代理和审批队列，
    /// 因此只清理 `originAgentID` 相同的 Claude 权限请求，其他子代理的队列原样保留。
    /// 这是生命周期兜底，不区分原生端是允许、拒绝还是取消，也不会伪造一个审批结论。
    private func resolvePermissionsOnClaudeTurnEnd(_ message: DIMessage) {
        guard ["Stop", "SubagentStop"].contains(message.nativeEvent ?? ""),
              let session = sessionById(message.sessionId) else { return }
        let originAgentID = message.nativeAgentId
        // 子代理结束必须带 agent_id；缺失时无法证明属于谁，保留租约兜底。
        if message.nativeEvent == "SubagentStop", originAgentID == nil { return }
        var resolved = false

        if let current = session.pendingPermission,
           current.requestingAgent == .claudeCode,
           current.originAgentID == originAgentID {
            recordApprovalDecision(current, session: session, decision: .nativeTurnEnded)
            current.cancel?()
            session.pendingPermission = nil
            resolved = true
        }

        let queued = session.pendingPermissionQueue.filter {
            $0.requestingAgent == .claudeCode && $0.originAgentID == originAgentID
        }
        if !queued.isEmpty {
            session.pendingPermissionQueue.removeAll {
                $0.requestingAgent == .claudeCode && $0.originAgentID == originAgentID
            }
            for request in queued {
                recordApprovalDecision(request, session: session, decision: .nativeTurnEnded)
                request.cancel?()
            }
            resolved = true
        }

        guard resolved else { return }
        restorePendingStatus(session)
        selectNextInteraction()
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    private func restorePendingStatus(_ session: AgentSession) {
        promoteQueuedPermissionIfNeeded(session)
        if session.pendingPermission != nil {
            session.status = .waitingPermission
        } else if session.pendingQuestion != nil {
            session.status = .waitingAnswer
        } else if session.pendingPlanReview != nil {
            session.status = .waitingPlanReview
        } else {
            session.status = .completionUnconfirmed
            session.currentTool = nil
        }
    }

    @discardableResult
    private func cancelPendingInteractions(_ session: AgentSession, from source: AgentType? = nil) -> Bool {
        func matches(_ state: InteractionRequestState) -> Bool {
            source == nil || state.sourceAgent == source
        }
        var changed = false
        if let request = session.pendingPermission, matches(request.state) {
            recordApprovalDecision(request, session: session, decision: .cancelled)
            request.cancel?()
            session.pendingPermission = nil
            changed = true
        }
        let removed = session.pendingPermissionQueue.filter { matches($0.state) }
        if !removed.isEmpty { session.pendingPermissionQueue.removeAll { matches($0.state) } }
        for request in removed {
            recordApprovalDecision(request, session: session, decision: .cancelled)
            request.cancel?()
            changed = true
        }
        if let question = session.pendingQuestion, matches(question.state) {
            question.cancel?()
            session.pendingQuestion = nil
            changed = true
        }
        if let plan = session.pendingPlanReview, matches(plan.state) {
            plan.cancel?()
            session.pendingPlanReview = nil
            planAttentionNativeIDs.removeValue(forKey: session.id)
            changed = true
        }
        if let focus = focusedInteraction, focus.sessionID == session.id,
           requestID(in: session, kind: focus.kind) != focus.requestID {
            focusedInteraction = nil
        }
        return changed
    }

    private func markCompleted(_ session: AgentSession) {
        // 保留已见回合，防止已关闭会话的迟到权限请求重新占用面板。
        if session.agentType == .codex { nativeTurns[session.id]?.current = nil }
        // 进程结束后旧连接不能继续审批，也不能阻止面板收起。
        cancelPendingInteractions(session)
        let newlyCompleted = session.status != .completed
        if newlyCompleted {
            session.completionNeedsReview = true
            session.completedAt = Date()
            recordApprovalMapSnapshot(for: session)
            scheduleLLMRecap(for: session)
        }
        session.status = .completed
        session.currentTool = nil
        persistSession(session)
        selectNextInteraction()
        scheduleLingerCleanup()
        if newlyCompleted, sessionById(session.id) === session {
            recordTaskAttention(TaskAttentionEvent(sessionID: session.id, kind: .completion,
                completedAt: session.completedAt))
        }
    }

    /// 记录一次已经送达的审批决定。审计失败不影响 socket 回执。
    private func recordApprovalDecision(_ request: PendingPermission, session: AgentSession,
                                        decision: ApprovalAuditDecision, at date: Date = Date(),
                                        toolInput: String? = nil) {
        guard let store = approvalAuditStore else { return }
        let latency = Int(max(0, date.timeIntervalSince(request.createdAt)) * 1000)
        guard let record = store.append(
            sessionID: session.id,
            agentType: session.agentType.rawValue,
            tool: request.tool,
            originAgentID: request.originAgentID,
            nativeRequestID: request.nativeRequestId,
            decision: decision,
            latencyMilliseconds: latency,
            toolInput: toolInput ?? request.toolInput
        ) else { return }
        let existing = approvalAuditCache[session.id] ?? []
        approvalAuditCache[session.id] = Array(([record] + existing).prefix(5))
        NotificationCenter.default.post(name: .xislandApprovalAuditDidChange, object: nil)
    }

    /// 读取当前会话最近的审批决定；无账本或隔离运行时返回空。
    func approvalAuditRecords(for session: AgentSession, limit: Int = 3) -> [ApprovalAuditRecord] {
        if let cached = approvalAuditCache[session.id] {
            return Array(cached.prefix(limit))
        }
        guard let store = approvalAuditStore else { return [] }
        let records = store.records(sessionID: session.id, limit: limit)
        approvalAuditCache[session.id] = records
        return records
    }

    /// 读取全局账本最近的记录；供审批历史页使用。
    func approvalAuditRecords(limit: Int = 200) -> [ApprovalAuditRecord] {
        approvalAuditStore?.records(limit: limit) ?? []
    }

    /// 校验全局账本的哈希链；无账本时返回 unavailable，不伪装成通过。
    func approvalAuditVerification() -> ApprovalAuditVerification {
        approvalAuditStore?.verify() ?? .unavailable
    }

    /// 每轮完成时保存地图快照，供下一轮审批时对比节点变化。
    /// 写入失败或测试隔离未注入存储时静默跳过，不影响完成流程。
    private func recordApprovalMapSnapshot(for session: AgentSession) {
        let store = approvalMapSnapshotStore ?? ApprovalContextMapSnapshotStore.defaultStore()
        guard let store else { return }
        _ = loadApprovalGraph(sessionID: session.id)
        let map = ApprovalContextMapBuilder.build(session: session)
        let graph = approvalGraphDocuments[session.id]
        guard map.hasContent || !(graph?.acceptedNodes.isEmpty ?? true) else { return }
        store.append(ApprovalContextMapSnapshot(map: map, graph: graph), sessionID: session.id)
    }

    /// 仅在接受新的活动后调用；历史重放、迟到结果和查找会话不能清除结束时间。
    private func resumeSession(_ session: AgentSession, as status: SessionStatus = .active) -> Bool {
        let refreshCheckpoint = session.completedAt != nil || session.observationEndedAt != nil
            || session.status == .completionUnconfirmed || session.completionNeedsReview
        session.completedAt = nil
        session.completionNeedsReview = false
        session.observationEndedAt = nil
        session.status = status
        return refreshCheckpoint
    }

    private func persistSession(_ session: AgentSession, completion: (@MainActor (Bool) -> Void)? = nil) {
        // Kimi 普通事件先更新基础状态，再投影审批显示；只保存最终状态。
        if kimiCodeProjectionTransactions[session.id] != nil { return }
        if unsavedKimiBackgroundTasks[session.id] != nil {
            var observation = session.kimiCodeApprovalObservation
                ?? KimiCodeApprovalObservation(baseStatus: session.status, baseStatusText: session.statusText)
            mergeUnsavedKimiBackgroundTasks(into: &observation, sessionID: session.id)
            session.kimiCodeApprovalObservation = observation
            synchronizeKimiCodeBackgroundTasks(session)
        }
        guard let persistenceManager else { completion?(true); return }
        let complete: @MainActor (Bool) -> Void = { [self, session] saved in
            if saved {
                kimiCodeOrphanObservations.removeValue(forKey: session.id)
                unsavedKimiBackgroundTasks.removeValue(forKey: session.id)
                unsavedSessionIDs.remove(session.id)
            } else {
                unsavedSessionIDs.insert(session.id)
            }
            completion?(saved)
        }
        if collectedPersistenceCommands != nil {
            let write = persistenceManager.makeSaveOperation(session: session)
            pendingCheckpointCounts[session.id, default: 0] += 1
            collectedPersistenceCommands?.append(PersistenceCommand(write: write, complete: { [self] saved in
                if let count = pendingCheckpointCounts[session.id], count > 1 {
                    pendingCheckpointCounts[session.id] = count - 1
                } else { pendingCheckpointCounts.removeValue(forKey: session.id) }
                complete(saved)
            }))
        } else {
            complete(persistenceManager.save(session: session))
        }
    }

    func retryPendingHistorySaves() {
        performPersistedOperation { [self] in retryPendingHistorySavesImmediately() }
    }

    private func retryPendingHistorySavesImmediately() {
        for session in sessions where unsavedSessionIDs.contains(session.id) {
            persistSession(session)
        }
        if let persistenceManager {
            for id in Array(unsavedKimiBackgroundTasks.keys) where sessionById(id) == nil {
                do {
                    guard let stored = try persistenceManager.restoreSession(sessionId: id) else {
                        // 已删除或过期的历史不由内存缓存重建。
                        unsavedKimiBackgroundTasks.removeValue(forKey: id)
                        unsavedSessionIDs.remove(id)
                        continue
                    }
                    persistSession(stored)
                } catch {
                    print("[SessionManager] Kimi background task save retry could not read history: \(error.localizedDescription)")
                }
            }
        }
        for sessionID in Array(kimiCodeOrphanObservations.keys) {
            if let observation = kimiCodeOrphanObservations[sessionID] {
                persistKimiCodeOrphan(observation, sessionID: sessionID)
            }
        }
    }

    private var hasPendingLingerCleanup = false

    private func scheduleLingerCleanup() {
        guard completedLingerDuration != .infinity else { return }
        guard !hasPendingLingerCleanup else { return }
        hasPendingLingerCleanup = true
        let linger = completedLingerDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + linger + 0.1) { [weak self] in
            guard let self else { return }
            self.hasPendingLingerCleanup = false
            self.visibleSessionsVersion += 1
            self.cleanupLingeredSessions()
        }
    }

    func cleanupLingeredSessions() {
        performPersistedOperation { [self] in cleanupLingeredSessionsImmediately() }
    }

    private func cleanupLingeredSessionsImmediately() {
        // 永久模式（.infinity）不清理任何已完成会话
        guard completedLingerDuration != .infinity else {
            rebuildSessionIndex()
            return
        }
        let now = Date()
        let completedSessions = sessions
            .filter { ($0.status == .completed || $0.status == .observationUnavailable) && !unsavedSessionIDs.contains($0.id) && pendingCheckpointCounts[$0.id] == nil }
            .sorted { ($0.completedAt ?? $0.observationEndedAt ?? .distantPast) > ($1.completedAt ?? $1.observationEndedAt ?? .distantPast) }
        let expiredIds = completedSessions.compactMap { session -> String? in
            guard let completedAt = session.completedAt ?? session.observationEndedAt else { return nil }
            return now.timeIntervalSince(completedAt) > completedLingerDuration ? session.id : nil
        }
        var toRemove = Set(expiredIds)
        // 保留最近的已完成会话，超出上限的按时间淘汰
        if completedSessions.count > 20 {
            toRemove.formUnion(completedSessions[20...].map(\.id))
        }
        if let selected = quickReply.selected, quickReply.protectsPanel { toRemove.remove(selected.id) }
        if !toRemove.isEmpty {
            for id in toRemove { forgetSessionState(id) }
            sessions.removeAll { toRemove.contains($0.id) }
            // 会话被淘汰后必须同步伴端，否则手机上会一直显示已经消失的会话。
            publishToCompanion()
        }
        rebuildSessionIndex()
        if let selectedSessionId, !sessions.contains(where: { $0.id == selectedSessionId }) {
            self.selectedSessionId = activeSessions.first?.id
        }
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
        purgeOrphanedCacheEntries()
    }

    /// 移除已不存在于 sessions 中的缓存条目，防止内存泄漏。
    private func purgeOrphanedCacheEntries() {
        let activeIds = Set(sessions.map(\.id))
        lastAssistantReplySoundAt = lastAssistantReplySoundAt.filter { activeIds.contains($0.key) }
        taskAttentionEvents = taskAttentionEvents.filter { activeIds.contains($0.key) }
        planAttentionNativeIDs = planAttentionNativeIDs.filter { activeIds.contains($0.key) }
    }

    /// 记录 PreToolUse 的 tool_use_id、工具名、参数哈希和子代理来源。
    /// 只有真正开始执行的调用才进入索引；会话结束或超过 10 分钟会丢失。
    private func recordToolIntent(_ message: DIMessage, session: AgentSession) {
        guard message.nativeMessageReplay != true,
              let callID = message.toolCallId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !callID.isEmpty, callID.utf8.count <= 4096, !callID.utf8.contains(0),
              let inputHash = message.toolInputHash, !inputHash.isEmpty else { return }
        let now = Date()
        var intents = (recentToolIntents[session.id] ?? []).filter {
            now.timeIntervalSince($0.timestamp) <= Self.toolIntentTTL && $0.toolCallID != callID
        }
        intents.append(ToolIntent(
            tool: message.tool ?? "unknown",
            inputHash: inputHash,
            agentID: message.nativeAgentId,
            toolCallID: callID,
            timestamp: now
        ))
        if intents.count > Self.maxToolIntents {
            intents.removeFirst(intents.count - Self.maxToolIntents)
        }
        recentToolIntents[session.id] = intents
    }

    /// 唯一匹配时才取出线索；多个同工具同参数的并发子代理不能猜。
    private func takeToolIntent(sessionID: String, tool: String,
                                inputHash: String?, agentID: String?) -> ToolIntent? {
        guard let inputHash, !inputHash.isEmpty else { return nil }
        let now = Date()
        var intents = (recentToolIntents[sessionID] ?? []).filter {
            now.timeIntervalSince($0.timestamp) <= Self.toolIntentTTL
        }
        let matches = intents.filter {
            $0.tool == tool && $0.inputHash == inputHash && $0.agentID == agentID
        }
        guard matches.count == 1, let match = matches.first,
              let index = intents.firstIndex(where: { $0.toolCallID == match.toolCallID }) else {
            recentToolIntents[sessionID] = intents
            return nil
        }
        let intent = intents.remove(at: index)
        recentToolIntents[sessionID] = intents
        return intent
    }

    /// 权限请求先到、PreToolUse 后到（桥接并发）时，反向补上 tool_use_id。
    private func associatePendingPermissionWithToolStart(_ session: AgentSession) {
        if var current = session.pendingPermission, current.nativeToolCallID == nil,
           let intent = takeToolIntent(sessionID: session.id, tool: current.tool,
                                       inputHash: current.toolInputHash, agentID: current.originAgentID) {
            current.nativeToolCallID = intent.toolCallID
            session.pendingPermission = current
        }
        for index in session.pendingPermissionQueue.indices {
            var queued = session.pendingPermissionQueue[index]
            guard queued.nativeToolCallID == nil else { continue }
            guard let intent = takeToolIntent(sessionID: session.id, tool: queued.tool,
                                              inputHash: queued.toolInputHash,
                                              agentID: queued.originAgentID) else { continue }
            queued.nativeToolCallID = intent.toolCallID
            session.pendingPermissionQueue[index] = queued
        }
    }

    /// 工具真的执行完成（成功或失败）是“原生提示已经放行”的执行证据。
    /// 只在 tool_use_id 精确匹配当前请求时清卡；绝不按会话一把清空。
    private func resolveNativeExecutedPermission(_ message: DIMessage, session: AgentSession) {
        guard message.nativeMessageReplay != true,
              let callID = message.toolCallId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !callID.isEmpty,
              let request = session.pendingPermission,
              request.nativeToolCallID == callID else { return }

        recordApprovalDecision(request, session: session, decision: .nativeResolved)
        request.cancel?()
        session.pendingPermission = nil
        promoteQueuedPermissionIfNeeded(session)
        if session.pendingPermission == nil {
            session.status = session.pendingQuestion != nil ? .waitingAnswer
                : session.pendingPlanReview != nil ? .waitingPlanReview : .active
        }
        selectNextInteraction()
        publishToCompanion()
        AppDelegate.shared?.refreshDiagnostics(islandState: diagnosticsIslandState)
    }

    private func handleToolStart(_ message: DIMessage) {
        let session = findOrCreateSession(message)
        recordToolIntent(message, session: session)
        associatePendingPermissionWithToolStart(session)
        if let id = message.toolCallId, let index = session.events.firstIndex(where: { $0.toolCallId == id }) {
            if message.nativeEvent == "acp" || message.nativeEvent == "continue_snapshot" {
                session.updateEvent(at: index) { $0.tool = message.tool ?? session.events[index].tool }
                session.updateEvent(at: index) { $0.input = message.toolInput }
                if message.nativeMessageReplay != true, session.status != .completed, session.status != .observationUnavailable {
                    session.updateEvent(at: index) { $0.isComplete = false }
                    if index == session.events.lastIndex(where: { $0.isRunning }) { session.currentTool = session.events[index].tool }
                    reportIntegrationActivity(message, session: session)
                }
            }
            return
        }
        guard message.nativeMessageReplay != true else { return }
        let refreshCheckpoint = resumeSession(session, as: session.hasPendingInteraction ? session.status : .active)
        clearStaleInteraction(session)
        if !session.hasPendingInteraction { session.status = .active }
        let event = ToolEvent(tool: message.tool ?? "unknown", input: message.toolInput, toolCallId: message.toolCallId)
        session.appendEvent(event)
        session.currentTool = message.tool
        if refreshCheckpoint { persistSession(session) }
        audioEngine?.play(.toolStart, session: session)
        reportIntegrationActivity(message, session: session)
    }

    private func handleToolComplete(_ message: DIMessage) {
        let session = findOrCreateSession(message)
        resolveNativeExecutedPermission(message, session: session)
        if let callID = message.toolCallId {
            recentToolIntents[session.id]?.removeAll { $0.toolCallID == callID }
        }
        let preservesTerminalState = session.status == .completed || session.status == .observationUnavailable
        clearStaleInteraction(session)
        let matchingIndex = session.events.lastIndex {
            if let id = message.toolCallId { return $0.toolCallId == id }
            if session.agentType == .copilotCli || session.agentType == .grokTerminal,
               let input = message.toolInput, $0.input != input { return false }
            return $0.toolCallId == nil && $0.tool == (message.tool ?? "") && !$0.isComplete
        }
        let updatesToolMetadata = message.nativeEvent == "acp" || message.nativeEvent == "continue_snapshot"
        let existingTool = matchingIndex.map { session.events[$0].tool }
        let resultTool = updatesToolMetadata ? message.tool ?? existingTool : existingTool ?? message.tool
        let imageSummary: String?
        if resultTool?.lowercased() == "view_image", let bytes = message.toolResult?.utf8.count,
           bytes > ToolEventPersistencePolicy.maxResultUTF8Bytes {
            imageSummary = "[Image data omitted; original \(bytes) bytes]"
        } else {
            imageSummary = nil
        }
        let result = imageSummary ?? message.toolResult
        let textOutput = imageSummary == nil ? result : nil
        let linesRead = ToolEvent.estimateLinesRead(from: textOutput)
        let testResults = ToolEvent.parseTestResults(from: textOutput)
        if let idx = matchingIndex {
            if updatesToolMetadata {
                session.updateEvent(at: idx) { $0.tool = message.tool ?? session.events[idx].tool }
                session.updateEvent(at: idx) { $0.input = message.toolInput }
            }
            session.updateEvent(at: idx) { $0.result = result }
            session.updateEvent(at: idx) { $0.linesAdded = message.linesAdded }
            session.updateEvent(at: idx) { $0.linesRemoved = message.linesRemoved }
            session.updateEvent(at: idx) { $0.isComplete = true }
            if resolvedAgentType(for: message) == .claudeCode, session.events[idx].tool != "Subagent" {
                session.updateEvent(at: idx) { $0.completionUnconfirmed = false }
            }
            session.updateEvent(at: idx) { $0.linesRead = linesRead }
            session.updateEvent(at: idx) { $0.testResults = testResults }
        } else {
            // Amp 等接口只提供结果；也可能在应用启动前已发出开始事件。
            session.appendEvent(ToolEvent(tool: message.tool ?? "unknown", input: message.toolInput,
                result: result, linesAdded: message.linesAdded, linesRemoved: message.linesRemoved,
                isComplete: true, linesRead: linesRead, testResults: testResults, toolCallId: message.toolCallId))
        }
        if !preservesTerminalState { session.currentTool = session.events.last(where: { $0.isRunning })?.tool }
        if message.observedState == "error", message.nativeMessageReplay != true, !preservesTerminalState {
            if !session.hasPendingInteraction { session.status = .error }
            audioEngine?.play(.error, session: session)
        }
        updateTokenUsage(session: session, message: message)
        if preservesTerminalState, resolvedAgentType(for: message) == .claudeCode {
            persistSession(session)
        }
        if !preservesTerminalState { reportIntegrationActivity(message, session: session) }
    }

    private func handleStatus(_ message: DIMessage) {
        let session = findOrCreateSession(message)
        let previousStatus = session.status
        let wasClosed = previousStatus == .completed || previousStatus == .observationUnavailable
        let completionUnconfirmed = message.observedState == SessionStatus.completionUnconfirmed.rawValue
        let informational = message.statusIsAssistantReply == false && message.observedState == nil
        let preserveExistingState = (completionUnconfirmed || informational) && (session.hasPendingInteraction
            || [.completed, .error, .observationUnavailable, .waitingPermission, .waitingAnswer, .waitingPlanReview].contains(session.status))
        if let prompt = message.prompt, let id = nativeChatID(message, role: .user) {
            let wasCurrentPrompt = session.chatHistory.last(where: { $0.role == .user })?.id == id
            if let index = session.chatHistory.firstIndex(where: { $0.id == id }) {
                if prompt.isEmpty { session.chatHistory.remove(at: index) }
                else { session.replaceChatMessage(at: index, with: ChatMessage(id: id, timestamp: session.chatHistory[index].timestamp, role: .user, content: prompt)) }
            } else if !prompt.isEmpty {
                session.appendChatMessage(ChatMessage(id: id, timestamp: message.timestamp, role: .user, content: prompt))
            }
            if session.chatHistory.last(where: { $0.role == .user })?.id == id { session.prompt = prompt }
            else if wasCurrentPrompt { session.prompt = session.chatHistory.last(where: { $0.role == .user })?.content ?? "" }
        }
        let text = message.status ?? ""
        var latestMessage = true
        defer {
            let resumed = session.status != .completed && session.status != .observationUnavailable
            let knownState = message.observedState.flatMap(SessionStatus.init(rawValue:)) != nil
            if latestMessage, (!wasClosed || resumed), knownState || !text.isEmpty || !(message.prompt ?? "").isEmpty {
                reportIntegrationActivity(message, session: session)
            }
        }
        if message.status == "", message.statusIsAssistantReply == true,
           let id = nativeChatID(message, role: .assistant), let index = session.chatHistory.firstIndex(where: { $0.id == id }) {
            let wasLatest = index == session.chatHistory.indices.last
            session.chatHistory.remove(at: index)
            if wasLatest { session.agentResponse = session.chatHistory.last(where: { $0.role == .assistant })?.content ?? "" }
            latestMessage = wasLatest
        }
        if !text.isEmpty, message.statusIsAssistantReply != false {
            if let id = nativeChatID(message, role: .assistant) {
                if let index = session.chatHistory.firstIndex(where: { $0.id == id }) {
                    session.replaceChatMessage(at: index, with: ChatMessage(id: id, timestamp: session.chatHistory[index].timestamp, role: .assistant, content: text))
                    latestMessage = index == session.chatHistory.indices.last
                } else {
                    session.appendChatMessage(ChatMessage(id: id, timestamp: message.timestamp, role: .assistant, content: text))
                }
            } else if let lastIdx = session.chatHistory.indices.last, session.chatHistory[lastIdx].role == .assistant {
                session.replaceChatMessage(at: lastIdx, with: ChatMessage(
                    id: session.chatHistory[lastIdx].id, timestamp: Date(), role: .assistant, content: text
                ))
            } else {
                session.appendChatMessage(
                    ChatMessage(timestamp: Date(), role: .assistant, content: text)
                )
            }
            if latestMessage { session.agentResponse = text }
        }
        if latestMessage, !preserveExistingState, message.status != nil || message.observedState != nil { session.statusText = text }

        if completionUnconfirmed {
            // 准备停止不是最终结果，也不能替代仍在等待的用户交互或已知错误。
            if !preserveExistingState {
                session.status = .completionUnconfirmed
                session.currentTool = nil
            }
            // 保留既有的助手回复提示音；收到回复不等于确认整个会话完成。
            if message.statusIsAssistantReply == true, !text.isEmpty, message.nativeMessagePartial != true,
               message.nativeMessageReplay != true, latestMessage {
                playAssistantReplySoundDebounced(sessionId: session.id)
            }
            updateTokenUsage(session: session, message: message)
            persistSession(session)
            return
        }

        if message.nativeMessageReplay == true {
            updateTokenUsage(session: session, message: message)
            return
        }

        if let rawState = message.observedState,
           let observed = SessionStatus(rawValue: rawState),
           [.active, .idle, .waitingPermission, .waitingAnswer, .waitingPlanReview, .error].contains(observed) {
            if observed == .idle {
                if !isKimiCodeMessage(message) || !session.hasPendingInteraction { cancelPendingInteractions(session) }
                session.currentTool = nil
                selectNextInteraction()
            }
            let refreshCheckpoint: Bool
            if observed == .error {
                refreshCheckpoint = false
                if session.status != .completed && session.status != .observationUnavailable { session.status = observed }
            } else {
                refreshCheckpoint = resumeSession(session, as: observed)
            }
            if observed == .error { audioEngine?.play(.error, session: session) }
            else if observed == .idle, message.statusIsAssistantReply != false, !text.isEmpty,
                    message.nativeMessagePartial != true, message.nativeMessageReplay != true, latestMessage {
                playAssistantReplySoundDebounced(sessionId: session.id)
            }
            updateTokenUsage(session: session, message: message)
            if refreshCheckpoint || previousStatus == .completionUnconfirmed { persistSession(session) }
            if previousStatus != observed, !session.hasPendingInteraction,
               let kind = Self.attentionKind(for: observed) {
                recordTaskAttention(TaskAttentionEvent(sessionID: session.id, kind: kind))
            }
            return
        }

        if message.statusIsAssistantReply != nil {
            if message.statusIsAssistantReply == true, !text.isEmpty, message.nativeMessagePartial != true,
               message.nativeMessageReplay != true, latestMessage {
                playAssistantReplySoundDebounced(sessionId: session.id)
            }
            updateTokenUsage(session: session, message: message)
            return
        }
        let lower = text.lowercased()
        if lower.contains("compact") || lower.contains("context window") {
            audioEngine?.play(.contextCompacting, session: session)
        } else if lower.contains("error") || lower.contains("failed") || lower.contains("fatal") {
            if session.status != .completed && session.status != .observationUnavailable {
                session.status = .error
                audioEngine?.play(.error, session: session)
            }
        } else if !text.isEmpty, message.statusIsAssistantReply != false {
            // Assistant reply via Notification / progress — same chime as session end (user preference: "Session complete").
            playAssistantReplySoundDebounced(sessionId: session.id)
        }
        updateTokenUsage(session: session, message: message)
    }

    /// 原生消息 ID 派生为已有 UUID 字段，无需迁移历史库；重连更新也能定位同一条记录。
    private func nativeChatID(_ message: DIMessage, role: ChatMessage.ChatRole) -> UUID? {
        guard let id = message.nativeMessageId, !id.isEmpty, id.utf8.count <= 512, !id.utf8.contains(0) else { return nil }
        let key = message.sessionId + "\0" + role.rawValue + "\0" + id
        let bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Resolves the session for `sessionEnd` when hooks use `cursor-*` vs `claude_code-*` ids for the same run.
    private func sessionForEndMessage(_ message: DIMessage) -> AgentSession? {
        if let s = sessions.first(where: { $0.id == message.sessionId }) {
            return s
        }
        return sessionMatchingMirror(of: message)
    }

    private func playAssistantReplySoundDebounced(sessionId: String) {
        let now = Date().timeIntervalSince1970
        let last = lastAssistantReplySoundAt[sessionId] ?? 0
        guard now - last >= assistantReplySoundMinInterval else { return }
        lastAssistantReplySoundAt[sessionId] = now
        audioEngine?.play(.sessionEnd)
    }

    private func handleSubagentStart(_ message: DIMessage) {
        let parentId = message.parentSessionId ?? message.sessionId
        guard let parent = sessions.first(where: { $0.id == parentId && $0.status != .completed })
        else { return }
        if let subId = message.subagentId,
           let index = parent.events.firstIndex(where: { $0.tool == "Subagent" && $0.toolCallId == subId }) {
            // 已核实 Claude/Qwen 恢复同一子代理时重发 Start；连续重复仍只保留一条记录。
            if [AgentType.claudeCode.rawValue, AgentType.qwen.rawValue].contains(message.agentType ?? ""),
               message.nativeEvent == "SubagentStart",
               parent.events[index].completionUnconfirmed, !parent.events[index].isComplete {
                parent.updateEvent(at: index) { $0.completionUnconfirmed = false }
                parent.lastActivityTime = Date()
                reportIntegrationActivity(message, session: parent)
            }
            return
        }
        let subId = message.subagentId ?? UUID().uuidString
        if !parent.subagentIds.contains(subId) {
            parent.subagentIds.append(subId)
        }
        parent.lastActivityTime = Date()
        let event = ToolEvent(tool: "Subagent", input: message.prompt, toolCallId: message.subagentId)
        parent.appendEvent(event)
        reportIntegrationActivity(message, session: parent)
    }

    private func handleSubagentEnd(_ message: DIMessage) {
        let parentId = message.parentSessionId ?? message.sessionId
        guard let parent = sessions.first(where: { $0.id == parentId && $0.status != .completed })
        else { return }
        let provisional = message.subagentEndIsProvisional == true
        // 未确认的结束不能用旧协议的“最后一个子代理”兜底匹配。
        if provisional && message.subagentId == nil { return }
        let matchingIndex: Int?
        if let subId = message.subagentId {
            guard let index = parent.events.lastIndex(where: {
                $0.tool == "Subagent" && $0.toolCallId == subId && !$0.isComplete
            }) else { return }
            matchingIndex = index
            if !provisional { parent.subagentIds.removeAll { $0 == subId } }
        } else {
            matchingIndex = parent.events.lastIndex(where: { $0.tool == "Subagent" && !$0.isComplete })
        }
        if provisional, let idx = matchingIndex {
            guard !parent.events[idx].completionUnconfirmed else { return }
            parent.updateEvent(at: idx) { $0.completionUnconfirmed = true }
            parent.lastActivityTime = Date()
            if parent.currentTool == "Subagent" {
                parent.currentTool = parent.events.last(where: { $0.isRunning })?.tool
            }
            reportIntegrationActivity(message, session: parent)
            return
        }
        parent.lastActivityTime = Date()
        updateTokenUsage(session: parent, message: message)
        if let idx = matchingIndex {
            parent.updateEvent(at: idx) { $0.isComplete = true }
            parent.updateEvent(at: idx) { $0.completionUnconfirmed = false }
            let hasCodewhaleOutcome = resolvedAgentType(for: message) == .deepseek && message.nativeEvent == "subagent_complete"
            if hasCodewhaleOutcome {
                parent.updateEvent(at: idx) { $0.result = message.toolResult }
                parent.updateEvent(at: idx) { $0.nativeCompletionStatus = message.status }
            } else {
                parent.updateEvent(at: idx) { $0.result = "Completed" }
            }
            if parent.currentTool == "Subagent" {
                parent.currentTool = parent.events.last(where: { $0.isRunning })?.tool
            }
            if hasCodewhaleOutcome { persistSession(parent) }
            reportIntegrationActivity(message, session: parent)
        }
    }

    private func handleContextCompact(_ message: DIMessage) {
        let session = findOrCreateSession(message)
        guard message.nativeMessageReplay != true else { return }
        if Self.pairedCompactionAgents.contains(session.agentType), message.nativeEvent == "PreCompact",
           session.hasPendingInteraction || [.waitingPermission, .waitingAnswer, .waitingPlanReview, .error, .completed].contains(session.status) {
            return
        }
        let refreshCheckpoint = resumeSession(session, as: .compacting)
        session.statusText = message.status ?? "Context compacting..."
        audioEngine?.play(.contextCompacting, session: session)
        updateTokenUsage(session: session, message: message)
        if refreshCheckpoint || isCodexTurnObservation(message) { persistSession(session) }
        reportIntegrationActivity(message, session: session)
        // 有原生压缩结果的入口等待事实，不用旧客户端的计时器推断恢复。
        if isKimiCodeMessage(message), message.nativeEvent == "kimi_code.PreCompact" { return }
        if isCodexTurnObservation(message), message.nativeEvent == "PreCompact" { return }
        if Self.pairedCompactionAgents.contains(session.agentType), message.nativeEvent == "PreCompact" { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak session] in
            self?.performPersistedOperation { [weak self, weak session] in
                // 只在 session 仍存在且仍处于 compacting 时恢复。
                guard let self, let session, self.sessions.contains(where: { $0 === session }) else { return }
                if var observation = session.kimiCodeApprovalObservation {
                    guard observation.baseStatus == .compacting,
                          session.status != .completed, session.status != .observationUnavailable else { return }
                    observation.baseStatus = .active
                    session.kimiCodeApprovalObservation = observation
                    self.applyKimiCodeProjection(session)
                    self.persistSession(session)
                } else if session.status == .compacting {
                    session.status = .active
                }
            }
        }
    }

    private func handleRecap(_ message: DIMessage) {
        let session: AgentSession
        if message.nativeEvent == "PostCompact", Self.pairedCompactionAgents.contains(resolvedAgentType(for: message)) {
            // 压缩成功仅补充原会话摘要，不能复活已结束会话或覆盖正在等待的交互。
            guard message.nativeMessageReplay != true, let current = sessionById(message.sessionId),
                  current.agentType == resolvedAgentType(for: message),
                  current.status != .completed, current.status != .observationUnavailable else { return }
            session = current
            if session.status == .compacting && !session.hasPendingInteraction {
                session.status = .active
                session.statusText = ""
            }
            if session.agentType == .grokTerminal {
                // Grok 只报告压缩结束。保留已有摘要，不将结束通知当作新摘要。
                reportIntegrationActivity(message, session: session)
                return
            }
        } else {
            session = findOrCreateSession(message)
        }
        session.recapText = message.recapText
        if let recap = message.recapText, !recap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            SessionSummarizer.markClientReported(session.id)
        }
        if session.status != .completed, session.status != .observationUnavailable,
           !(message.recapText ?? "").isEmpty { reportIntegrationActivity(message, session: session) }
    }

    /// Legacy activity may imply an external response; native requests require
    /// their matching resolution because unrelated tools can run concurrently.
    private func clearStaleInteraction(_ session: AgentSession) {
        if session.kimiCodeApprovalObservation != nil, session.hasPendingInteraction { return }
        var clearedInteraction = false

        switch session.status {
        case .waitingPermission where session.pendingPermission?.nativeRequestId == nil
            && session.pendingPermission?.toolInputHash == nil
            && session.pendingPermission?.nativeToolCallID == nil:
            session.pendingPermission?.cancel?()
            session.pendingPermissionQueue.forEach { $0.cancel?() }
            session.pendingPermission = nil
            session.pendingPermissionQueue.removeAll()
            session.status = .active
            clearedInteraction = true
        case .waitingAnswer where session.pendingQuestion?.nativeRequestId == nil:
            session.pendingQuestion?.cancel?()
            session.pendingQuestion = nil
            session.status = .active
            clearedInteraction = true
        case .waitingPlanReview:
            session.pendingPlanReview?.cancel?()
            session.pendingPlanReview = nil
            session.status = .active
            clearedInteraction = true
        default:
            break
        }

        if session.hasPendingInteraction {
            session.status = session.pendingPermission != nil ? .waitingPermission
                : session.pendingQuestion != nil ? .waitingAnswer : .waitingPlanReview
        }

        if clearedInteraction {
            selectNextInteraction()
        }
    }

    private func updateTokenUsage(session: AgentSession, message: DIMessage) {
        if message.usageIsCumulative == true {
            // 重复及乱序到达的会话快照都不能重复计费或回退已观测用量。
            if let t = message.tokensIn { session.tokenUsage.inputTokens = max(session.tokenUsage.inputTokens, t) }
            if let t = message.tokensOut { session.tokenUsage.outputTokens = max(session.tokenUsage.outputTokens, t) }
            if let t = message.totalTokens { session.tokenUsage.totalTokens = max(session.tokenUsage.totalTokens, t) }
            if let c = message.costUSD { session.tokenUsage.estimatedCostUSD = max(session.tokenUsage.estimatedCostUSD, c) }
        } else {
            if let t = message.tokensIn { session.tokenUsage.inputTokens += t }
            if let t = message.tokensOut { session.tokenUsage.outputTokens += t }
            if let t = message.totalTokens { session.tokenUsage.totalTokens = t }
            if let c = message.costUSD { session.tokenUsage.estimatedCostUSD += c }
        }
        if let m = message.model, !m.isEmpty { session.tokenUsage.model = m }
    }

    /// 内存缺失不等于新会话。只查询精确 ID；关闭历史不能被迟到事件重建为空壳。
    private func restoreArchivedSessionIfNeeded(_ message: DIMessage, activate: Bool = true) -> Bool {
        if sessionById(message.sessionId) != nil || sessionMatchingMirror(of: message) != nil { return true }
        guard let persistenceManager else { return true }
        do {
            var restored = try persistenceManager.sessionState(sessionId: message.sessionId)
            let source = mirrorSource(for: message)
            if restored == nil, let source, let suffix = mirroredSessionSuffix(from: message.sessionId) {
                let candidates: [AgentType] = source == .claudeCode ? [.cursor, .trae, .windsurf] : [.claudeCode]
                var matches: [SessionHistoryState] = []
                for candidate in candidates {
                    if let stored = try persistenceManager.sessionState(sessionId: candidate.rawValue + "-" + suffix),
                       source == .claudeCode ? stored.agentType == candidate : (stored.agentType == .claudeCode || stored.agentType == source) {
                        matches.append(stored)
                    }
                }
                guard matches.count <= 1 else { return false }
                restored = matches.first
            }
            guard let stored = restored else {
                nativeTurns.removeValue(forKey: message.sessionId)
                if unsavedKimiBackgroundTasks.removeValue(forKey: message.sessionId) != nil {
                    unsavedSessionIDs.remove(message.sessionId)
                }
                return true
            }
            // Claude 兼容钩子可能实际属于已关闭的 IDE，依据恢复到的拥有者再核对一次。
            guard ZeroConfigManager.acceptsActivity(from: stored.agentType) else { return false }
            let incomingAgent = AgentType.from(message.agentType)
                ?? message.sessionId.split(separator: "-", maxSplits: 1).first.flatMap { AgentType(rawValue: String($0)) }
            let allowedMirror = source == .claudeCode && isCursorFamily(stored.agentType)
                || source.map { isCursorFamily($0) && stored.id.hasPrefix("claude_code-")
                    && (stored.agentType == .claudeCode || stored.agentType == $0) } == true
            guard incomingAgent == nil || incomingAgent == stored.agentType || allowedMirror,
                  stored.sourceNamespace == message.sourceNamespace,
                  stored.sourceInstanceId == message.sourceInstanceId,
                  stored.nativeTaskId == message.nativeTaskId else { return false }

            if source == .claudeCode, isCursorFamily(stored.agentType),
               message.type == .sessionStart || message.type == .sessionEnd { return false }
            if let source, isCursorFamily(source), stored.agentType == .claudeCode,
               let suffix = mirroredSessionSuffix(from: message.sessionId) {
                for other in [AgentType.cursor, .trae, .windsurf] where other != source {
                    if try persistenceManager.sessionState(sessionId: other.rawValue + "-" + suffix) != nil { return false }
                }
            }

            let isClosed = stored.status == .completed || stored.status == .observationUnavailable
            let museResume = stored.agentType == .muse && stored.status == .observationUnavailable
                && message.nativeEvent?.hasPrefix("muse.report.") == true
            if isClosed && !museResume {
                // 迟到的旧轮通知不能把已归档的任务恢复成进行中或清除未读标记。
                if incomingAgent == .cursor, message.nativeEvent == "stop" { return false }
                if Self.pairedCompactionAgents.contains(stored.agentType), message.nativeEvent == "PreCompact" { return false }
                if isKimiCodeMessage(message), message.nativeEvent == "kimi_code.UserPromptSubmit" { return false }
                guard message.nativeMessageReplay != true else { return false }
                switch message.type {
                case .sessionStart, .toolStart, .contextCompact, .permissionRequest, .question, .planReview:
                    break
                case .statusUpdate, .progress:
                    guard let raw = message.observedState, let state = SessionStatus(rawValue: raw),
                          [.active, .idle, .waitingPermission, .waitingAnswer, .waitingPlanReview].contains(state) else { return false }
                default:
                    return false
                }
            }
            guard activate else { return true }
            guard let session = try persistenceManager.restoreSession(sessionId: stored.id) else { return false }
            if isClosed, message.type == .sessionStart {
                var canonical = message
                canonical.sessionId = session.id
                let ids = [nativeChatID(message, role: .user), nativeChatID(canonical, role: .user)].compactMap { $0 }
                guard !session.chatHistory.contains(where: { ids.contains($0.id) }) else { return false }
            }
            if isClosed, message.type == .toolStart, let id = message.toolCallId,
               session.events.contains(where: { $0.toolCallId == id }) { return false }
            if let source, isCursorFamily(source), session.agentType == .claudeCode { session.agentType = source }
            let index = sessions.count
            sessions.append(session)
            updateIndexForAppend(session, at: index)
            return true
        } catch {
            // 保留存储层错误，下一次消息可重试；不可把读取失败当成不存在。
            return false
        }
    }

    /// Interactive requests fold mirrored hook ids (`cursor-*` / `claude_code-*` same suffix) like `findOrCreateSession`.
    private func findOrCreateSessionForInteraction(_ message: DIMessage) -> AgentSession {
        let session = sessionById(message.sessionId)
            ?? sessionMatchingMirror(of: message)
            ?? createNewSession(from: message)

        if session.status == .compacting, [.qwen, .qoder].contains(session.agentType) {
            session.statusText = ""
        }
        session.lastActivityTime = Date()
        loadApprovalGraphIfNeeded(sessionID: session.id)
        return session
    }

    private func findOrCreateSession(_ message: DIMessage) -> AgentSession {
        let session = sessionById(message.sessionId)
            ?? sessionMatchingMirror(of: message)
            ?? createNewSession(from: message)

        session.lastActivityTime = Date()
        loadApprovalGraphIfNeeded(sessionID: session.id)
        return session
    }

    // MARK: - Session resolution helpers

    private func rebuildSessionIndex() {
        sessionIndex.removeAll()
        suffixCache.removeAll()
        subagentMap.removeAll()
        for (i, session) in sessions.enumerated() {
            sessionIndex[session.id] = i
            if let suffix = mirroredSessionSuffix(from: session.id) {
                suffixCache[session.id] = suffix
            }
            // 构建 subagent 关系
            for childId in session.subagentIds {
                if let child = sessions.first(where: { $0.id == childId }) {
                    subagentMap[session.id, default: []].append(child)
                }
            }
        }
    }

    private func updateIndexForAppend(_ session: AgentSession, at index: Int) {
        sessionIndex[session.id] = index
        if let suffix = mirroredSessionSuffix(from: session.id) {
            suffixCache[session.id] = suffix
        }
    }

    private func removeIndexForSession(_ sessionId: String) {
        sessionIndex.removeValue(forKey: sessionId)
        suffixCache.removeValue(forKey: sessionId)
        recapInFlight.remove(sessionId)
        SessionSummarizer.forget(sessionId)
    }

    /// 会话完成时异步生成一次 LLM 摘要；无密钥或失败时静默跳过，卡片回退本地归纳。
    private func scheduleLLMRecap(for session: AgentSession) {
        guard SessionSummarizer.isAvailable, !recapInFlight.contains(session.id) else { return }
        let sessionID = session.id
        recapInFlight.insert(sessionID)
        Task { @MainActor [weak self] in
            defer { self?.recapInFlight.remove(sessionID) }
            guard let self, let target = self.sessionById(sessionID),
                  let recap = await SessionSummarizer.summarize(target) else { return }
            target.recapText = recap
            self.persistSession(target)
        }
    }

    /// 手动生成摘要：用于已完成但没有摘要的旧会话。
    func generateRecap(for session: AgentSession) {
        guard SessionSummarizer.isAvailable, !recapInFlight.contains(session.id) else { return }
        let sessionID = session.id
        recapInFlight.insert(sessionID)
        Task { @MainActor [weak self] in
            defer { self?.recapInFlight.remove(sessionID) }
            guard let self, let target = self.sessionById(sessionID) else { return }
            if let recap = await SessionSummarizer.summarize(target, force: true) {
                target.recapText = recap
                self.persistSession(target)
            }
        }
    }

    /// 后台静默回填：启动后先等一会儿，再串行把历史会话的摘要补齐。
    private var recapSchedulerTask: Task<Void, Never>?
    private var recapBackfillTask: Task<Void, Never>?
    private var recapInFlight = Set<String>()

    private func forgetSessionState(_ sessionID: String) {
        if let session = sessionById(sessionID) { quickReply.forget(session) }
        recapInFlight.remove(sessionID)
        recentToolIntents.removeValue(forKey: sessionID)
        approvalAuditCache.removeValue(forKey: sessionID)
        SessionSummarizer.forget(sessionID)
    }

    func startRecapBackfillScheduler() {
        guard recapSchedulerTask == nil else { return }
        recapSchedulerTask = Task { @MainActor [weak self] in
            // 避开冷启动与首屏渲染。
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            while !Task.isCancelled {
                await self?.backfillAllRecaps()
                try? await Task.sleep(nanoseconds: 600_000_000_000)
            }
        }
    }

    /// 关闭自动摘要后取消后台循环；再次开启时重新启动。
    func stopRecapBackfillScheduler() {
        recapSchedulerTask?.cancel()
        recapSchedulerTask = nil
        recapBackfillTask?.cancel()
        recapBackfillTask = nil
    }

    /// 串行处理，每次最多 20 个，避免长时间占满模型与 GPU。
    private func backfillAllRecaps() async {
        guard SessionSummarizer.isEnabled else { return }
        let pending = sessions.filter {
            SessionSummarizer.shouldSummarize($0)
        }.sorted { $0.lastActivityTime > $1.lastActivityTime }.prefix(20)
        guard !pending.isEmpty else { return }

        for session in pending {
            if Task.isCancelled { return }
            if let recap = await SessionSummarizer.summarize(session) {
                session.recapText = recap
                persistSession(session)
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
    }

    /// 面板展开时的即时补位：只补最近一个，其余交给后台调度。
    func backfillRecaps(limit: Int = 1) {
        guard SessionSummarizer.isEnabled, recapBackfillTask == nil else { return }
        let candidates = sessions.filter {
            ($0.recapText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && ($0.status == .completed || $0.status == .completionUnconfirmed)
                && !$0.events.isEmpty
        }.sorted { $0.lastActivityTime > $1.lastActivityTime }.prefix(limit)
        guard !candidates.isEmpty else { return }
        recapBackfillTask = Task { @MainActor [weak self] in
            for session in candidates {
                if let recap = await SessionSummarizer.summarize(session) {
                    session.recapText = recap
                    self?.persistSession(session)
                }
                try? await Task.sleep(nanoseconds: 600_000_000)
            }
            self?.recapBackfillTask = nil
        }
    }

    private func sessionById(_ sessionId: String) -> AgentSession? {
        if sessionIndex.isEmpty && !sessions.isEmpty { rebuildSessionIndex() }
        guard let index = sessionIndex[sessionId] else { return nil }
        guard index < sessions.count, sessions[index].id == sessionId else {
            rebuildSessionIndex()
            guard let freshIndex = sessionIndex[sessionId] else { return nil }
            return sessions[freshIndex]
        }
        return sessions[index]
    }

    private func createNewSession(from message: DIMessage) -> AgentSession {
        let agentType = resolvedAgentType(for: message)
        var startTime = Date()
        if let namespace = message.sourceNamespace, let instance = message.sourceInstanceId {
            startTime = persistenceManager?.observationStartTime(sessionId: message.sessionId, namespace: namespace,
                instance: instance) ?? observationWallClock()
        }
        let session = AgentSession(
            id: message.sessionId,
            agentType: agentType,
            terminal: message.terminal ?? "",
            workingDirectory: message.workingDir ?? "",
            prompt: message.prompt ?? "",
            startTime: startTime
        )
        if message.hasObservationMetadata {
            session.sourceNamespace = message.sourceNamespace
            session.sourceInstanceId = message.sourceInstanceId
            session.nativeTaskId = message.nativeTaskId
            session.status = .observationUnavailable
        }
        let index = sessions.count
        sessions.append(session)
        updateIndexForAppend(session, at: index)
        return session
    }

    // MARK: - 任务提醒

    private static let maxQueuedPermissions = 16

    private static func samePermissionRequest(_ lhs: PendingPermission, as rhs: PendingPermission) -> Bool {
        sameNativeRequest(lhs.nativeRequestId, rhs.nativeRequestId)
            && lhs.requestingAgent == rhs.requestingAgent && lhs.tool == rhs.tool
            && lhs.description == rhs.description && lhs.diff == rhs.diff
            && lhs.filePath == rhs.filePath && lhs.toolInput == rhs.toolInput
            && lhs.originAgentID == rhs.originAgentID
    }

    private static func sameNativeRequest(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, !lhs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return lhs == rhs
    }

    private static func attentionKind(for status: SessionStatus) -> TaskAttentionEvent.Kind? {
        switch status {
        case .waitingPermission: return .permission
        case .waitingAnswer: return .question
        case .waitingPlanReview: return .planReview
        default: return nil
        }
    }

    private func recordTaskAttention(_ event: TaskAttentionEvent) {
        // 关闭期间仍更新代次，重新开启不能让旧排队提醒认领新请求。
        taskAttentionEvents[event.sessionID, default: [:]][event.kind] = event
        guard TaskAttentionSettings.isEnabled() else { return }
        onTaskAttention?(event)
    }

    /// 展示可能要等待滑动完成；旧完成结果或已处理请求不能在等待后抢回显示权。
    func isCurrentTaskAttention(_ event: TaskAttentionEvent) -> Bool {
        guard TaskAttentionSettings.isEnabled(),
              taskAttentionEvents[event.sessionID]?[event.kind]?.id == event.id,
              let session = sessionById(event.sessionID) else { return false }
        switch event.kind {
        case .replyAvailable:
            guard let target = session.quickReplyTarget else { return false }
            return event.requestID == target.generation && canPresentReplyAttention(target, session: session)
        case .completion:
            return session.status == .completed && session.completionNeedsReview
                && session.completedAt == event.completedAt && !session.hasPendingInteraction
        case .permission:
            if event.requestID != nil {
                if let pending = session.pendingPermission,
                   Self.sameNativeRequest(event.nativeRequestID, pending.nativeRequestId)
                    || event.requestID == pending.id {
                    return true
                }
                return session.pendingPermissionQueue.contains {
                    Self.sameNativeRequest(event.nativeRequestID, $0.nativeRequestId) || event.requestID == $0.id
                }
            }
            guard event.requestID == nil, !session.hasPendingInteraction,
                  session.status == .waitingPermission else { return false }
            if let nativeID = event.nativeRequestID {
                return session.kimiCodeApprovalObservation?.pending[nativeID] != nil
            }
            return true
        case .question:
            if event.requestID != nil, let pending = session.pendingQuestion {
                return Self.sameNativeRequest(event.nativeRequestID, pending.nativeRequestId)
                    || event.requestID == pending.id
            }
            return event.requestID == nil && !session.hasPendingInteraction && session.status == .waitingAnswer
        case .planReview:
            if event.requestID != nil, let pending = session.pendingPlanReview {
                let native = planAttentionNativeIDs[session.id]
                return event.requestID == pending.id || (native?.requestID == pending.id
                    && Self.sameNativeRequest(event.nativeRequestID, native?.nativeID))
            }
            return event.requestID == nil && !session.hasPendingInteraction && session.status == .waitingPlanReview
        }
    }
}
