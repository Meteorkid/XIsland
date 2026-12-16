import DIShared
import Foundation

/// 仅保留当前 OpenCode 插件交给我们的单次连接。写完 socket 不等于客户端收到了消息。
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
        let finish: (QuickReplyResult) -> Void
    }
    private var offers: [Offer] = []
    private var pending: [UUID: Pending] = [:]
    private let wait: Duration

    init(wait: Duration = .seconds(12)) { self.wait = wait }

    func install(_ target: QuickReplyTarget, for session: AgentSession, channel: SocketResponseChannel) {
        let id = session.id
        guard let nonce = target.requestID, pending[nonce] == nil,
              !offers.contains(where: { $0.target.requestID == nonce }) else { channel.cancel(); return }
        revoke(id)
        if offers.count >= 4, let oldest = offers.first { revoke(oldest.target.sessionID) }
        let expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(260)) } catch { return }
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

    func reset() {
        for id in offers.map(\.target.sessionID) { revoke(id) }
        for id in Array(pending.keys) { finish(id, .uncertain) }
    }

    func send(_ text: String, to target: QuickReplyTarget,
              stillCurrent: @escaping @MainActor () -> Bool = { true }) async -> QuickReplyResult {
        guard DIQuickReply.validText(text), let nonce = target.requestID,
              let index = offers.firstIndex(where: { $0.target == target }),
              pending[nonce] == nil else { return .unavailable }
        let offer = offers.remove(at: index)
        offer.expiry.cancel()
        var message = DIMessage(type: .statusUpdate, sessionId: target.sessionID)
        message.quickReply = DIQuickReply(.submit, nativeID: target.nativeID, requestID: nonce, text: text)
        return await withCheckedContinuation { continuation in
            let timeout = Task { [weak self, wait] in
                do { try await Task.sleep(for: wait) } catch { return }
                self?.finish(nonce, .uncertain)
            }
            pending[nonce] = Pending(target: target) { result in
                timeout.cancel()
                continuation.resume(returning: result)
            }
            Task { [message] in
                guard pending[nonce] != nil, stillCurrent() else {
                    offer.channel.cancel()
                    finish(nonce, .changed)
                    return
                }
                if !(await offer.channel.send(message)) { finish(nonce, .unavailable) }
            }
        }
    }

    func receive(_ message: DIMessage) {
        guard message.agentType == "opencode", let reply = message.quickReply, let nonce = reply.requestID,
              let target = pending[nonce]?.target, target.sessionID == message.sessionId,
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
