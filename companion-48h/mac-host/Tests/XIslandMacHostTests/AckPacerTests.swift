import XCTest
@testable import XIslandMacHost

/// AckPacer is pure logic with injected time: every test drives a
/// synthetic clock in seconds, no sleeping, no Date.
final class AckPacerTests: XCTestCase {

    /// Drive `cycles` send/ack rounds at a fixed RTT, spaced widely
    /// enough that pacing never denies a send. Returns the time just
    /// after the last ack, ready for the next send.
    private func driveAcks(_ pacer: inout AckPacer, cycles: Int,
                           rtt: Double, startSeq: UInt64 = 1,
                           startTime: Double = 0) -> Double {
        var now = startTime
        for i in 0..<cycles {
            let seq = startSeq + UInt64(i)
            XCTAssertTrue(pacer.tryAcquire(seq: seq, chunkCount: 3, now: now),
                          "send \(seq) at \(now) should be allowed")
            XCTAssertTrue(pacer.recordAck(seq: seq, now: now + rtt))
            // Spacing must clear even the 400 ms cap interval, or a
            // recovery drive would be denied by its own pacing.
            now += max(0.45, rtt + 0.1)
        }
        return now
    }

    // MARK: Starting rate

    func testStartsAtFiveFps() {
        var pacer = AckPacer()
        XCTAssertEqual(pacer.interval, 0.2, accuracy: 0.0001)
        XCTAssertEqual(pacer.effectiveInterval(chunkCount: 1), 0.2, accuracy: 0.0001)
        XCTAssertNil(pacer.rttEWMA)
        // First frame goes immediately; the next must wait 200 ms.
        XCTAssertTrue(pacer.tryAcquire(seq: 1, chunkCount: 3, now: 0))
        XCTAssertFalse(pacer.tryAcquire(seq: 2, chunkCount: 3, now: 0.199))
        XCTAssertTrue(pacer.tryAcquire(seq: 2, chunkCount: 3, now: 0.2))
    }

    func testDeniedFrameIsNotRecorded() {
        var pacer = AckPacer()
        XCTAssertTrue(pacer.tryAcquire(seq: 1, chunkCount: 3, now: 0))
        // Too soon: dropped, not queued, and seq 2 stays unknown.
        XCTAssertFalse(pacer.tryAcquire(seq: 2, chunkCount: 3, now: 0.1))
        XCTAssertEqual(pacer.inFlightCount, 1)
        XCTAssertFalse(pacer.recordAck(seq: 2, now: 0.15))
        // The retry is a newer frame; it is judged fresh at 200 ms.
        XCTAssertTrue(pacer.tryAcquire(seq: 3, chunkCount: 3, now: 0.2))
    }

    // MARK: RTT-driven adaptation

    func testFastAcksTightenToFloor() {
        var pacer = AckPacer()
        // 40 ms RTT: target = clamp(40/2, 100, 400) = 100 ms floor.
        _ = driveAcks(&pacer, cycles: 8, rtt: 0.04)
        XCTAssertEqual(pacer.rttEWMA ?? -1, 0.04, accuracy: 0.001)
        XCTAssertLessThan(pacer.interval, 0.105)
        XCTAssertGreaterThanOrEqual(pacer.interval, 0.1)
        // More fast acks never break the 100 ms floor.
        _ = driveAcks(&pacer, cycles: 8, rtt: 0.01, startSeq: 100, startTime: 10)
        XCTAssertEqual(pacer.interval, 0.1, accuracy: 0.001)
    }

    func testModerateRttSettlesNearHalfRtt() {
        var pacer = AckPacer()
        // 300 ms RTT with a 2-frame window sustains ~150 ms spacing.
        _ = driveAcks(&pacer, cycles: 12, rtt: 0.3)
        XCTAssertEqual(pacer.interval, 0.15, accuracy: 0.01)
    }

    func testSlowAcksWidenToCap() {
        var pacer = AckPacer()
        // 900 ms RTT: target = clamp(900/2, 100, 400) = 400 ms cap.
        _ = driveAcks(&pacer, cycles: 8, rtt: 0.9)
        XCTAssertGreaterThan(pacer.interval, 0.39)
        XCTAssertLessThanOrEqual(pacer.interval, 0.4)
    }

    func testRecoveryAfterSlowEpisode() {
        var pacer = AckPacer()
        var now = driveAcks(&pacer, cycles: 6, rtt: 0.9)
        XCTAssertGreaterThan(pacer.interval, 0.35)
        now = driveAcks(&pacer, cycles: 16, rtt: 0.04,
                        startSeq: 100, startTime: now)
        XCTAssertLessThan(pacer.interval, 0.12)
    }

    func testUnknownAndDuplicateAcksAreIgnored() {
        var pacer = AckPacer()
        // Ack for a frame this pacer never sent (e.g. DataChannel).
        XCTAssertFalse(pacer.recordAck(seq: 42, now: 0))
        XCTAssertNil(pacer.rttEWMA)
        XCTAssertEqual(pacer.interval, 0.2, accuracy: 0.0001)

        XCTAssertTrue(pacer.tryAcquire(seq: 1, chunkCount: 3, now: 0))
        XCTAssertTrue(pacer.recordAck(seq: 1, now: 0.04))
        let intervalAfterAck = pacer.interval
        XCTAssertFalse(pacer.recordAck(seq: 1, now: 0.05)) // duplicate
        XCTAssertEqual(pacer.interval, intervalAfterAck, accuracy: 0.0001)
    }

    func testVeryLateAckSampleIsClamped() {
        var pacer = AckPacer()
        XCTAssertTrue(pacer.tryAcquire(seq: 1, chunkCount: 3, now: 0))
        // Ack 10 s later (backgrounded guest): sample clamps to
        // 2 * ackTimeout = 1.2 s, interval moves halfway to the cap.
        XCTAssertTrue(pacer.recordAck(seq: 1, now: 10))
        XCTAssertEqual(pacer.rttEWMA ?? -1, 1.2, accuracy: 0.001)
        XCTAssertEqual(pacer.interval, 0.3, accuracy: 0.001)
    }

    // MARK: Chunk budget floor

    func testChunkBudgetFloor() {
        var pacer = AckPacer()
        _ = driveAcks(&pacer, cycles: 8, rtt: 0.04) // interval ~100 ms
        // 25 chunks/s ceiling: 3 chunks -> 120 ms, 5 -> 200 ms.
        XCTAssertEqual(pacer.effectiveInterval(chunkCount: 3), 0.12, accuracy: 0.001)
        XCTAssertEqual(pacer.effectiveInterval(chunkCount: 5), 0.2, accuracy: 0.001)
        // Budget floor wins over the 400 ms cap for huge frames.
        XCTAssertEqual(pacer.effectiveInterval(chunkCount: 15), 0.6, accuracy: 0.001)
        // Small frames still obey the adaptive interval floor.
        XCTAssertEqual(pacer.effectiveInterval(chunkCount: 1), 0.1, accuracy: 0.005)
    }

    func testChunkBudgetGatesSends() {
        var pacer = AckPacer()
        let now = driveAcks(&pacer, cycles: 8, rtt: 0.04) // ~100 ms interval
        XCTAssertTrue(pacer.tryAcquire(seq: 50, chunkCount: 5, now: now))
        XCTAssertTrue(pacer.recordAck(seq: 50, now: now + 0.04))
        // Next 5-chunk frame needs 200 ms spacing despite fast acks.
        XCTAssertFalse(pacer.tryAcquire(seq: 51, chunkCount: 5, now: now + 0.19))
        XCTAssertTrue(pacer.tryAcquire(seq: 51, chunkCount: 5, now: now + 0.21))
    }

    // MARK: In-flight window

    func testInFlightWindowDefersThirdFrame() {
        var pacer = AckPacer()
        let now = driveAcks(&pacer, cycles: 8, rtt: 0.04) // ~100 ms interval
        XCTAssertTrue(pacer.tryAcquire(seq: 50, chunkCount: 3, now: now))
        XCTAssertTrue(pacer.tryAcquire(seq: 51, chunkCount: 3, now: now + 0.12))
        // Interval has elapsed but 2 frames are unacked and the
        // oldest is only 240 ms old (< 600 ms timeout): defer.
        XCTAssertFalse(pacer.tryAcquire(seq: 52, chunkCount: 3, now: now + 0.24))
        XCTAssertEqual(pacer.inFlightCount, 2)
        // One ack frees the window; the next frame goes at once.
        XCTAssertTrue(pacer.recordAck(seq: 50, now: now + 0.25))
        XCTAssertTrue(pacer.tryAcquire(seq: 52, chunkCount: 3, now: now + 0.25))
    }

    // MARK: Ack timeout backoff

    func testAckTimeoutBacksOffButDoesNotStall() {
        var pacer = AckPacer()
        XCTAssertTrue(pacer.tryAcquire(seq: 1, chunkCount: 3, now: 0))
        XCTAssertTrue(pacer.tryAcquire(seq: 2, chunkCount: 3, now: 0.2))
        // Window full, oldest 400 ms old: still deferred.
        XCTAssertFalse(pacer.tryAcquire(seq: 3, chunkCount: 3, now: 0.4))
        // At 600 ms the oldest frame is presumed lost: pruned,
        // interval backs off 200 -> 300 ms, and sending resumes.
        XCTAssertTrue(pacer.tryAcquire(seq: 3, chunkCount: 3, now: 0.6))
        XCTAssertEqual(pacer.interval, 0.3, accuracy: 0.001)
        XCTAssertEqual(pacer.inFlightCount, 2) // seq 2 + seq 3
    }

    func testRepeatedTimeoutsReachCapAndKeepSending() {
        var pacer = AckPacer()
        var now = 0.0
        // No acks at all: each cycle the previous frame times out.
        // Sending must continue every cycle (slow trickle), with the
        // interval widening 200 -> 300 -> 400 ms and stopping there.
        for seq in UInt64(1)...UInt64(6) {
            XCTAssertTrue(pacer.tryAcquire(seq: seq, chunkCount: 3, now: now),
                          "send \(seq) at \(now) must not stall")
            now += 0.61
        }
        XCTAssertEqual(pacer.interval, 0.4, accuracy: 0.001)
        XCTAssertLessThanOrEqual(pacer.inFlightCount, 2)
    }

    func testLateAckAfterPruneIsIgnored() {
        var pacer = AckPacer()
        XCTAssertTrue(pacer.tryAcquire(seq: 1, chunkCount: 3, now: 0))
        XCTAssertTrue(pacer.tryAcquire(seq: 2, chunkCount: 3, now: 0.61))
        // Seq 1 was pruned as timed out; its late ack is unknown and
        // must not feed a bogus RTT sample.
        XCTAssertFalse(pacer.recordAck(seq: 1, now: 0.65))
        XCTAssertNil(pacer.rttEWMA)
    }

    func testRateLimitedJumpsToCap() {
        var pacer = AckPacer()
        _ = driveAcks(&pacer, cycles: 8, rtt: 0.04)
        XCTAssertLessThan(pacer.interval, 0.105)
        pacer.noteRateLimited()
        XCTAssertEqual(pacer.interval, 0.4, accuracy: 0.0001)
    }

    // MARK: Reset

    func testResetRestoresStartupState() {
        var pacer = AckPacer()
        _ = driveAcks(&pacer, cycles: 8, rtt: 0.04)
        XCTAssertTrue(pacer.tryAcquire(seq: 50, chunkCount: 3, now: 5))
        pacer.reset()
        XCTAssertEqual(pacer.interval, 0.2, accuracy: 0.0001)
        XCTAssertNil(pacer.rttEWMA)
        XCTAssertEqual(pacer.inFlightCount, 0)
        // No last-send memory: a frame goes immediately after reset,
        // and the pre-reset frame's ack is now unknown.
        XCTAssertTrue(pacer.tryAcquire(seq: 51, chunkCount: 3, now: 5))
        XCTAssertFalse(pacer.recordAck(seq: 50, now: 5.04))
        XCTAssertFalse(pacer.tryAcquire(seq: 52, chunkCount: 3, now: 5.1))
        XCTAssertTrue(pacer.tryAcquire(seq: 52, chunkCount: 3, now: 5.2))
    }
}
