import XCTest
@testable import XIslandMacHost

final class MobileCaptureTests: XCTestCase {
    func testMacControlsDisplaySharingAndDefaultsToWindowOnly() throws {
        guard case .run(let original) = HostConfig.parse([]),
              case .run(let allowed) = HostConfig.parse(["--share-display", "91"]) else {
            return XCTFail("expected run")
        }
        XCTAssertNil(original.sharedDisplayID)
        XCTAssertEqual(allowed.sharedDisplayID, 91)
        XCTAssertNotNil(allowed.token)
        XCTAssertFalse(allowed.accepts(token: nil))
        XCTAssertEqual(original.captureSource(for: .init(type: "startCapture", windowID: 91)), .window(91))
        XCTAssertNil(original.captureSource(for: .init(type: "startCapture", displayID: 91, confirmDisplay: true)))
        XCTAssertNil(allowed.captureSource(for: .init(type: "startCapture", windowID: 0)))
        XCTAssertNil(allowed.captureSource(for: .init(type: "startCapture", displayID: 91)))
        XCTAssertNil(allowed.captureSource(for: .init(type: "startCapture", displayID: 92, confirmDisplay: true)))
        XCTAssertNil(allowed.captureSource(for: .init(type: "startCapture", windowID: 1, displayID: 91, confirmDisplay: true)))
        let data = Data(#"{"v":2,"type":"control","kind":"startCapture","payload":{"displayID":91,"confirmDisplay":true}}"#.utf8)
        let message = try XCTUnwrap(JSONWire.decodeControlMessage(data))
        XCTAssertEqual(allowed.captureSource(for: message), .display(91))
    }

    func testNoImplicitDisplaySelection() {
        for args in [["--share-display"], ["--share-display","0"], ["--share-display","all"],
                     ["--share-display","-1"], ["--share-display","91","--share-display","91"]] {
            guard case .error = HostConfig.parse(args) else { return XCTFail("invalid display") }
        }
    }
}
