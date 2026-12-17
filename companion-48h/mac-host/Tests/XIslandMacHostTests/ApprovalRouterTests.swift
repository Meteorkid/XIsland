import XCTest
@testable import XIslandMacHost

final class ApprovalRouterTests: XCTestCase {
    private func submit(_ router: ApprovalRouter, id: String = "req-1",
                        sessionId: String = "sess-1",
                        ttlMs: Double = 60_000,
                        nowMs: Double = 1_000_000) throws -> ApprovalRouter.Request {
        try router.submit(id: id, sessionId: sessionId, agent: "codex",
                          title: "Run rm?", category: "approval", risk: "high",
                          action: "shell", params: ["cmd": "rm x", "api_key": "shh"],
                          ttlMs: ttlMs, nowMs: nowMs)
    }

    func testSubmitRedactsSecretsAndListsPending() throws {
        let router = ApprovalRouter()
        let request = try submit(router)
        XCTAssertEqual(request.params["api_key"], "•••")
        XCTAssertEqual(request.params["cmd"], "rm x")
        XCTAssertEqual(router.pending(nowMs: 1_001_000).map(\.id), ["req-1"])
    }

    func testSubmitValidation() {
        let router = ApprovalRouter()
        XCTAssertThrowsError(try router.submit(
            id: "a", sessionId: nil, agent: "x", title: "t",
            category: nil, risk: nil, action: nil, params: [:], ttlMs: nil))
        XCTAssertThrowsError(try router.submit(
            id: "a", sessionId: "s", agent: "x", title: "t",
            category: "bogus", risk: nil, action: nil, params: [:], ttlMs: nil))
    }

    func testDuplicateRejected() throws {
        let router = ApprovalRouter()
        _ = try submit(router)
        XCTAssertThrowsError(try submit(router)) { error in
            XCTAssertEqual(error as? ApprovalRouter.SubmitError, .duplicate("req-1"))
        }
    }

    func testDecideClosedLoopOneShot() throws {
        let router = ApprovalRouter()
        var receipts: [ApprovalRouter.Request] = []
        router.onReceipt = { receipts.append($0) }
        _ = try submit(router)
        let decided = try router.decide(requestId: "req-1", sessionId: "sess-1",
                                        kind: "approve", text: nil, nowMs: 1_005_000)
        XCTAssertEqual(decided.status, "approved")
        XCTAssertEqual(decided.decisionKind, "approve")
        XCTAssertEqual(receipts.count, 1)
        XCTAssertTrue(router.pending(nowMs: 1_006_000).isEmpty)
        XCTAssertThrowsError(try router.decide(
            requestId: "req-1", sessionId: "sess-1", kind: "deny",
            text: nil, nowMs: 1_007_000)) { error in
            XCTAssertEqual(error as? ApprovalRouter.DecideError,
                           .alreadyDecided("approved"))
        }
    }

    func testDecideSessionMismatchAndUnknown() throws {
        let router = ApprovalRouter()
        _ = try submit(router)
        XCTAssertThrowsError(try router.decide(
            requestId: "req-1", sessionId: "other", kind: "approve",
            text: nil, nowMs: 1_001_000)) { error in
            XCTAssertEqual(error as? ApprovalRouter.DecideError, .sessionMismatch)
        }
        XCTAssertThrowsError(try router.decide(
            requestId: "nope", sessionId: "sess-1", kind: "approve",
            text: nil, nowMs: 1_001_000)) { error in
            XCTAssertEqual(error as? ApprovalRouter.DecideError,
                           .unknownRequest("nope"))
        }
        // Mismatch must not consume the request.
        XCTAssertEqual(router.pending(nowMs: 1_002_000).count, 1)
    }

    func testExpiryOnDecideAndRead() throws {
        let router = ApprovalRouter()
        _ = try submit(router, ttlMs: 5_000)
        XCTAssertThrowsError(try router.decide(
            requestId: "req-1", sessionId: "sess-1", kind: "approve",
            text: nil, nowMs: 1_006_000)) { error in
            XCTAssertEqual(error as? ApprovalRouter.DecideError, .expired)
        }
        XCTAssertEqual(router.request(id: "req-1", nowMs: 1_007_000)?.status, "expired")
    }

    func testCancel() throws {
        let router = ApprovalRouter()
        _ = try submit(router)
        XCTAssertEqual(router.cancel(requestId: "req-1", nowMs: 1_001_000)?.status,
                       "cancelled")
        XCTAssertNil(router.cancel(requestId: "req-1", nowMs: 1_002_000))
    }

    func testHeartbeatDecision() {
        XCTAssertFalse(CaptureEngine.shouldHeartbeat(
            isRunning: false, hasFrame: true, lastFrameAge: 10, interval: 2))
        XCTAssertFalse(CaptureEngine.shouldHeartbeat(
            isRunning: true, hasFrame: false, lastFrameAge: 10, interval: 2))
        XCTAssertFalse(CaptureEngine.shouldHeartbeat(
            isRunning: true, hasFrame: true, lastFrameAge: 1, interval: 2))
        XCTAssertTrue(CaptureEngine.shouldHeartbeat(
            isRunning: true, hasFrame: true, lastFrameAge: 2.5, interval: 2))
    }

    func testAdaptiveFrameBytesPressure() {
        var controller = AdaptiveController(fps: 15, quality: 0.7)
        var changed = false
        for _ in 0..<20 {
            changed = controller.observe(encodeMs: 5, rttMs: 20,
                                         droppedRatio: 0, frameBytes: 300_000)
                || changed
        }
        XCTAssertTrue(changed)
        XCTAssertLessThan(controller.settings.quality, 0.7,
                          "oversized frames step quality down first")
    }
}
