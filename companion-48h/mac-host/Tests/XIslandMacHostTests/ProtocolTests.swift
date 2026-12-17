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
