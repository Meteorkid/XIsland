import XCTest
@testable import XIslandMacHost

/// Guest-token scopes (bridge protocol v2.1): parse rules, legacy
/// downgrade, and the required-scope tables shared with signaling
/// (requiredGuestScopes) and the PWA (bridge-v2.mjs).
final class GuestScopeTests: XCTestCase {

    func testParseWireScopesCanonicalOrder() {
        XCTAssertEqual(GuestScopes.parse(wire: ["inject", "view", "view"]),
                       [.view, .inject])
        XCTAssertEqual(GuestScopes.parse(wire: ["approve"])?.wireNames,
                       ["approve"])
        XCTAssertEqual(GuestScopes.parse(wire: [String]()), [])
        XCTAssertEqual(GuestScopes.all.wireNames,
                       ["view", "approve", "inject"])
        XCTAssertEqual(GuestScopes.all.description, "view,approve,inject")
        XCTAssertEqual(GuestScopes().description, "none")
    }

    func testParseRejectsUnknownAndMistypedGrants() {
        // Unknown/mistyped grants parse to nil; callers fall back to
        // legacyMinimal, never to full control.
        XCTAssertNil(GuestScopes.parse(wire: ["view", "root"]))
        XCTAssertNil(GuestScopes.parse(wire: "view"))
        XCTAssertNil(GuestScopes.parse(wire: nil))
        XCTAssertNil(GuestScopes.parse(wire: [42]))
        XCTAssertEqual(GuestScopes.legacyMinimal, [.view])
    }

    func testParseFlagScopes() {
        XCTAssertEqual(GuestScopes.parse(flag: "view,approve"),
                       [.view, .approve])
        XCTAssertEqual(GuestScopes.parse(flag: "inject"), [.inject])
        XCTAssertNil(GuestScopes.parse(flag: "everything"))
        XCTAssertNil(GuestScopes.parse(flag: ""))
    }

    func testRequiredForControlKind() {
        XCTAssertEqual(GuestScopes.required(forControlKind: "injectText"),
                       .inject)
        XCTAssertEqual(GuestScopes.required(forControlKind: "text"),
                       .inject)
        // Synthetic key/pointer input is injection, same gate.
        XCTAssertEqual(GuestScopes.required(forControlKind: "injectKey"),
                       .inject)
        XCTAssertEqual(GuestScopes.required(forControlKind: "pointer"),
                       .inject)
        for kind in ["listWindows", "startCapture", "stopCapture",
                     "setQuality", "permissions", "hello",
                     "request-status", "request-snapshot", "request-media"] {
            XCTAssertEqual(GuestScopes.required(forControlKind: kind), .view,
                           kind)
        }
        // Unrecognized control kinds take the highest gate.
        XCTAssertEqual(GuestScopes.required(forControlKind: "teleport"),
                       .inject)
    }

    func testRequiredForDecisionKind() {
        XCTAssertEqual(GuestScopes.required(forDecisionKind: "approve",
                                            text: nil), .approve)
        XCTAssertEqual(GuestScopes.required(forDecisionKind: "deny",
                                            text: "ignored"), .approve)
        XCTAssertEqual(GuestScopes.required(forDecisionKind: "modify",
                                            text: nil), .approve)
        // Text-carrying answer/modify types into the frontmost app.
        XCTAssertEqual(GuestScopes.required(forDecisionKind: "answer",
                                            text: "yes\n"),
                       [.approve, .inject])
        XCTAssertEqual(GuestScopes.required(forDecisionKind: "modify",
                                            text: "x"),
                       [.approve, .inject])
        XCTAssertEqual(GuestScopes.required(forDecisionKind: "answer",
                                            text: ""), .approve)
    }

    func testRequiredToReceive() {
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "frame-chunk"),
                       .view)
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "windows"),
                       .view)
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "stats"), .view)
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "approval-request"),
                       .approve)
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "approval-resolved"),
                       .approve)
        XCTAssertEqual(GuestScopes.requiredToReceive(kind: "injected"),
                       .inject)
        XCTAssertNil(GuestScopes.requiredToReceive(kind: "hello"))
        XCTAssertNil(GuestScopes.requiredToReceive(kind: "error"))
        XCTAssertNil(GuestScopes.requiredToReceive(kind: "notice"))
    }

    func testGuestScopesFlagParsing() {
        guard case .run(let config) = HostConfig.parse(
            ["--guest-scopes", "view,approve"]) else {
            return XCTFail("expected run config")
        }
        XCTAssertEqual(config.guestScopeCap, [.view, .approve])

        guard case .error = HostConfig.parse(
            ["--guest-scopes", "view,root"]) else {
            return XCTFail("expected parse error for unknown scope")
        }
        guard case .run(let plain) = HostConfig.parse([]) else {
            return XCTFail("expected run config")
        }
        XCTAssertNil(plain.guestScopeCap)
    }

    func testScopeIntersectionAndSuperset() {
        let grant: GuestScopes = [.view, .approve, .inject]
        let cap: GuestScopes = [.view, .approve]
        XCTAssertEqual(grant.intersection(cap), [.view, .approve])
        XCTAssertTrue(cap.isSuperset(of: .approve))
        XCTAssertFalse(cap.isSuperset(of: [.approve, .inject]))
        XCTAssertFalse(GuestScopes.legacyMinimal.contains(.inject))
    }
}
