import ApplicationServices
import Foundation

/// 仅记录曾经核实的授权，当前是否可用始终由系统返回值决定。
enum AccessibilityGrant: Equatable {
    case notGranted, granted, lost

    private static let observedKey = "hasObservedAccessibilityGrant"

    static func read(
        defaults: UserDefaults = AppPreferences.defaults,
        trusted: () -> Bool = AXIsProcessTrusted
    ) -> Self {
        let wasGranted = defaults.bool(forKey: observedKey)
        guard trusted() else { return wasGranted ? .lost : .notGranted }
        if !wasGranted { defaults.set(true, forKey: observedKey) }
        return .granted
    }
}
