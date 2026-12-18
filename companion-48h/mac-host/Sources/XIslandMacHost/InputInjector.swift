import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Key / pointer injection for the PWA virtual keyboard + touchpad
/// (control/injectKey, control/pointer; bridge-protocol-v2 §十一).
///
/// Wire shapes (exactly what the shipped PWA sends):
///   injectKey  payload {key: "escape"|"tab"|"backspace"|"return"|
///                       "left"|"up"|"down"|"right"|" "|<single char>,
///                       modifiers: ["command"|"option"|"control"|"shift"]}
///   pointer    payload {kind: "move"|"scroll", dx, dy}
///                      | {kind: "click", button: "left"|"right"}
///
/// Pointer deltas are relative (touchpad), so the host maps them onto
/// the captured window: the cursor is clamped inside that window's
/// frame and a click/scroll with the cursor outside the window first
/// warps to the window centre. A guest therefore cannot click into a
/// different app than the one it is watching. Keys go to the captured
/// window's app when a capture is running (activated first), else to
/// the frontmost app, mirroring injectText without a pid.
///
/// Everything decidable without a real desktop — key table, modifier
/// parsing, delta validation, window geometry, rate limiting — is a
/// pure function/struct below and unit-tested. Only `InputInjector`
/// touches CGEvent, on the same serial queue as TextInjector so text,
/// key and pointer events can never interleave out of order. Like text
/// injection this needs the Accessibility grant; without it CGEvent
/// posts are silently ignored by the system, so we check first and
/// fail loudly instead of pretending success.

// MARK: - Validation errors

enum InputValidationError: Error, Equatable, CustomStringConvertible {
    case missingKey
    case unknownKey(String)
    case unknownModifier(String)
    case tooManyModifiers
    case missingPointerKind
    case unknownPointerKind(String)
    case missingButton
    case unknownButton(String)
    case missingDelta
    case nonFiniteDelta
    case noCapture
    case accessibilityDenied
    case eventCreationFailed
    case rateLimited

    var description: String {
        switch self {
        case .missingKey:
            return "injectKey needs key"
        case .unknownKey(let key):
            return "injectKey: unsupported key \(Self.truncated(key))"
        case .unknownModifier(let modifier):
            return "injectKey: unsupported modifier \(Self.truncated(modifier))"
        case .tooManyModifiers:
            return "injectKey: too many modifiers"
        case .missingPointerKind:
            return "pointer needs kind (move|click|scroll)"
        case .unknownPointerKind(let kind):
            return "pointer: unsupported kind \(Self.truncated(kind))"
        case .missingButton:
            return "pointer click needs button (left|right)"
        case .unknownButton(let button):
            return "pointer: unsupported button \(Self.truncated(button))"
        case .missingDelta:
            return "pointer move/scroll needs dx and dy"
        case .nonFiniteDelta:
            return "pointer dx/dy must be finite numbers"
        case .noCapture:
            return "pointer needs a captured window first (startCapture)"
        case .accessibilityDenied:
            return "Accessibility permission not granted on the Mac "
                + "(needed for key/pointer injection)"
        case .eventCreationFailed:
            return "failed to create synthetic input event"
        case .rateLimited:
            return "input injection rate limit exceeded; slow down"
        }
    }

    /// Guest-controlled strings echoed in errors stay short.
    private static func truncated(_ value: String) -> String {
        value.count <= 32 ? value : String(value.prefix(32)) + "…"
    }
}

// MARK: - Keys

enum KeyModifier: String, CaseIterable, Equatable, Hashable {
    case command
    case option
    case control
    case shift

    var flag: CGEventFlags {
        switch self {
        case .command: return .maskCommand
        case .option: return .maskAlternate
        case .control: return .maskControl
        case .shift: return .maskShift
        }
    }

    static func parse(_ raw: String) -> KeyModifier? {
        switch raw.lowercased() {
        case "command", "cmd", "meta", "super": return .command
        case "option", "alt": return .option
        case "control", "ctrl": return .control
        case "shift": return .shift
        default: return nil
        }
    }
}

struct KeyStroke: Equatable {
    var keyCode: CGKeyCode
    var modifiers: Set<KeyModifier>

    var flags: CGEventFlags {
        modifiers.reduce(CGEventFlags()) { $0.union($1.flag) }
    }
}

enum KeyMap {
    /// Named keys (ANSI virtual key codes, kVK_*). Aliases cover the
    /// PWA spellings plus the obvious synonyms a future client might
    /// send. "delete" is the Mac delete key (backspace position);
    /// forward delete is spelled out.
    static let namedKeys: [String: CGKeyCode] = [
        "escape": 53, "esc": 53,
        "tab": 48,
        "backspace": 51, "delete": 51,
        "forwarddelete": 117, "forward-delete": 117,
        "return": 36, "enter": 36,
        "space": 49, "spacebar": 49, " ": 49,
        "left": 123, "arrowleft": 123,
        "right": 124, "arrowright": 124,
        "down": 125, "arrowdown": 125,
        "up": 126, "arrowup": 126,
        "home": 115, "end": 119,
        "pageup": 116, "page-up": 116,
        "pagedown": 121, "page-down": 121,
    ]

    /// Single characters by ANSI keyboard position (kVK_ANSI_*).
    /// Letters are case-insensitive and do NOT imply shift: "C" with
    /// command is Cmd+C, not Cmd+Shift+C — shortcut semantics, since
    /// text entry already has injectText. Shifted symbols (!, @, …)
    /// are rejected rather than guessed, because their position is
    /// layout-dependent; send the base key plus shift instead.
    static let characterKeys: [Character: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6,
        "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34,
        "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "9": 25, "7": 26, "8": 28, "0": 29,
        "=": 24, "-": 27, "]": 30, "[": 33, "'": 39, ";": 41,
        "\\": 42, ",": 43, "/": 44, ".": 47, "`": 50,
    ]

    static func resolve(key rawKey: String?,
                        modifiers rawModifiers: [String]?)
        -> Result<KeyStroke, InputValidationError> {
        guard let rawKey = rawKey, !rawKey.isEmpty else {
            return .failure(.missingKey)
        }
        let modifierNames = rawModifiers ?? []
        guard modifierNames.count <= 8 else {
            return .failure(.tooManyModifiers)
        }
        var modifiers: Set<KeyModifier> = []
        for name in modifierNames {
            guard let modifier = KeyModifier.parse(name) else {
                return .failure(.unknownModifier(name))
            }
            modifiers.insert(modifier)
        }
        // The space key arrives as a literal " " from the PWA; do not
        // trim it away. Other keys are matched case-insensitively.
        if let code = namedKeys[rawKey] ?? namedKeys[rawKey.lowercased()] {
            return .success(KeyStroke(keyCode: code, modifiers: modifiers))
        }
        let lowered = rawKey.lowercased()
        if lowered.count == 1, let character = lowered.first,
           let code = characterKeys[character] {
            return .success(KeyStroke(keyCode: code, modifiers: modifiers))
        }
        return .failure(.unknownKey(rawKey))
    }
}

// MARK: - Pointer actions

enum PointerButton: String, Equatable {
    case left
    case right
}

enum PointerAction: Equatable {
    case move(dx: Double, dy: Double)
    case click(button: PointerButton)
    case scroll(dx: Double, dy: Double)

    /// Per-event delta caps. The PWA sends 20 Hz touchpad deltas with
    /// an acceleration curve; anything beyond these caps in one event
    /// is a bug or abuse, so it is clamped, not honoured verbatim.
    static let maxMoveDelta = 2400.0
    static let maxScrollDelta = 1200.0

    var isClick: Bool {
        if case .click = self { return true }
        return false
    }

    static func resolve(kind rawKind: String?, button rawButton: String?,
                        dx: Double?, dy: Double?)
        -> Result<PointerAction, InputValidationError> {
        guard let rawKind = rawKind, !rawKind.isEmpty else {
            return .failure(.missingPointerKind)
        }
        switch rawKind.lowercased() {
        case "move", "scroll":
            guard let dx = dx, let dy = dy else {
                return .failure(.missingDelta)
            }
            guard dx.isFinite, dy.isFinite else {
                return .failure(.nonFiniteDelta)
            }
            let cap = rawKind.lowercased() == "move"
                ? maxMoveDelta : maxScrollDelta
            let clampedDx = min(cap, max(-cap, dx))
            let clampedDy = min(cap, max(-cap, dy))
            return .success(rawKind.lowercased() == "move"
                ? .move(dx: clampedDx, dy: clampedDy)
                : .scroll(dx: clampedDx, dy: clampedDy))
        case "click":
            guard let rawButton = rawButton, !rawButton.isEmpty else {
                return .failure(.missingButton)
            }
            guard let button = PointerButton(
                rawValue: rawButton.lowercased()) else {
                return .failure(.unknownButton(rawButton))
            }
            return .success(.click(button: button))
        default:
            return .failure(.unknownPointerKind(rawKind))
        }
    }
}

// MARK: - Pointer geometry (mapping onto the captured window)

enum PointerGeometry {
    /// Keep the cursor this many points inside the window frame so a
    /// clamped move/click cannot land on the resize edge or slip into
    /// the window behind.
    static let inset: CGFloat = 1

    static func isUsableFrame(_ frame: CGRect) -> Bool {
        frame.width > inset * 2 && frame.height > inset * 2
            && frame.origin.x.isFinite && frame.origin.y.isFinite
            && frame.width.isFinite && frame.height.isFinite
    }

    static func clamped(_ point: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(
            x: min(frame.maxX - inset, max(frame.minX + inset, point.x)),
            y: min(frame.maxY - inset, max(frame.minY + inset, point.y)))
    }

    static func contains(_ point: CGPoint, in frame: CGRect) -> Bool {
        point.x >= frame.minX && point.x <= frame.maxX
            && point.y >= frame.minY && point.y <= frame.maxY
    }

    static func center(of frame: CGRect) -> CGPoint {
        CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Where an action lands, in global display points (the same
    /// top-left-origin space SCWindow.frame and CGEvent share).
    /// - move: relative to the cursor when it is already inside the
    ///   captured window, else relative to the window centre (first
    ///   touchpad move after selecting a window starts mid-window,
    ///   matching the PWA pad cursor); result clamped inside.
    /// - click/scroll: at the cursor when inside, else the centre —
    ///   never at a clamped edge, where window controls live, and
    ///   never in whatever app the physical cursor happens to be over.
    static func target(current: CGPoint, action: PointerAction,
                       windowFrame: CGRect) -> CGPoint {
        let inside = contains(current, in: windowFrame)
        switch action {
        case .move(let dx, let dy):
            let base = inside ? current : center(of: windowFrame)
            return clamped(
                CGPoint(x: base.x + CGFloat(dx), y: base.y + CGFloat(dy)),
                in: windowFrame)
        case .click, .scroll:
            return inside ? clamped(current, in: windowFrame)
                : center(of: windowFrame)
        }
    }
}

// MARK: - Rate limiting

/// Token bucket with an injected monotonic clock (seconds), so the
/// limits are unit-testable without sleeping. HostCore owns one bucket
/// per input category; validation runs before the bucket so garbage
/// does not burn tokens, and error receipts are throttled separately.
struct InputRateLimiter {
    let capacity: Double
    let refillPerSecond: Double
    private(set) var tokens: Double
    private var lastRefill: Double?

    init(capacity: Double, refillPerSecond: Double) {
        self.capacity = capacity
        self.refillPerSecond = refillPerSecond
        self.tokens = capacity
    }

    /// Binary floating point lands a hair under a whole token on
    /// refills that are exact on paper (0.1 s × 10/s =
    /// 0.9999999999999999), which silently costs the guest a token per
    /// burst. Tolerate that rounding error only; it is far below any
    /// rate that matters at these limits.
    private static let tokenEpsilon = 1e-9

    mutating func allow(now: Double) -> Bool {
        if let lastRefill = lastRefill {
            // A backwards clock step refills nothing.
            let elapsed = max(0, now - lastRefill)
            tokens = min(capacity, tokens + elapsed * refillPerSecond)
        }
        lastRefill = now
        guard tokens >= 1 - Self.tokenEpsilon else { return false }
        tokens = max(0, tokens - 1)
        return true
    }
}

// MARK: - CGEvent execution

enum InputInjector {
    /// Runs on TextInjector's serial queue; completion is called on
    /// that queue. `activatePID` is the captured window's app: keys
    /// must land in the window the guest is watching, not in whatever
    /// app happens to be frontmost on the Mac.
    static func injectKey(
        _ stroke: KeyStroke,
        activatePID: Int32?,
        completion: @escaping (Result<Void, InputValidationError>) -> Void
    ) {
        TextInjector.queue.async {
            do {
                guard AXIsProcessTrusted() else {
                    throw InputValidationError.accessibilityDenied
                }
                activate(pid: activatePID)
                try pressKey(stroke)
                completion(.success(()))
            } catch let error as InputValidationError {
                completion(.failure(error))
            } catch {
                completion(.failure(.eventCreationFailed))
            }
        }
    }

    /// Pointer position is resolved inside the queue from the live
    /// cursor location, so a burst of queued 20 Hz moves composes
    /// correctly instead of every event basing itself on the cursor
    /// position at enqueue time.
    static func injectPointer(
        _ action: PointerAction,
        windowFrame: CGRect,
        activatePID: Int32?,
        completion: @escaping (Result<Void, InputValidationError>) -> Void
    ) {
        TextInjector.queue.async {
            do {
                guard AXIsProcessTrusted() else {
                    throw InputValidationError.accessibilityDenied
                }
                guard PointerGeometry.isUsableFrame(windowFrame) else {
                    throw InputValidationError.noCapture
                }
                let current = CGEvent(source: nil)?.location
                    ?? PointerGeometry.center(of: windowFrame)
                let target = PointerGeometry.target(
                    current: current, action: action,
                    windowFrame: windowFrame)
                switch action {
                case .move(let dx, let dy):
                    if dx == 0 && dy == 0 { break }
                    try moveCursor(to: target)
                case .click(let button):
                    // Pre-activate so the click is not consumed as a
                    // focus click when the captured app is behind.
                    activate(pid: activatePID)
                    if !PointerGeometry.contains(current, in: windowFrame) {
                        try moveCursor(to: target)
                    }
                    try click(button: button, at: target)
                case .scroll(let dx, let dy):
                    if dx == 0 && dy == 0 { break }
                    activate(pid: activatePID)
                    if !PointerGeometry.contains(current, in: windowFrame) {
                        try moveCursor(to: target)
                    }
                    try scroll(dx: dx, dy: dy, at: target)
                }
                completion(.success(()))
            } catch let error as InputValidationError {
                completion(.failure(error))
            } catch {
                completion(.failure(.eventCreationFailed))
            }
        }
    }

    // MARK: Event synthesis

    private static func activate(pid: Int32?) {
        guard let pid = pid, pid > 0,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isActive else { return }
        app.activate()
        Thread.sleep(forTimeInterval: 0.2) // let focus settle
    }

    private static func pressKey(_ stroke: KeyStroke) throws {
        guard let down = CGEvent(keyboardEventSource: nil,
                                 virtualKey: stroke.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil,
                               virtualKey: stroke.keyCode, keyDown: false)
        else {
            throw InputValidationError.eventCreationFailed
        }
        down.flags = stroke.flags
        up.flags = stroke.flags
        down.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.02)
        up.post(tap: .cghidEventTap)
    }

    private static func moveCursor(to point: CGPoint) throws {
        CGWarpMouseCursorPosition(point)
        guard let event = CGEvent(mouseEventSource: nil,
                                  mouseType: .mouseMoved,
                                  mouseCursorPosition: point,
                                  mouseButton: .left) else {
            throw InputValidationError.eventCreationFailed
        }
        event.post(tap: .cghidEventTap)
    }

    private static func click(button: PointerButton,
                              at point: CGPoint) throws {
        let downType: CGEventType = button == .left
            ? .leftMouseDown : .rightMouseDown
        let upType: CGEventType = button == .left
            ? .leftMouseUp : .rightMouseUp
        let cgButton: CGMouseButton = button == .left ? .left : .right
        guard let down = CGEvent(mouseEventSource: nil,
                                 mouseType: downType,
                                 mouseCursorPosition: point,
                                 mouseButton: cgButton),
              let up = CGEvent(mouseEventSource: nil,
                               mouseType: upType,
                               mouseCursorPosition: point,
                               mouseButton: cgButton) else {
            throw InputValidationError.eventCreationFailed
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.03)
        up.post(tap: .cghidEventTap)
    }

    private static func scroll(dx: Double, dy: Double,
                               at point: CGPoint) throws {
        // Pixel units, two wheels. Sign follows natural scrolling:
        // fingers moving down/right (positive PWA delta) move the
        // content down/right, i.e. positive wheel deltas.
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
            wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()),
            wheel3: 0) else {
            throw InputValidationError.eventCreationFailed
        }
        event.location = point
        event.post(tap: .cghidEventTap)
    }
}
