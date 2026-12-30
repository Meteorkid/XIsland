import XCTest
@testable import XIsland

@MainActor
final class CompanionHostManagerTests: XCTestCase {
    func testPairingURLFormatAndEncoding() {
        let url = CompanionPairingBuilder.pairingURL(
            lanIP: "192.168.1.42",
            hostPort: 48765,
            roomId: "room-abc",
            pairingId: "pair-123",
            token: "tok+with/chars=",
            signalingPort: 48720
        )
        XCTAssertNotNil(url)
        let raw = url?.absoluteString ?? ""
        XCTAssertTrue(raw.hasPrefix("http://192.168.1.42:48765/#"))
        XCTAssertTrue(raw.contains("room=room-abc"))
        XCTAssertTrue(raw.contains("pairingId=pair-123"))
        XCTAssertTrue(raw.contains("token=tok%2Bwith%2Fchars%3D"))
        XCTAssertTrue(raw.contains("server=http%3A%2F%2F192.168.1.42%3A48720"))
    }

    func testPairingURLRejectsMissingFields() {
        XCTAssertNil(CompanionPairingBuilder.pairingURL(
            lanIP: "", hostPort: 48765, roomId: "r", pairingId: "p", token: "t", signalingPort: 48720
        ))
        XCTAssertNil(CompanionPairingBuilder.pairingURL(
            lanIP: "192.168.1.2", hostPort: 48765, roomId: "", pairingId: "p", token: "t", signalingPort: 48720
        ))
    }

    func testGuestScopesDefaultsToViewOnly() {
        XCTAssertEqual(CompanionPairingBuilder.guestScopes(allowApprove: false, allowInput: false), ["view"])
        XCTAssertEqual(CompanionPairingBuilder.guestScopes(allowApprove: true, allowInput: false), ["view", "approve"])
        XCTAssertEqual(CompanionPairingBuilder.guestScopes(allowApprove: true, allowInput: true), ["view", "approve", "inject"])
    }

    func testQRCodeImageGeneration() {
        let img = CompanionPairingBuilder.qrCodeImage(from: "http://192.168.1.42:48765/#room=r1&token=t1", scale: 6)
        XCTAssertNotNil(img)
        XCTAssertGreaterThan(img?.size.width ?? 0, 100)
        XCTAssertEqual(img?.size.width, img?.size.height)
    }

    func testAvailablePortReturnsValidPort() {
        let port = CompanionPairingBuilder.availablePort(preferred: 0)
        XCTAssertNotNil(port)
        XCTAssertGreaterThan(port ?? 0, 0)
    }

    func testLocateCompanionRootFromNestedBundle() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xi-root-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("companion-48h/signaling"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("companion-48h/pwa"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: tmp.appendingPathComponent("companion-48h/signaling/server.mjs").path, contents: Data())
        FileManager.default.createFile(atPath: tmp.appendingPathComponent("companion-48h/pwa/index.html").path, contents: Data())

        let fakeApp = tmp.appendingPathComponent(".build/debug/X Island.app")
        let found = CompanionPairingBuilder.locateCompanionRoot(
            overridePath: nil,
            bundleURL: fakeApp,
            resourceURL: nil,
            currentDirectoryURL: fakeApp
        )
        XCTAssertEqual(found?.standardizedFileURL, tmp.appendingPathComponent("companion-48h").standardizedFileURL)
    }

    func testApprovalAdapterRuntimeConfigureAndClear() {
        let adapter = CompanionApprovalAdapter(environment: [:], pollIntervalNanoseconds: 1_000_000)
        XCTAssertFalse(adapter.isEnabled)
        adapter.configure(url: URL(string: "http://127.0.0.1:48765")!, token: "mem-token")
        XCTAssertTrue(adapter.isEnabled)
        adapter.clearConfiguration()
        XCTAssertFalse(adapter.isEnabled)
    }
}
