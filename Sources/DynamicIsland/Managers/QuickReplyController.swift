import AppKit
import DIShared
import Observation

/// 一个在线回合对应一个不可复用的投递目标。工作目录、品牌、原生 ID 必须同时匹配。
struct QuickReplyTarget: Equatable, Sendable {
    let generation = UUID()
    let identity: UUID
    let agent: AgentType
    let nativeID: String
    let directory: String
    let turnID: String?
    let requestID: UUID?
    let expiresAt: Date?
    let projectFolder: String?
    var sessionID: String { DIQuickReply.sessionID(agent: agent.rawValue, nativeID: nativeID) }

    init?(_ message: DIMessage, session: AgentSession) {
        let agent = session.agentType
        guard let route = message.quickReply, route.text == nil,
              message.agentType == agent.rawValue, !session.isSubagent, !session.hasPendingInteraction,
              session.sourceInstanceId == nil, message.nativeMessageReplay != true, message.nativeAgentId == nil,
              message.sessionId == session.id, message.sessionId == DIQuickReply.sessionID(agent: agent.rawValue, nativeID: route.nativeID),
              let path = message.workingDir, path.hasPrefix("/"), path != "/", !path.utf8.contains(0),
              path == session.workingDirectory, ClientHookScope.accepts(message, agent: agent.rawValue)
        else { return nil }
        var expiry: Date?
        switch agent {
        case .codex, .claudeCode:
            guard route.kind == .resumable, route.requestID == nil, UUID(uuidString: route.nativeID) != nil,
                  agent != .codex || !(message.nativeTurnId ?? "").isEmpty,
                  (message.type == .statusUpdate && message.nativeEvent == "Stop"
                    && message.observedState == "completionUnconfirmed")
                    || (message.type == .sessionEnd && message.observedState == "completed") else { return nil }
        case .workBuddy:
            guard route.kind == .resumable, route.requestID == nil, UUID(uuidString: route.nativeID) != nil,
                  message.nativeEvent == "workbuddy_5_7_6:FinalStop", message.type == .sessionEnd,
                  message.observedState == "completed", message.nativeTurnId?.isEmpty == false,
                  let folder = route.projectFolder, DIQuickReply.validProjectFolder(folder) else { return nil }
        case .cursor:
            guard route.kind == .offer, route.requestID != nil, route.projectFolder == nil,
                  message.type == .statusUpdate, message.nativeEvent == "stop", message.observedState == "idle",
                  session.status == .idle, UUID(uuidString: route.nativeID) != nil,
                  let turn = message.nativeTurnId, UUID(uuidString: turn) != nil else { return nil }
            // 保存队列积压时不能延长宿主的等待时间。
            let now = Date()
            let deadline = min(message.timestamp, now).addingTimeInterval(Double(DIQuickReply.cursorOfferSeconds))
            guard deadline > now else { return nil }
            expiry = deadline
        case .openCode:
            guard route.kind == .offer, route.requestID != nil, session.status == .idle,
                  DIQuickReply.validOpenCodeID(route.nativeID) else { return nil }
        default: return nil
        }
        self.agent = agent
        identity = session.replyIdentity
        nativeID = route.nativeID
        directory = path
        turnID = message.nativeTurnId
        requestID = route.requestID
        expiresAt = expiry
        projectFolder = route.projectFolder
    }

    func matches(_ session: AgentSession) -> Bool {
        session.replyIdentity == identity && agent == session.agentType && session.id == sessionID
            && session.quickReplyTarget == self && directory == session.workingDirectory
            && session.canComposeReply && !session.hasRunningSubagents
            && (expiresAt.map { $0.timeIntervalSinceNow > 0 } ?? true)
    }
}

extension AgentSession {
    var canComposeReply: Bool {
        !isSubagent && !hasPendingInteraction && [.completed, .idle, .completionUnconfirmed].contains(status)
    }
}

enum QuickReplyResult: Equatable, Sendable {
    case accepted, unavailable, changed, uncertain
}

enum QuickReplyAction: Equatable {
    case send, copyAndOpen, copy
}

/// 能力矩阵中的上限。实际操作还需检查当前回合和客户端通道。
extension AgentType {
    var quickReplyCapability: QuickReplyAction {
        switch self {
        case .codex, .claudeCode, .openCode, .workBuddy, .cursor: .send
        default: .copy
        }
    }
}

/// 每个会话一份内存草稿。切换、收起和异步回执都不会把草稿挪到当前前台会话。
@MainActor @Observable
final class QuickReplyController {
    typealias Sender = @MainActor (QuickReplyTarget, String, @escaping @MainActor () -> Bool) async -> QuickReplyResult
    let relay = QuickReplyRelay()
    @ObservationIgnored private lazy var cli = QuickReplyCLI()
    private var drafts: [UUID: String] = [:]
    private var uncertain: Set<UUID> = []
    private(set) var selected: AgentSession?
    private(set) var target: QuickReplyTarget?
    private(set) var pinned = false
    private(set) var sending: UUID?
    private(set) var feedback: QuickReplyResult?
    private(set) var focusRequest: UUID?
    private(set) var presentation = UUID()
    private(set) var fallback: QuickReplyAction = .copy
    private(set) var directAvailable = false
    private var origin: AgentType?

    var needsReview: Bool { selected.map { uncertain.contains($0.replyIdentity) } ?? false }
    var protectsPanel: Bool { selected != nil && (pinned || sending != nil || !draft.isEmpty) }
    var draft: String {
        get { selected.flatMap { drafts[$0.replyIdentity] } ?? "" }
        set {
            guard let session = selected, sending == nil else { return }
            pinned = true
            feedback = nil
            drafts[session.replyIdentity] = newValue.isEmpty ? nil : newValue
        }
    }

    func present(_ session: AgentSession, automatic: Bool = false) {
        guard session.canComposeReply, sending == nil, !automatic || !protectsPanel else { return }
        if selected !== session { releaseCursorOffer() }
        selected = session
        origin = session.agentType
        presentation = UUID()
        target = session.quickReplyTarget
        directAvailable = target.map { $0.requestID != nil || cli.executable(for: $0.agent) != nil } ?? false
        fallback = .copy
        if session.agentType.quickReplyCapability != .copy,
           case .conversation = TerminalJumpManager.plan(for: TerminalJumpManager.snapshot(session)) {
            fallback = .copyAndOpen
        }
        feedback = nil
        pinned = !automatic
        focusRequest = automatic ? nil : UUID()
    }

    func pin() { pinned = true }
    func focus() { pinned = true; focusRequest = UUID() }

    private func releaseCursorOffer() {
        if sending == nil, let target, target.agent == .cursor, selected?.quickReplyTarget == target {
            relay.revoke(target.sessionID)
        }
    }

    func dismiss() {
        releaseCursorOffer()
        presentation = UUID()
        selected = nil
        origin = nil
        target = nil
        pinned = false
        focusRequest = nil
        feedback = nil
    }

    func forget(_ session: AgentSession) {
        relay.revoke(session.id)
        drafts.removeValue(forKey: session.replyIdentity)
        uncertain.remove(session.replyIdentity)
        if selected === session { dismiss() }
    }

    func reset() {
        dismiss()
        relay.reset()
        drafts.removeAll()
        uncertain.removeAll()
    }

    func action(in manager: SessionManager) -> QuickReplyAction {
        guard let session = selected, origin == session.agentType, manager.isReplySessionCurrent(session) else { return .copy }
        if directAvailable, let target, target.matches(session),
           target.agent != .cursor || TaskAttentionSettings.cursorReplyEnabled() { return .send }
        return fallback
    }

    func acknowledgeUncertainDelivery() {
        if let session = selected { uncertain.remove(session.replyIdentity) }
        feedback = nil
    }

    /// 返回 true 时仅允许关闭仍属于这次提交的编辑器。复制或跳转从不算发送回执。
    func submit(in manager: SessionManager, using injected: Sender? = nil) async -> Bool {
        guard let session = selected, sending == nil, !needsReview, DIQuickReply.validText(draft),
              let target, target.matches(session), manager.isReplySessionCurrent(session),
              injected != nil || action(in: manager) == .send else { return false }
        guard manager.canDispatchReply(to: session) else { feedback = .changed; return false }
        let token = presentation
        let text = draft
        sending = session.replyIdentity
        defer { sending = nil }
        let current: @MainActor () -> Bool = { [weak self, weak manager, weak session] in
            guard let self, let session, let manager else { return false }
            return self.presentation == token && self.selected === session
                && target.matches(session) && manager.canDispatchReply(to: session)
        }
        let result: QuickReplyResult
        if let injected {
            result = await injected(target, text, current)
        } else if target.requestID != nil {
            result = await relay.send(text, to: target, stillCurrent: current)
        } else {
            result = await cli.send(text, to: target, stillCurrent: current) { [weak manager] success in
                manager?.quickReplyFinished(target, success: success)
            }
        }
        if result == .accepted {
            if drafts[session.replyIdentity] == text { drafts[session.replyIdentity] = nil }
            manager.quickReplyAccepted(target)
            guard presentation == token, selected === session else { return false }
            dismiss()
            return !manager.hasInteraction
        }
        if result == .uncertain { uncertain.insert(session.replyIdentity) }
        if target.requestID != nil, session.quickReplyTarget == target { session.quickReplyTarget = nil }
        guard presentation == token, selected === session else { return false }
        if result == .changed || result == .unavailable { directAvailable = false }
        feedback = result
        return false
    }
}
