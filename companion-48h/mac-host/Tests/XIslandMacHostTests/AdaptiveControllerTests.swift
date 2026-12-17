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
}
