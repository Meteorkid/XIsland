import DIShared
import Foundation

/// OpenCode 插件和 Cursor stop 共用一次性连接。写完 socket 之后仍需核对各自的原生回执。
@MainActor
final class QuickReplyRelay {
    private struct Offer {
        let target: QuickReplyTarget
        weak var session: AgentSession?
        let channel: SocketResponseChannel
        let expiry: Task<Void, Never>
    }
    private struct Pending {
        let target: QuickReplyTarget
        let cursorPrompt: String?
        var writing = false
        var written = false
        var observed: QuickReplyResult?
        let finish: (QuickReplyResult) -> Void
    }
    private var offers: [Offer] = []
    private var pending: [UUID: Pending] = [:]
    private let wait: Duration

    init(wait: Duration = .seconds(12)) { self.wait = wait }

    func install(_ target: QuickReplyTarget, for session: AgentSession, channel: SocketResponseChannel) {
        let id = session.id
        let seconds = target.expiresAt?.timeIntervalSinceNow ?? 260
        guard seconds > 0, let nonce = target.requestID, pending[nonce] == nil,
              !offers.contains(where: { $0.target.requestID == nonce }) else { channel.cancel(); return }
        revoke(id)
        if offers.count >= 4, let oldest = offers.first { revoke(oldest.target.sessionID) }
        let expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.offers.contains(where: { $0.target == target }) else { return }
            self.revoke(id)
        }
        offers.append(Offer(target: target, session: session, channel: channel, expiry: expiry))
        session.quickReplyTarget = target
    }

    func revoke(_ id: String) {
        guard let index = offers.firstIndex(where: { $0.target.sessionID == id }) else { return }
        let offer = offers.remove(at: index)
        offer.expiry.cancel()
        offer.channel.cancel()
        if offer.session?.quickReplyTarget == offer.target { offer.session?.quickReplyTarget = nil }
    }

    func revokeCursorOffers() {
        for offer in offers where offer.target.agent == .cursor { revoke(offer.target.sessionID) }
    }

    func reset() {
        for id in offers.map(\.target.sessionID) { revoke(id) }
        for id in Array(pending.keys) { finish(id, .uncertain) }
    }

    func send(_ text: String, to target: QuickReplyTarget,
              stillCurrent: @escaping @MainActor () -> Bool = { true }) async -> QuickReplyResult {
        guard DIQuickReply.validText(text), let nonce = target.requestID,
              let index = offers.firstIndex(where: { $0.target == target }),
              pending[nonce] == nil,
              !pending.values.contains(where: { $0.target.sessionID == target.sessionID }) else { return .unavailable }
        let offer = offers.remove(at: index)
        offer.expiry.cancel()
        var message = DIMessage(type: .statusUpdate, sessionId: target.sessionID)
        message.quickReply = DIQuickReply(.submit, nativeID: target.nativeID, requestID: nonce, text: text)
        return await withCheckedContinuation { continuation in
            let timeout = Task { [weak self, wait] in
                do { try await Task.sleep(for: wait) } catch { return }
                self?.finish(nonce, .uncertain)
            }
            pending[nonce] = Pending(target: target, cursorPrompt: target.agent == .cursor ? text : nil) { result in
                timeout.cancel()
                continuation.resume(returning: result)
            }
            Task { [message] in
                guard pending[nonce] != nil, stillCurrent(),
                      target.agent != .cursor || TaskAttentionSettings.cursorReplyEnabled() else {
                    offer.channel.cancel()
                    finish(nonce, .changed)
                    return
                }
                pending[nonce]?.writing = true
                guard await offer.channel.send(message) else { finish(nonce, .unavailable); return }
                pending[nonce]?.written = true
                if let observed = pending[nonce]?.observed { finish(nonce, observed) }
            }
        }
    }

    /// 回执只来自已核对身份的桥接进程。同一聊天下一轮若不是所发内容，不能再拿更晚的提示补认。
    func observeCursorPrompt(_ message: DIMessage) {
        guard message.agentType == "cursor", message.nativeEvent == "beforeSubmitPrompt",
              message.type == .sessionStart, message.nativeMessageReplay != true, message.nativeAgentId == nil,
              let (nonce, delivery) = pending.first(where: {
                  $0.value.target.agent == .cursor && $0.value.target.sessionID == message.sessionId
              }), delivery.writing, delivery.observed == nil, let expected = delivery.cursorPrompt else { return }
        let generation = message.nativeTurnId.flatMap(UUID.init(uuidString:))
        let matches = message.workingDir == delivery.target.directory
            && generation != nil && generation != delivery.target.turnID.flatMap(UUID.init(uuidString:))
            && message.prompt?.utf8.elementsEqual(expected.utf8) == true
        let result: QuickReplyResult = matches ? .accepted : .uncertain
        if delivery.written { finish(nonce, result) }
        else { pending[nonce]?.observed = result }
    }

    func receive(_ message: DIMessage) {
        guard message.agentType == "opencode", let reply = message.quickReply, let nonce = reply.requestID,
              let target = pending[nonce]?.target, target.agent == .openCode, target.sessionID == message.sessionId,
              target.nativeID == reply.nativeID, target.directory == message.workingDir else { return }
        switch reply.kind {
        case .accepted: finish(nonce, .accepted)
        case .declined: finish(nonce, .unavailable)
        case .uncertain: finish(nonce, .uncertain)
        default: break
        }
    }

    private func finish(_ nonce: UUID, _ result: QuickReplyResult) {
        pending.removeValue(forKey: nonce)?.finish(result)
    }
}
