import AppKit
import Foundation
import Observation
import SwiftUI

/// 跳转结果返回前保持面板和未查看标记，旧请求不能确认新一轮结果。
@Observable @MainActor
final class SessionJumpState {
    typealias Performer = (AgentSession, @escaping (SessionJumpResult) -> Void) -> Void
    private(set) var isRunning = false
    private(set) var errorMessage: String?
    /// 等待客户端打开会话时的提示。
    private(set) var noticeMessage: String?
    private var generation = 0

    func request(_ session: AgentSession, manager: SessionManager,
                 perform: Performer = TerminalJumpManager.jump,
                 onAccepted: @escaping () -> Void = {}) {
        guard let target = Self.targetSession(session, lookup: manager.sessionForNavigation) else {
            errorMessage = SessionJumpResult.missingIdentity.message
            return
        }
        // 允许重复点击：上一次跳转尚未回调时直接作废，而不是把这次点击吞掉。
        if isRunning {
            isRunning = false
            generation += 1
        }
        isRunning = true
        errorMessage = nil
        noticeMessage = L10n.jumpInProgress
        generation += 1
        let requestGeneration = generation
        let completedAt = session.completedAt
        // LaunchServices 偶发不回调：2.5 秒后复位，避免后续点击被永久忽略。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.generation == requestGeneration, self.isRunning else { return }
            self.isRunning = false
            self.noticeMessage = nil
        }
        perform(target) { [weak self, weak session, weak manager] result in
            guard let self, self.isRunning, self.generation == requestGeneration else { return }
            self.isRunning = false
            self.noticeMessage = nil
            guard result.accepted else {
                self.errorMessage = result.message
                return
            }
            if let session, let manager, manager.sessionForNavigation(session.id) === session,
               session.completedAt == completedAt {
                manager.markCompletionReviewed(sessionID: session.id)
            }
            onAccepted()
        }
    }

    func cancel() { generation += 1; isRunning = false }

    static func targetSession(_ session: AgentSession,
                              lookup: (String) -> AgentSession?) -> AgentSession? {
        var target = session
        var visited = Set<String>()
        while let parentID = target.parentSessionId {
            guard visited.insert(target.id).inserted, visited.count <= 32,
                  parentID != target.id, let parent = lookup(parentID) else { return nil }
            target = parent
        }
        return target
    }
}

struct SessionJumpFeedback: ViewModifier {
    let state: SessionJumpState

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content
            if let message = state.errorMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("island.session-jump-error")
            }
            if let message = state.noticeMessage {
                Label(message, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.cyan)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("island.session-continue-notice")
            }
        }
        .onDisappear { state.cancel() }
    }
}
