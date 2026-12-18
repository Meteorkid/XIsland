import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Text injection into the frontmost Mac app.
///
/// Two modes:
///  - paste (default): stash the current pasteboard string, put the text on
///    the pasteboard, synthesize Cmd+V, restore the old string. Fast and
///    handles CJK/emoji/IME composition correctly — typing synthetic keys
///    through an input method is unreliable.
///  - type: synthesize Unicode key events directly. Use when the target app
///    blocks paste; slower and some apps drop fast synthetic input.
///
/// Both need the Accessibility grant; without it CGEvent posts are silently
/// ignored by the system, so we check first and fail loudly instead.
enum TextInjector {
    enum Mode: String {
        case paste
        case type
    }

    enum InjectError: Error, CustomStringConvertible {
        case accessibilityDenied
        case emptyText
        case textTooLong
        case eventCreationFailed
        case imageUnreadable

        var description: String {
            switch self {
            case .accessibilityDenied:
                return "Accessibility permission not granted on the Mac (needed for text injection)"
            case .emptyText:
                return "text is empty"
            case .textTooLong:
                return "text exceeds the injection length limit"
            case .eventCreationFailed:
                return "failed to create synthetic key event"
            case .imageUnreadable:
                return "attachment image could not be decoded on the Mac"
            }
        }
    }

    /// Shared with InputInjector (key/pointer) so every synthetic
    /// input event serializes on one queue in arrival order.
    static let queue = DispatchQueue(label: "xisland.machost.inject", qos: .userInitiated)
    /// Incremented per paste (only touched on `queue`) so a delayed
    /// pasteboard restore never clobbers a newer injection.
    private static var pasteGeneration = 0
    private static let keyV: CGKeyCode = 9      // kVK_ANSI_V
    private static let keyReturn: CGKeyCode = 36 // kVK_Return

    /// Runs on a serial queue; completion is called on that queue.
    static func inject(
        text: String,
        mode: Mode,
        submit: Bool,
        activatePID: Int32?,
        completion: @escaping (Result<Void, InjectError>) -> Void
    ) {
        queue.async {
            do {
                try injectSynchronously(text: text, mode: mode, submit: submit, activatePID: activatePID)
                completion(.success(()))
            } catch let error as InjectError {
                completion(.failure(error))
            } catch {
                completion(.failure(.eventCreationFailed))
            }
        }
    }

    /// PWA composer caps at 2000 chars; 8000 leaves headroom while keeping
    /// a hostile/buggy client from pasting megabytes into the front app.
    static let maxTextLength = 8_000

    static func injectSynchronously(text: String, mode: Mode, submit: Bool, activatePID: Int32?) throws {
        guard !text.isEmpty else { throw InjectError.emptyText }
        guard text.count <= maxTextLength else { throw InjectError.textTooLong }
        guard AXIsProcessTrusted() else { throw InjectError.accessibilityDenied }

        if let pid = activatePID, pid > 0,
           let app = NSRunningApplication(processIdentifier: pid), !app.isActive {
            app.activate()
            Thread.sleep(forTimeInterval: 0.25) // let focus settle before pasting
        }

        switch mode {
        case .paste:
            try paste(text)
        case .type:
            try type(text)
        }
        if submit {
            Thread.sleep(forTimeInterval: 0.05)
            try pressKey(keyReturn, flags: [])
        }
    }

    /// Paste an image file into the frontmost app (protocol v2.2
    /// screenshot attachment, delivery=paste). Same pasteboard
    /// stash/restore discipline as text paste; only the previous
    /// plain-string flavor is preserved (documented limit).
    static func injectImage(
        url: URL,
        submit: Bool,
        activatePID: Int32?,
        completion: @escaping (Result<Void, InjectError>) -> Void
    ) {
        queue.async {
            do {
                guard AXIsProcessTrusted() else {
                    throw InjectError.accessibilityDenied
                }
                guard let image = NSImage(contentsOf: url) else {
                    throw InjectError.imageUnreadable
                }
                if let pid = activatePID, pid > 0,
                   let app = NSRunningApplication(processIdentifier: pid),
                   !app.isActive {
                    app.activate()
                    Thread.sleep(forTimeInterval: 0.25)
                }
                let pasteboard = NSPasteboard.general
                let previous = pasteboard.string(forType: .string)
                pasteboard.clearContents()
                guard pasteboard.writeObjects([image]) else {
                    throw InjectError.imageUnreadable
                }
                Thread.sleep(forTimeInterval: 0.03)
                try pressKey(keyV, flags: .maskCommand)
                pasteGeneration += 1
                let generation = pasteGeneration
                queue.asyncAfter(deadline: .now() + 0.4) {
                    guard generation == pasteGeneration else { return }
                    pasteboard.clearContents()
                    if let previous = previous {
                        pasteboard.setString(previous, forType: .string)
                    }
                }
                if submit {
                    Thread.sleep(forTimeInterval: 0.05)
                    try pressKey(keyReturn, flags: [])
                }
                completion(.success(()))
            } catch let error as InjectError {
                completion(.failure(error))
            } catch {
                completion(.failure(.eventCreationFailed))
            }
        }
    }

    // MARK: Modes

    private static func paste(_ text: String) throws {
        let pasteboard = NSPasteboard.general
        let previous = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        Thread.sleep(forTimeInterval: 0.03)
        try pressKey(keyV, flags: .maskCommand)
        // Restore after the target app has read the pasteboard. Only the
        // plain-string flavor is preserved; rich content is a known limit
        // (documented in README) rather than silently half-restored.
        pasteGeneration += 1
        let generation = pasteGeneration
        queue.asyncAfter(deadline: .now() + 0.4) {
            guard generation == pasteGeneration else { return }
            pasteboard.clearContents()
            if let previous = previous {
                pasteboard.setString(previous, forType: .string)
            }
        }
    }

    private static func type(_ text: String) throws {
        // Chunk by UTF-16 length without splitting surrogate pairs;
        // keyboardSetUnicodeString takes at most a short run per event.
        var chunk: [UniChar] = []
        func flush() throws {
            guard !chunk.isEmpty else { return }
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) else {
                throw InjectError.eventCreationFailed
            }
            event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            event.post(tap: .cghidEventTap)
            chunk = []
            Thread.sleep(forTimeInterval: 0.005)
        }
        for scalar in text.unicodeScalars {
            let units = Array(String(scalar).utf16)
            if chunk.count + units.count > 16 { try flush() }
            chunk.append(contentsOf: units)
        }
        try flush()
    }

    private static func pressKey(_ key: CGKeyCode, flags: CGEventFlags) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
            throw InjectError.eventCreationFailed
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.02)
        up.post(tap: .cghidEventTap)
    }
}
