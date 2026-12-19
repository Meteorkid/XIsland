import Foundation
import ScreenCaptureKit

/// Window enumeration via ScreenCaptureKit.
///
/// `SCShareableContent` is the only supported way to get capturable windows
/// with titles on modern macOS; without the Screen Recording grant it
/// returns an error or windows with empty titles, which callers surface as
/// a permission problem rather than "no windows".
enum WindowCatalog {
    enum CatalogError: Error, CustomStringConvertible {
        case permissionDenied
        case underlying(String)

        var description: String {
            switch self {
            case .permissionDenied:
                return "Screen Recording permission not granted on the Mac"
            case .underlying(let message):
                return message
            }
        }
    }

    /// All on-screen, non-desktop windows, largest first (the window a user
    /// most likely wants to watch tends to be big; the PWA re-sorts anyway).
    static func listWindows() async throws -> [WindowInfo] {
        let content = try await shareableContent()
        return content.windows
            .filter { $0.isOnScreen && $0.frame.width >= 80 && $0.frame.height >= 60 }
            .map(info(from:))
            .sorted { $0.width * $0.height > $1.width * $1.height }
    }

    static func window(withID id: UInt32) async throws -> SCWindow? {
        let content = try await shareableContent()
        return content.windows.first { $0.windowID == id }
    }

    static func info(from window: SCWindow) -> WindowInfo {
        WindowInfo(
            id: window.windowID,
            title: window.title ?? "",
            appName: window.owningApplication?.applicationName ?? "",
            bundleID: window.owningApplication?.bundleIdentifier,
            pid: window.owningApplication?.processID ?? 0,
            x: window.frame.origin.x,
            y: window.frame.origin.y,
            width: window.frame.width,
            height: window.frame.height,
            isOnScreen: window.isOnScreen
        )
    }

    private static func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: true
            )
        } catch {
            if !Permissions.status().screenRecording {
                throw CatalogError.permissionDenied
            }
            throw CatalogError.underlying(String(describing: error))
        }
    }
}
