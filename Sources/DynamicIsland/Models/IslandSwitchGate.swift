import Foundation

/// 切换完成后，在对端退出时兜底恢复来源岛。
enum IslandSwitchGate {
    /// 让位后是否需要兜底恢复：仍隐藏、且没有任何对端在运行。
    static func shouldRestoreAfterHandoff(isHiddenByIslandSwitch: Bool,
                                          isVisible: Bool,
                                          isAnyPeerRunning: Bool) -> Bool {
        isHiddenByIslandSwitch && !isVisible && !isAnyPeerRunning
    }
}
