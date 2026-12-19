import XCTest
@testable import XIslandMacHost

final class ProtocolTests: XCTestCase {
    func testParseDefaultsAreLoopback() throws {
        guard case .run(let config) = HostConfig.parse([]) else {
            return XCTFail("expected .run")
        }
        XCTAssertTrue(config.isLoopback)
        XCTAssertNil(config.token)
        XCTAssertEqual(config.port, 8765)
    }

    func testLANForcesToken() throws {
        guard case .run(let config) = HostConfig.parse(["--lan"]) else {
            return XCTFail("expected .run")
        }
        XCTAssertFalse(config.isLoopback)
        XCTAssertEqual(config.token?.count, 24)
        XCTAssertTrue(config.accepts(token: config.token))
        XCTAssertFalse(config.accepts(token: "wrong"))
        XCTAssertFalse(config.accepts(token: nil))
    }

    func testParseRejectsBadArgs() {
        guard case .error = HostConfig.parse(["--port", "99999"]) else {
            return XCTFail("expected .error for out-of-range port")
        }
        guard case .error = HostConfig.parse(["--nope"]) else {
            return XCTFail("expected .error for unknown flag")
        }
    }

    func testClientMessageDecodingIgnoresUnknownFields() throws {
        let data = Data(#"{"type":"startCapture","windowID":42,"fps":15,"futureField":true}"#.utf8)
        let message = try XCTUnwrap(JSONWire.decodeClientMessage(data))
        XCTAssertEqual(message.type, "startCapture")
        XCTAssertEqual(message.windowID, 42)
        XCTAssertEqual(message.fps, 15)
    }

    func testParseSignalingAndPWADir() throws {
        guard case .run(let config) = HostConfig.parse([
            "--signaling", "wss://signal.example.com",
            "--room", "room-1", "--host-token", "host-secret",
            "--pairing-id", "pair-1", "--pairing-token", "qr-token",
            "--pwa-dir", "/tmp/pwa",
        ]) else { return XCTFail("expected .run") }
        XCTAssertTrue(config.signalingEnabled)
        XCTAssertEqual(config.roomID, "room-1")
        XCTAssertEqual(config.pairingID, "pair-1")
        XCTAssertEqual(config.pwaDirectory, "/tmp/pwa")

        // Partial signaling config is an error, not a silent half-bridge.
        guard case .error = HostConfig.parse(["--signaling", "wss://x.example"]) else {
            return XCTFail("expected .error for partial signaling options")
        }
        guard case .error = HostConfig.parse(["--pairing-token", "qr"]) else {
            return XCTFail("expected .error for pairing token without signaling")
        }
        guard case .error = HostConfig.parse([
            "--signaling", "ftp://x.example", "--room", "r", "--host-token", "t",
        ]) else { return XCTFail("expected .error for bad signaling scheme") }
    }

    func testDecodeControlMessageV2AndLegacyAck() throws {
        let v2 = Data(#"{"v":2,"type":"control","kind":"startCapture","id":"m1","sessionId":"s1","ts":1730000000000,"payload":{"windowID":42,"fps":15}}"#.utf8)
        let control = try XCTUnwrap(JSONWire.decodeControlMessage(v2))
        XCTAssertEqual(control.type, "startCapture")
        XCTAssertEqual(control.windowID, 42)
        XCTAssertEqual(control.sessionId, "s1")

        let v2Ack = Data(#"{"v":2,"type":"ack","kind":"frame","id":"a1","sessionId":"s1","seq":9,"ts":1730000000000}"#.utf8)
        XCTAssertEqual(JSONWire.decodeControlMessage(v2Ack)?.seq, 9)

        let payloadAck = Data(#"{"v":2,"type":"ack","kind":"frame","payload":{"seq":10}}"#.utf8)
        XCTAssertEqual(JSONWire.decodeControlMessage(payloadAck)?.seq, 10)

        let legacyAck = Data(#"{"type":"ack","seq":11}"#.utf8)
        XCTAssertEqual(JSONWire.decodeControlMessage(legacyAck)?.seq, 11)
    }

    func testHTTPRequestParsing() throws {
        let raw = "GET /ws?token=abc%20123 HTTP/1.1\r\nHost: mac.local\r\nUpgrade: websocket\r\nSec-WebSocket-Key: xyz\r\n"
        let request = try XCTUnwrap(HTTPRequest.parse(Data(raw.utf8)))
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/ws")
        XCTAssertEqual(request.query["token"], "abc 123")
        XCTAssertEqual(request.headers["upgrade"], "websocket")
        XCTAssertEqual(request.contentLength, 0)
    }
}


extension ProtocolTests {
    func testBrowserOriginGuardNoTokenMode() {
        // Non-browser local agent (no Origin) on loopback: allowed.
        XCTAssertTrue(HTTPServer.browserOriginAllowed(
            headers: ["host": "127.0.0.1:8765"], tokenConfigured: false))
        // Same-origin PWA page: allowed.
        XCTAssertTrue(HTTPServer.browserOriginAllowed(
            headers: ["host": "127.0.0.1:8765", "origin": "http://127.0.0.1:8765"],
            tokenConfigured: false))
        // Malicious website driving loopback: rejected.
        XCTAssertFalse(HTTPServer.browserOriginAllowed(
            headers: ["host": "127.0.0.1:8765", "origin": "https://evil.example"],
            tokenConfigured: false))
        // Same host, different port is a different origin: rejected.
        XCTAssertFalse(HTTPServer.browserOriginAllowed(
            headers: ["host": "127.0.0.1:8765", "origin": "http://127.0.0.1:3000"],
            tokenConfigured: false))
        // DNS rebinding hostname: rejected even without Origin.
        XCTAssertFalse(HTTPServer.browserOriginAllowed(
            headers: ["host": "evil.example:8765"], tokenConfigured: false))
        // Token mode: token is the gate, cross-origin hosting allowed.
        XCTAssertTrue(HTTPServer.browserOriginAllowed(
            headers: ["host": "192.168.1.8:8765", "origin": "https://pwa.example"],
            tokenConfigured: true))
    }

    func testApprovalRedactionCoversValues() {
        let out = ApprovalRouter.redacted([
            "command": "curl -H 'Authorization: Bearer abcdefgh12345678'",
            "path": "/Users/meteor/.ssh/id_ed25519",
            "plain": "limit=5",
        ])
        XCTAssertFalse(out["command"]!.contains("abcdefgh12345678"))
        XCTAssertFalse(out["path"]!.contains("/Users/meteor"))
        XCTAssertEqual(out["plain"], "limit=5")
    }
}
