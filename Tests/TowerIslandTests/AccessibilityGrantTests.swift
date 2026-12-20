import AppKit
import XCTest
@testable import XIsland

final class AccessibilityGrantTests: XCTestCase {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "dev.xisland.tests.permission.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    func testPreviousBuildAndLegacyFlagDoNotTriggerAWarning() throws {
        try withDefaults { defaults in
            defaults.set("old-build", forKey: "lastAccessibilityResetToken")
            defaults.set(true, forKey: "accessibilityNeedsReauth")
            XCTAssertEqual(AccessibilityGrant.read(defaults: defaults) { false }, .notGranted)
            XCTAssertEqual(AccessibilityGrant.read(defaults: defaults) { true }, .granted)
            defaults.set("different-version-and-mtime", forKey: "lastAccessibilityResetToken")
            XCTAssertEqual(AccessibilityGrant.read(defaults: defaults) { true }, .granted)
        }
    }

    func testOnlyObservedLossNeedsReauthorizationAndRecoveryIsImmediate() throws {
        try withDefaults { defaults in
            var checks = 0
            for (value, expected): (Bool, AccessibilityGrant) in [
                (false, .notGranted), (true, .granted), (false, .lost),
                (false, .lost), (true, .granted), (true, .granted)
            ] {
                let state = AccessibilityGrant.read(defaults: defaults) {
                    checks += 1
                    return value
                }
                XCTAssertEqual(state, expected)
            }
            XCTAssertEqual(checks, 6)
        }
    }

    func testUnusableConversationTitleDoesNotAskForAccessibility() {
        guard case .notFound = AXConversationFocus.focus(title: "", in: .current) else {
            return XCTFail("没有可定位的会话时不应提示授权")
        }
    }

    func testWarpFocusDenialIsSeparateFromAppleEventDenial() {
        let pane = WarpPaneMatch(paneId: 1, tabId: 1, windowDbId: 1, cwd: "/tmp",
                                 tabIndexInWindow: 0, tabCountInWindow: 2, isActiveTab: false,
                                 isPaneActive: false, isPaneFocused: false)
        let executor = TerminalSessionNavigator.Executor(
            appleScript: { _ in .failed(-1743) }, command: { _ in .failed },
            resolveWarp: { _ in pane }, focusWarp: { _ in .accessibilityDenied })
        XCTAssertEqual(TerminalSessionNavigator.navigate(.warp(cwd: "/tmp"), executor: executor),
                       .accessibilityDenied)
    }
}
