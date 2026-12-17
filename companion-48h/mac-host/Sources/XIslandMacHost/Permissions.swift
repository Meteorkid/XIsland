import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// TCC permission checks + guidance.
///
/// Two grants gate this host:
///  - Screen Recording: required by ScreenCaptureKit to enumerate/capture
///    other apps' windows (without it, titles come back empty / capture fails).
///  - Accessibility: required to post synthetic Cmd+V / key events for text
///    injection into other apps.
///
/// TCC attributes the grant to the *responsible process*: when run via
/// `swift run` from Terminal, Terminal (or the IDE) is what appears in
/// System Settings. Packaged as a signed .app, the app itself appears.
/// See README "Permissions" — this distinction is the #1 setup confusion.
enum Permissions {
    static func status() -> PermissionStatus {
        PermissionStatus(
            screenRecording: CGPreflightScreenCaptureAccess(),
            accessibility: AXIsProcessTrusted()
        )
    }

    /// Triggers the system prompt the first time; afterwards it is a no-op
    /// that returns the current grant. The user must still flip the switch
    /// in System Settings and (for Screen Recording) relaunch the process.
    @discardableResult
    static func requestScreenRecording() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        return CGRequestScreenCaptureAccess()
    }

    @discardableResult
    static func requestAccessibility(prompt: Bool = true) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    enum SettingsPane {
        case screenRecording
        case accessibility

        var url: URL? {
            let base = "x-apple.systempreferences:com.apple.preference.security"
            switch self {
            case .screenRecording: return URL(string: base + "?Privacy_ScreenCapture")
            case .accessibility: return URL(string: base + "?Privacy_Accessibility")
            }
        }
    }

    static func openSettings(_ pane: SettingsPane) {
        guard let url = pane.url else { return }
        NSWorkspace.shared.open(url)
    }

    /// Human-readable startup guidance; also surfaced via GET /health so the
    /// PWA can show "grant Screen Recording on the Mac" instead of a spinner.
    static func guidanceLines(_ status: PermissionStatus) -> [String] {
        var lines: [String] = []
        if status.screenRecording {
            lines.append("  [ok] Screen Recording granted")
        } else {
            lines.append("  [missing] Screen Recording — System Settings > Privacy & Security > Screen Recording")
            lines.append("            Enable it for the app that launched this host (Terminal / IDE / XIslandMacHost.app), then relaunch.")
        }
        if status.accessibility {
            lines.append("  [ok] Accessibility granted (text injection available)")
        } else {
            lines.append("  [missing] Accessibility — System Settings > Privacy & Security > Accessibility")
            lines.append("            Needed only for injectText; capture/streaming works without it.")
        }
        return lines
    }
}
