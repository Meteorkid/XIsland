import XCTest
@testable import XIslandMacHost

final class AdaptiveControllerTests: XCTestCase {
    func testInitialSettingsAreClamped() {
        let controller = AdaptiveController(fps: 120, quality: 2)
        XCTAssertEqual(controller.settings.fps, 30)
        XCTAssertEqual(controller.settings.quality, 0.85)
        XCTAssertEqual(controller.settings.scale, 1.0)
    }

    func testHeavyEncodeShrinksScaleFirst() {
        var controller = AdaptiveController(fps: 15, quality: 0.62)
        controller.cooldownSamples = 1
        // 200 ms encode at 15 fps (66 ms budget) is way over.
        XCTAssertTrue(controller.observe(encodeMs: 200, rttMs: nil, droppedRatio: 0))
        XCTAssertLessThan(controller.settings.scale, 1.0)
        XCTAssertEqual(controller.settings.quality, 0.62, accuracy: 0.001)
    }

    func testCooldownPreventsOscillation() {
        var controller = AdaptiveController(fps: 15, quality: 0.62)
        controller.cooldownSamples = 8
        var changes = 0
        for _ in 0..<8 {
            if controller.observe(encodeMs: 200, rttMs: nil, droppedRatio: 0) { changes += 1 }
        }
        XCTAssertEqual(changes, 1)
    }

    func testRecoveryAfterGoodStreak() {
        var controller = AdaptiveController(fps: 15, quality: 0.62)
        controller.cooldownSamples = 2
        _ = controller.observe(encodeMs: 200, rttMs: nil, droppedRatio: 0)
        _ = controller.observe(encodeMs: 200, rttMs: nil, droppedRatio: 0)
        let shrunk = controller.settings.scale
        XCTAssertLessThan(shrunk, 1.0)
        var recovered = false
        for _ in 0..<20 {
            if controller.observe(encodeMs: 2, rttMs: 20, droppedRatio: 0) { recovered = true }
        }
        XCTAssertTrue(recovered)
        XCTAssertGreaterThan(controller.settings.scale, shrunk)
    }

    func testOverrideClamps() {
        var controller = AdaptiveController(fps: 15, quality: 0.62)
        controller.override(fps: 1, quality: 5)
        XCTAssertEqual(controller.settings.fps, 2)
        XCTAssertEqual(controller.settings.quality, 0.85)
    }

    func testOversizedFrameStepsQualityDown() {
        var controller = AdaptiveController(fps: 15, quality: 0.62)
        controller.cooldownSamples = 1
        // 120 KB > 96 KB ceiling: quality first, scale untouched.
        XCTAssertTrue(controller.observe(encodeMs: 5, rttMs: 30, droppedRatio: 0,
                                         frameBytes: 120_000))
        XCTAssertEqual(controller.settings.quality, 0.54, accuracy: 0.001)
        XCTAssertEqual(controller.settings.scale, 1.0, accuracy: 0.001)
    }

    func testSevereOversizedFrameStepsQualityDownFaster() {
        var controller = AdaptiveController(fps: 15, quality: 0.62)
        controller.cooldownSamples = 1
        // 200 KB > 1.5x ceiling: bigger quality step.
        XCTAssertTrue(controller.observe(encodeMs: 5, rttMs: 30, droppedRatio: 0,
                                         frameBytes: 200_000))
        XCTAssertEqual(controller.settings.quality, 0.50, accuracy: 0.001)
    }

    func testRecoveryRestoresFpsBeforeQuality() {
        var controller = AdaptiveController(fps: 15, quality: 0.62)
        controller.cooldownSamples = 1
        // Degrade under sustained weak network.
        for _ in 0..<12 {
            _ = controller.observe(encodeMs: 5, rttMs: 600, droppedRatio: 0,
                                   frameBytes: 60_000)
        }
        XCTAssertLessThan(controller.settings.fps, 15)
        let degradedQuality = controller.settings.quality
        // Network recovers: fps must come back before quality rises.
        var sawFpsRiseFirst = false
        for _ in 0..<60 {
            let before = controller.settings
            if controller.observe(encodeMs: 2, rttMs: 30, droppedRatio: 0,
                                  frameBytes: 60_000) {
                if controller.settings.fps > before.fps
                    && controller.settings.quality == degradedQuality {
                    sawFpsRiseFirst = true
                }
                if controller.settings.fps >= 15 { break }
            }
        }
        XCTAssertTrue(sawFpsRiseFirst)
        XCTAssertEqual(controller.settings.fps, 15, accuracy: 0.001)
    }

    func testSignalingTrickleRttDoesNotCollapseQuality() {
        var controller = AdaptiveController(fps: 15, quality: 0.62)
        controller.cooldownSamples = 1
        // 400 ms ack RTT is normal on the signaling trickle channel
        // (decode + pacing); it must not trigger step-downs.
        for _ in 0..<10 {
            XCTAssertFalse(controller.observe(encodeMs: 5, rttMs: 400,
                                              droppedRatio: 0, frameBytes: 60_000))
        }
        XCTAssertEqual(controller.settings.quality, 0.62, accuracy: 0.001)
    }
}
