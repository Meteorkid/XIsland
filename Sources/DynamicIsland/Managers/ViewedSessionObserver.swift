import AppKit

/// 用户在客户端里直接查看会话后，把「完成待查看」标记清掉。
///
/// 只认当前应用最前面的普通窗口。标题不明或对应多个会话时保留未读标记。
@MainActor
final class ViewedSessionObserver {
    static let shared = ViewedSessionObserver()
    private var token: NSObjectProtocol?

    func start(manager: SessionManager) {
        guard token == nil else { return }
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak manager] note in
            MainActor.assumeIsolated {
                guard let manager,
                      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let bundleID = app.bundleIdentifier,
                      let agent = AgentType.allCases.first(where: { $0.bundleIds.contains(bundleID) }) else { return }
                Self.reviewOnActivation(of: agent, manager: manager) {
                    Self.frontWindowTitle(of: app.processIdentifier)
                }
            }
        }
    }

    static func reviewOnActivation(of agent: AgentType, manager: SessionManager, windowTitle: () -> String?) {
        guard manager.sessions.contains(where: { $0.agentType == agent && $0.completionNeedsReview && $0.hasPromptTitle }),
              let window = windowTitle(), !window.isEmpty else { return }
        var match: AgentSession?
        for session in manager.sessions where session.agentType == agent && session.hasPromptTitle {
            // 目录名和软件名经常出现在该项目所有窗口中，不能用来确认具体任务。
            let title = session.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard title.count >= 4, window.localizedCaseInsensitiveContains(title),
                  ![agent.displayName, agent.shortName, session.workspaceName].contains(where: {
                      $0.localizedCaseInsensitiveCompare(title) == .orderedSame
                  }) else { continue }
            guard match == nil else { return }
            match = session
        }
        if let match, match.completionNeedsReview { manager.markCompletionReviewed(sessionID: match.id) }
    }

    /// 最前面的窗口可能没有可读标题，不能继续向后找另一个窗口代替它。
    private static func frontWindowTitle(of pid: pid_t) -> String? {
        let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]]
        return windows?.first {
            $0[kCGWindowOwnerPID as String] as? Int32 == pid && $0[kCGWindowLayer as String] as? Int == 0
        }?[kCGWindowName as String] as? String
    }
}
