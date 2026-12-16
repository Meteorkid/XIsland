import Foundation
import Observation
import SwiftUI
import DIShared

enum SessionStatus: String, Codable, Sendable {
    case active
    case idle
    case thinking
    case waitingPermission
    case waitingAnswer
    case waitingPlanReview
    case completed
    case error
    case compacting
    case observationUnavailable
    case completionUnconfirmed

    var color: String {
        switch self {
        case .active: "cyan"
        case .idle: "green"
        case .thinking: "purple"
        case .waitingPermission, .waitingAnswer, .waitingPlanReview: "orange"
        case .completed, .observationUnavailable, .completionUnconfirmed: "gray"
        case .error: "red"
        case .compacting: "yellow"
        }
    }

    /// 排序优先级：数值越小越靠前
    var statusPriority: Int {
        switch self {
        case .error:             return 0  // 出错需要关注
        case .waitingPermission: return 1  // 等待用户授权
        case .waitingAnswer:     return 2  // 等待用户回答
        case .waitingPlanReview: return 3  // 等待计划审核
        case .active:            return 4  // 正在运行
        case .thinking:          return 5  // 思考中
        case .compacting:        return 6  // 压缩中
        case .idle:              return 7  // 空闲
        case .completionUnconfirmed: return 8
        case .completed:         return 9  // 已完成
        case .observationUnavailable: return 10
        }
    }

    /// SwiftUI Color for animation effects
    var uiColor: Color {
        switch self {
        case .active: .cyan
        case .idle: .green
        case .thinking: .purple
        case .waitingPermission, .waitingAnswer, .waitingPlanReview: .orange
        case .completed, .observationUnavailable, .completionUnconfirmed: .gray
        case .error: .red
        case .compacting: .yellow
        }
    }

    var displayName: String {
        switch self {
        case .active: return L10n.statusActive
        case .idle: return L10n.statusIdle
        case .thinking: return L10n.statusThinking
        case .waitingPermission: return L10n.statusWaitingPermission
        case .waitingAnswer: return L10n.statusWaitingAnswer
        case .waitingPlanReview: return L10n.statusWaitingPlanReview
        case .completed: return L10n.statusCompleted
        case .error: return L10n.statusError
        case .compacting: return L10n.statusCompacting
        case .observationUnavailable: return L10n.statusObservationUnavailable
        case .completionUnconfirmed: return L10n.completionUnconfirmed
        }
    }
}

struct ChatMessage: Identifiable, Sendable, Equatable {
    let id: UUID
    let timestamp: Date
    let role: ChatRole
    let content: String

    init(id: UUID = UUID(), timestamp: Date, role: ChatRole, content: String) {
        self.id = id
        self.timestamp = timestamp
        self.role = role
        self.content = content
    }

    enum ChatRole: String, Sendable {
        case user
        case assistant
        case system
    }
}

struct TokenUsage: Sendable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var totalTokens: Int = 0
    var estimatedCostUSD: Double = 0.0
    var model: String = ""

    var formattedTokens: String {
        let total = totalTokens > 0 ? totalTokens : inputTokens + outputTokens
        if total == 0 { return "" }
        if total < 1000 { return "\(total)" }
        if total < 1_000_000 { return String(format: "%.1fK", Double(total) / 1000) }
        return String(format: "%.2fM", Double(total) / 1_000_000)
    }

    var formattedCost: String {
        if estimatedCostUSD <= 0 { return "" }
        if estimatedCostUSD < 0.01 { return "<$0.01" }
        return String(format: "$%.2f", estimatedCostUSD)
    }
}

struct GitCheckpoint: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let hash: String
    let message: String
}

@Observable
final class AgentSession: Identifiable {
    let id: String
    /// 不入库。恢复历史、重建同名会话时不能继承旧目标或未发送正文。
    let replyIdentity = UUID()
    var quickReplyTarget: QuickReplyTarget?
    var acceptedReplyID: UUID?
    /// May be updated when bridging both Cursor and Claude hooks for the same logical session (mirrored id suffix).
    var agentType: AgentType
    let startTime: Date
    var terminal: String
    var workingDirectory: String
    var prompt: String

    var status: SessionStatus = .active
    var events: [ToolEvent] = [] { didSet { eventMutationVersion &+= 1 } }
    var currentTool: String?
    var statusText: String = ""
    var lastActivityTime: Date = Date()
    var agentResponse: String = ""

    var tokenUsage = TokenUsage()
    var chatHistory: [ChatMessage] = [] { didSet { chatMutationVersion &+= 1 } }
    @ObservationIgnored private var eventMutationVersion: UInt = 0
    @ObservationIgnored private var chatMutationVersion: UInt = 0
    @ObservationIgnored private var trackedEventVersion: UInt = 0
    @ObservationIgnored private var trackedChatVersion: UInt = 0
    @ObservationIgnored private var requiresFullChildScan = true
    @ObservationIgnored private var changedEvents: [UUID: ToolEvent] = [:]
    @ObservationIgnored private var changedMessages: [UUID: ChatMessage] = [:]

    var activityRevision: UInt {
        _ = events.count // 保留SwiftUI对事件数组的观察，不在每帧遍历完整历史。
        return eventMutationVersion
    }

    var pendingChildChanges: (events: [ToolEvent], messages: [ChatMessage])? {
        guard !requiresFullChildScan, trackedEventVersion == eventMutationVersion,
              trackedChatVersion == chatMutationVersion else { return nil }
        return (Array(changedEvents.values), Array(changedMessages.values))
    }

    var childRevision: SessionChildRevision {
        SessionChildRevision(eventVersion: eventMutationVersion, chatVersion: chatMutationVersion)
    }

    private func beginTrackedChildMutation() {
        if trackedEventVersion != eventMutationVersion || trackedChatVersion != chatMutationVersion {
            requiresFullChildScan = true
        }
    }

    func appendEvent(_ event: ToolEvent) {
        beginTrackedChildMutation()
        events.append(event); changedEvents[event.id] = event
        trackedEventVersion = eventMutationVersion
    }

    func replaceEvent(at index: Int, with event: ToolEvent) {
        beginTrackedChildMutation()
        events[index] = event; changedEvents[event.id] = event
        trackedEventVersion = eventMutationVersion
    }

    func updateEvent(at index: Int, _ update: (inout ToolEvent) -> Void) {
        var event = events[index]
        update(&event)
        replaceEvent(at: index, with: event)
    }

    func appendChatMessage(_ message: ChatMessage) {
        beginTrackedChildMutation()
        chatHistory.append(message); changedMessages[message.id] = message
        trackedChatVersion = chatMutationVersion
    }

    func replaceChatMessage(at index: Int, with message: ChatMessage) {
        beginTrackedChildMutation()
        chatHistory[index] = message; changedMessages[message.id] = message
        trackedChatVersion = chatMutationVersion
    }

    func markChildrenPersisted() {
        changedEvents.removeAll(keepingCapacity: true); changedMessages.removeAll(keepingCapacity: true)
        trackedEventVersion = eventMutationVersion; trackedChatVersion = chatMutationVersion
        requiresFullChildScan = false
    }

    /// 后台保存期间新增的变更仍需重试，不能被旧快照的成功回执清除。
    @discardableResult
    func markChildrenPersisted(ifUnchangedSince revision: SessionChildRevision) -> Bool {
        guard childRevision == revision else { return false }
        markChildrenPersisted()
        return true
    }
    var subagentIds: [String] = []
    var parentSessionId: String?
    var checkpoints: [GitCheckpoint] = []

    var recapText: String?

    var completedAt: Date?
    var completionNeedsReview: Bool = false
    var sourceNamespace: String?
    var sourceInstanceId: String?
    var nativeTaskId: String?
    var observationEndedAt: Date?
    var kimiCodeApprovalObservation: KimiCodeApprovalObservation?
    var windowNumber: Int?
    var termSessionId: String?
    /// Hook bridge 的父进程；仅用于运行时诊断，不写入历史。
    var processId: Int32?
    /// tmux 等复用器外层宿主的终端身份；`termSessionId` 仍表示内层 pane。
    var hostTermSessionId: String?
    var tmuxSocketPath: String?

    var pendingPermission: PendingPermission?
    /// 同一会话中并发到达、尚未轮到展示的权限请求。参考 AgentBar 的审批队列：
    /// 后来者不再取消前一个阻塞 hook，当前请求处理完后再晋级。
    var pendingPermissionQueue: [PendingPermission] = []
    var pendingQuestion: PendingQuestion?
    var pendingPlanReview: PendingPlanReview?

    var pendingPermissionDepth: Int {
        (pendingPermission == nil ? 0 : 1) + pendingPermissionQueue.count
    }

    var hasPendingInteraction: Bool {
        pendingPermission != nil || pendingQuestion != nil || pendingPlanReview != nil
    }

    var hasRunningSubagents: Bool {
        events.contains { $0.tool == "Subagent" && $0.isRunning }
    }

    var workspaceName: String {
        if workingDirectory.isEmpty { return agentType.shortName }
        var name = (workingDirectory as NSString).lastPathComponent
        if name.hasPrefix(".") { name = String(name.dropFirst()) }
        if name.isEmpty { return agentType.shortName }
        return name
    }

    var displayTitle: String {
        let titlePrompt = agentType == .codex ? CodexPromptText.normalized(prompt) : prompt
        if !titlePrompt.isEmpty {
            let trimmed = titlePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let firstLine = trimmed.components(separatedBy: .newlines).first ?? trimmed
            if firstLine.count > 40 {
                return String(firstLine.prefix(38)) + "..."
            }
            return firstLine
        }
        return workspaceName
    }

    var hasPromptTitle: Bool {
        let titlePrompt = agentType == .codex ? CodexPromptText.normalized(prompt) : prompt
        return !titlePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var duration: TimeInterval { (completedAt ?? observationEndedAt ?? Date()).timeIntervalSince(startTime) }

    var formattedDuration: String {
        let mins = Int(duration) / 60
        if mins < 1 { return "<1m" }
        if mins < 60 { return "\(mins)m" }
        return "\(mins / 60)h\(mins % 60)m"
    }

    var lastActivity: String {
        if !hasPendingInteraction, status != .completed, status != .observationUnavailable,
           let text = kimiCodeApprovalObservation?.displayedText { return text }
        if status == .completionUnconfirmed { return L10n.completionUnconfirmed }
        if status == .observationUnavailable {
            return observationEndedAt == nil ? L10n.statusObservationUnavailable : L10n.observationInterrupted
        }
        if let tool = currentTool {
            return "Running \(tool)"
        }
        if let last = events.last {
            if last.completionUnconfirmed { return "\(last.displayName): \(last.summary)" }
            return last.isComplete ? "\(last.tool) done" : "Running \(last.tool)"
        }
        return statusText.isEmpty ? "Working..." : statusText
    }

    var isSubagent: Bool { parentSessionId != nil }

    init(id: String, agentType: AgentType, terminal: String = "", workingDirectory: String = "", prompt: String = "", startTime: Date = Date()) {
        self.id = id
        self.agentType = agentType
        self.startTime = startTime
        self.terminal = terminal
        self.workingDirectory = workingDirectory
        self.prompt = prompt
    }
}

struct PendingPermission {
    let id = UUID()
    let state = InteractionRequestState()
    let requestingAgent: AgentType
    let tool: String
    let description: String
    let diff: String?
    let filePath: String?
    let respond: @Sendable (Bool) -> Void
    var delivery: InteractionDelivery? = nil
    var cancel: (@Sendable () -> Void)? = nil
    var nativeRequestId: String? = nil
    var toolInput: String? = nil
    /// 从 tool_input 派生的只读文件改动预览；不读取目标文件，也不参与决策。
    var diffPreview: PermissionDiffPreview? = nil
    /// Claude 子代理发起请求时携带的 `agent_id`；请求仍归属父会话展示。
    var originAgentID: String? = nil
    /// 与 hook 的 300 秒超时对齐；bridge 退出后不能把卡片无限期留在岛上。
    var expiresAt: Date = Date().addingTimeInterval(PendingPermission.defaultLease)
    /// Cursor 的 shell/MCP hook 只在 deny 分支生效；allow 会被宿主丢弃后继续弹原生确认。
    /// 这类来源只提供「拒绝」和「交回原生确认」，不能在岛上伪造批准。
    var canApprove: Bool = true
    /// 请求到达时间；只用于审计延迟，不参与租约判断。
    var createdAt: Date = Date()
    /// `tool_input` 的规范化哈希；用于与 PreToolUse 的 tool_use_id 对齐。
    var toolInputHash: String? = nil
    /// 从 PreToolUse 关联到的原生 tool_use_id；客户端回传 PostToolUse 时据此精确清卡。
    var nativeToolCallID: String? = nil

    static let defaultLease: TimeInterval = 310

    var canDenyWithReason: Bool {
        PermissionHookContract.supportsDenialMessage(requestingAgent.rawValue) && delivery != nil
    }

    var canDeferToClient: Bool {
        delivery != nil && (requestingAgent == .codex || !canApprove)
    }

    var operationText: String {
        guard let input = toolInput, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return description }
        if requestingAgent == .codex, tool != "Bash", tool != "apply_patch" { return input }
        if let bytes = input.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
           let command = object["command"] as? String, !command.isEmpty { return command }
        return input
    }
}

struct PendingQuestion {
    let id = UUID()
    let state = InteractionRequestState()
    let requestingAgent: AgentType
    let text: String
    let options: [String]
    let respond: @Sendable (String) -> Void
    /// Closes the socket fd without sending a response (used when this question is
    /// superseded by a newer event or filtered as a stub).
    let cancel: (@Sendable () -> Void)?
    var delivery: InteractionDelivery? = nil
    var nativeRequestId: String? = nil
    var allowsCustomAnswer = false
    var allowsMultipleAnswers = false
    var respondMultiple: (@Sendable ([String]) -> Void)? = nil

    func acceptsAnswer(_ answer: String) -> Bool {
        options.contains(answer) || (allowsCustomAnswer
            && !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && answer.utf8.count <= 8192 && !answer.utf8.contains(0))
    }

    func acceptsAnswers(_ answers: [String]) -> Bool {
        allowsMultipleAnswers && !answers.isEmpty && answers.count <= 128
            && Set(answers).count == answers.count && answers.allSatisfy(acceptsAnswer)
            && answers.reduce(0, { $0 + $1.utf8.count }) <= 8192
            && answers.filter { !options.contains($0) }.count <= 1
    }

    var selectedAnswerValues: [String] {
        var values = options.filter { state.selectedAnswers.contains($0) }
        if allowsCustomAnswer && !state.draftAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            values.append(state.draftAnswer)
        }
        return values
    }
}

struct PendingPlanReview {
    let id = UUID()
    let state = InteractionRequestState()
    let requestingAgent: AgentType
    let markdown: String
    let respond: @Sendable (Bool, String?) -> Void
    var delivery: InteractionDelivery? = nil
    var cancel: (@Sendable () -> Void)? = nil
}
