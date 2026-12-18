import XCTest
@testable import XIslandMacHost

/// Key/pointer injection (control/injectKey, control/pointer):
/// key table, modifier parsing, pointer validation, captured-window
/// geometry, rate limiting, and the wire decode shapes the PWA
/// actually sends. CGEvent synthesis itself needs a real Mac desktop
/// (Accessibility grant) and is verified manually; everything that
/// can be decided without one is pinned here, negatives included.
final class InputInjectorTests: XCTestCase {

    // MARK: KeyMap — the PWA virtual keyboard

    func testNamedKeysFromVirtualKeyboard() {
        // Exactly the keys pwa/ui-logic.mjs KEY_ROWS emits.
        let expected: [(String, CGKeyCode)] = [
            ("escape", 53), ("tab", 48), ("backspace", 51),
            ("return", 36), ("left", 123), ("up", 126),
            ("down", 125), ("right", 124), (" ", 49),
        ]
        for (key, code) in expected {
            XCTAssertEqual(
                try? KeyMap.resolve(key: key, modifiers: []).get(),
                KeyStroke(keyCode: code, modifiers: []), key)
        }
    }

    func testNamedKeyAliases() {
        for (key, code) in [("esc", CGKeyCode(53)), ("enter", 36),
                            ("delete", 51), ("forwardDelete", 117),
                            ("space", 49), ("arrowLeft", 123),
                            ("home", 115), ("pageDown", 121)] {
            XCTAssertEqual(
                try? KeyMap.resolve(key: key, modifiers: nil).get().keyCode,
                code, key)
        }
    }

    func testShortcutCombos() {
        // The PWA shortcut row: ⌘C/V/X/Z/A/S.
        for (key, code) in [("c", CGKeyCode(8)), ("v", 9), ("x", 7),
                            ("z", 6), ("a", 0), ("s", 1)] {
            XCTAssertEqual(
                try? KeyMap.resolve(key: key,
                                    modifiers: ["command"]).get(),
                KeyStroke(keyCode: code, modifiers: [.command]), key)
        }
        // Sticky modifiers merge with the key's own; aliases parse;
        // duplicates dedupe.
        XCTAssertEqual(
            try? KeyMap.resolve(
                key: "z",
                modifiers: ["command", "shift", "cmd"]).get(),
            KeyStroke(keyCode: 6, modifiers: [.command, .shift]))
        XCTAssertEqual(
            try? KeyMap.resolve(
                key: "escape",
                modifiers: ["option", "alt", "control", "ctrl"]).get(),
            KeyStroke(keyCode: 53, modifiers: [.option, .control]))
    }

    func testUppercaseLetterDoesNotImplyShift() {
        // Shortcut semantics: "C" + command is Cmd+C, not Cmd+Shift+C.
        XCTAssertEqual(
            try? KeyMap.resolve(key: "C", modifiers: ["command"]).get(),
            KeyStroke(keyCode: 8, modifiers: [.command]))
        XCTAssertEqual(
            try? KeyMap.resolve(key: "C", modifiers: ["shift"]).get(),
            KeyStroke(keyCode: 8, modifiers: [.shift]))
    }

    func testKeyFlags() {
        let stroke = KeyStroke(keyCode: 8,
                               modifiers: [.command, .shift])
        XCTAssertTrue(stroke.flags.contains(.maskCommand))
        XCTAssertTrue(stroke.flags.contains(.maskShift))
        XCTAssertFalse(stroke.flags.contains(.maskAlternate))
    }

    func testKeyNegatives() {
        XCTAssertEqual(KeyMap.resolve(key: nil, modifiers: []),
                       .failure(.missingKey))
        XCTAssertEqual(KeyMap.resolve(key: "", modifiers: []),
                       .failure(.missingKey))
        XCTAssertEqual(KeyMap.resolve(key: "f13", modifiers: []),
                       .failure(.unknownKey("f13")))
        XCTAssertEqual(KeyMap.resolve(key: "hello", modifiers: []),
                       .failure(.unknownKey("hello")))
        // Shifted symbols are layout-dependent: send base + shift.
        XCTAssertEqual(KeyMap.resolve(key: "!", modifiers: []),
                       .failure(.unknownKey("!")))
        // A modifier alone is not a key press.
        XCTAssertEqual(KeyMap.resolve(key: "command", modifiers: []),
                       .failure(.unknownKey("command")))
        XCTAssertEqual(
            KeyMap.resolve(key: "c", modifiers: ["hyper"]),
            .failure(.unknownModifier("hyper")))
        XCTAssertEqual(
            KeyMap.resolve(key: "c",
                           modifiers: Array(repeating: "command",
                                            count: 9)),
            .failure(.tooManyModifiers))
    }

    // MARK: PointerAction validation

    func testPointerResolve() {
        XCTAssertEqual(
            PointerAction.resolve(kind: "move", button: nil,
                                  dx: 12, dy: -4),
            .success(.move(dx: 12, dy: -4)))
        XCTAssertEqual(
            PointerAction.resolve(kind: "scroll", button: nil,
                                  dx: 0, dy: 30),
            .success(.scroll(dx: 0, dy: 30)))
        XCTAssertEqual(
            PointerAction.resolve(kind: "click", button: "left",
                                  dx: nil, dy: nil),
            .success(.click(button: .left)))
        XCTAssertEqual(
            PointerAction.resolve(kind: "click", button: "right",
                                  dx: nil, dy: nil),
            .success(.click(button: .right)))
        // Oversized deltas clamp instead of teleporting.
        XCTAssertEqual(
            PointerAction.resolve(kind: "move", button: nil,
                                  dx: 99999, dy: -99999),
            .success(.move(dx: PointerAction.maxMoveDelta,
                           dy: -PointerAction.maxMoveDelta)))
        XCTAssertEqual(
            PointerAction.resolve(kind: "scroll", button: nil,
                                  dx: 99999, dy: 0),
            .success(.scroll(dx: PointerAction.maxScrollDelta, dy: 0)))
    }

    func testPointerNegatives() {
        XCTAssertEqual(
            PointerAction.resolve(kind: nil, button: nil, dx: 1, dy: 1),
            .failure(.missingPointerKind))
        XCTAssertEqual(
            PointerAction.resolve(kind: "drag", button: "left",
                                  dx: 1, dy: 1),
            .failure(.unknownPointerKind("drag")))
        XCTAssertEqual(
            PointerAction.resolve(kind: "click", button: nil,
                                  dx: nil, dy: nil),
            .failure(.missingButton))
        XCTAssertEqual(
            PointerAction.resolve(kind: "click", button: "middle",
                                  dx: nil, dy: nil),
            .failure(.unknownButton("middle")))
        XCTAssertEqual(
            PointerAction.resolve(kind: "move", button: nil,
                                  dx: nil, dy: 1),
            .failure(.missingDelta))
        XCTAssertEqual(
            PointerAction.resolve(kind: "scroll", button: nil,
                                  dx: 1, dy: nil),
            .failure(.missingDelta))
        XCTAssertEqual(
            PointerAction.resolve(kind: "move", button: nil,
                                  dx: .infinity, dy: 0),
            .failure(.nonFiniteDelta))
        XCTAssertEqual(
            PointerAction.resolve(kind: "move", button: nil,
                                  dx: 0, dy: .nan),
            .failure(.nonFiniteDelta))
    }

    // MARK: PointerGeometry — mapping onto the captured window

    private let frame = CGRect(x: 100, y: 50, width: 800, height: 600)

    func testMoveInsideWindowIsRelative() {
        XCTAssertEqual(
            PointerGeometry.target(
                current: CGPoint(x: 500, y: 350),
                action: .move(dx: 40, dy: -20), windowFrame: frame),
            CGPoint(x: 540, y: 330))
    }

    func testMoveClampsInsideWindow() {
        // Huge deltas stop 1pt inside the frame, never outside it.
        XCTAssertEqual(
            PointerGeometry.target(
                current: CGPoint(x: 500, y: 350),
                action: .move(dx: 2400, dy: 2400), windowFrame: frame),
            CGPoint(x: 899, y: 649))
        XCTAssertEqual(
            PointerGeometry.target(
                current: CGPoint(x: 500, y: 350),
                action: .move(dx: -2400, dy: -2400), windowFrame: frame),
            CGPoint(x: 101, y: 51))
    }

    func testMoveOutsideWindowStartsFromCenter() {
        // First touchpad move with the physical cursor elsewhere:
        // base is the window centre, not the foreign position.
        XCTAssertEqual(
            PointerGeometry.target(
                current: CGPoint(x: 10, y: 10),
                action: .move(dx: 10, dy: 10), windowFrame: frame),
            CGPoint(x: 510, y: 360))
    }

    func testClickAndScrollOutsideWindowLandOnCenter() {
        // Never a clamped edge (window controls) and never the app
        // the physical cursor happens to be over.
        for action in [PointerAction.click(button: .left),
                       .click(button: .right),
                       .scroll(dx: 0, dy: 40)] {
            XCTAssertEqual(
                PointerGeometry.target(
                    current: CGPoint(x: 2000, y: 2000),
                    action: action, windowFrame: frame),
                CGPoint(x: 500, y: 350))
        }
    }

    func testClickInsideWindowStaysAtCursor() {
        XCTAssertEqual(
            PointerGeometry.target(
                current: CGPoint(x: 300, y: 200),
                action: .click(button: .left), windowFrame: frame),
            CGPoint(x: 300, y: 200))
    }

    func testUsableFrame() {
        XCTAssertTrue(PointerGeometry.isUsableFrame(frame))
        XCTAssertFalse(PointerGeometry.isUsableFrame(.zero))
        XCTAssertFalse(PointerGeometry.isUsableFrame(
            CGRect(x: 0, y: 0, width: 2, height: 600)))
        XCTAssertFalse(PointerGeometry.isUsableFrame(
            CGRect(x: CGFloat.nan, y: 0, width: 800, height: 600)))
    }

    // MARK: InputRateLimiter

    func testRateLimiterBurstThenRefill() {
        var limiter = InputRateLimiter(capacity: 3, refillPerSecond: 10)
        XCTAssertTrue(limiter.allow(now: 100))
        XCTAssertTrue(limiter.allow(now: 100))
        XCTAssertTrue(limiter.allow(now: 100))
        XCTAssertFalse(limiter.allow(now: 100))
        // 0.1 s at 10/s refills exactly one token.
        XCTAssertTrue(limiter.allow(now: 100.1))
        XCTAssertFalse(limiter.allow(now: 100.1))
        // Idle time refills only up to capacity.
        XCTAssertTrue(limiter.allow(now: 200))
        XCTAssertTrue(limiter.allow(now: 200))
        XCTAssertTrue(limiter.allow(now: 200))
        XCTAssertFalse(limiter.allow(now: 200))
    }

    func testRateLimiterBackwardsClockRefillsNothing() {
        var limiter = InputRateLimiter(capacity: 1, refillPerSecond: 10)
        XCTAssertTrue(limiter.allow(now: 100))
        XCTAssertFalse(limiter.allow(now: 50))
    }

    // MARK: Wire decode shapes

    func testDecodeInjectKeyEnvelope() throws {
        let data = Data(#"{"v":2,"type":"control","kind":"injectKey","id":"k1","sessionId":"s1","ts":1730000000000,"payload":{"key":"c","modifiers":["command","shift"]}}"#.utf8)
        let message = try XCTUnwrap(JSONWire.decodeControlMessage(data))
        XCTAssertEqual(message.type, "injectKey")
        XCTAssertEqual(message.key, "c")
        XCTAssertEqual(message.modifiers, ["command", "shift"])
    }

    func testDecodePointerEnvelopeKeepsActionKind() throws {
        // Envelope kind "pointer" vs payload kind "move": the action
        // must survive the merge (it used to be overwritten).
        let data = Data(#"{"v":2,"type":"control","kind":"pointer","id":"p1","ts":1730000000000,"payload":{"kind":"move","dx":12,"dy":-4}}"#.utf8)
        let message = try XCTUnwrap(JSONWire.decodeControlMessage(data))
        XCTAssertEqual(message.type, "pointer")
        XCTAssertEqual(message.pointerKind, "move")
        XCTAssertEqual(message.dx, 12)
        XCTAssertEqual(message.dy, -4)
    }

    func testDecodePointerClickAndFlattenedAndLegacyShapes() throws {
        let click = Data(#"{"v":2,"type":"control","kind":"pointer","payload":{"kind":"click","button":"right"}}"#.utf8)
        let clickMessage = try XCTUnwrap(
            JSONWire.decodeControlMessage(click))
        XCTAssertEqual(clickMessage.pointerKind, "click")
        XCTAssertEqual(clickMessage.button, "right")

        // Signaling bridge flattened form: type already "pointer",
        // kind already the action, payload still nested.
        let flattened = Data(#"{"type":"pointer","kind":"scroll","payload":{"kind":"scroll","dx":0,"dy":30},"dx":0,"dy":30}"#.utf8)
        let flatMessage = try XCTUnwrap(
            JSONWire.decodeControlMessage(flattened))
        XCTAssertEqual(flatMessage.type, "pointer")
        XCTAssertEqual(flatMessage.pointerKind, "scroll")
        XCTAssertEqual(flatMessage.dy, 30)

        // Legacy direct shape.
        let legacy = Data(#"{"type":"pointer","kind":"move","dx":5,"dy":6}"#.utf8)
        let legacyMessage = try XCTUnwrap(
            JSONWire.decodeControlMessage(legacy))
        XCTAssertEqual(legacyMessage.pointerKind, "move")
        XCTAssertEqual(legacyMessage.dx, 5)
    }

    func testDecodeRejectsMistypedInputFields() {
        // Mistyped fields fail the whole decode (bad_control at the
        // bridge) instead of being coerced into an injection.
        let badModifiers = Data(#"{"v":2,"type":"control","kind":"injectKey","payload":{"key":"c","modifiers":[42]}}"#.utf8)
        XCTAssertNil(JSONWire.decodeControlMessage(badModifiers))
        let badDelta = Data(#"{"v":2,"type":"control","kind":"pointer","payload":{"kind":"move","dx":"fast","dy":0}}"#.utf8)
        XCTAssertNil(JSONWire.decodeControlMessage(badDelta))
    }
}
