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

    func testRankAndFilterInterfacesPrefersPhysicalOverVirtualAndFakeIP() {
        let ranked = CompanionPairingBuilder.rankAndFilterInterfaces([
            (name: "lo0", ip: "127.0.0.1"),
            (name: "lo0", ip: "172.30.244.14"),
            (name: "bridge100", ip: "10.211.55.2"),
            (name: "bridge101", ip: "10.37.129.2"),
            (name: "utun4", ip: "198.18.0.1"),
            (name: "utun9", ip: "10.8.0.2"),
            (name: "utun6", ip: "100.104.203.96"),
            (name: "en7", ip: "10.202.4.30"),
            (name: "awdl0", ip: "169.254.1.2"),
        ])
        XCTAssertEqual(ranked.map(\.name), ["en7", "utun6"])
        XCTAssertEqual(ranked[0].kind, .secondaryEthernet)
        XCTAssertEqual(ranked[1].kind, .tailscale)

        let withEn0 = CompanionPairingBuilder.rankAndFilterInterfaces([
            (name: "en7", ip: "10.202.4.30"),
            (name: "en1", ip: "192.168.1.9"),
            (name: "en0", ip: "192.168.1.5"),
        ])
        XCTAssertEqual(withEn0.map(\.name), ["en0", "en1", "en7"])
    }

    func testFakeAndTailscaleIPv4Classifiers() {
        XCTAssertTrue(CompanionPairingBuilder.isFakeIPv4("198.18.0.1"))
        XCTAssertTrue(CompanionPairingBuilder.isFakeIPv4("198.19.255.254"))
        XCTAssertFalse(CompanionPairingBuilder.isFakeIPv4("198.20.0.1"))
        XCTAssertTrue(CompanionPairingBuilder.isTailscaleIPv4("100.64.0.1"))
        XCTAssertTrue(CompanionPairingBuilder.isTailscaleIPv4("100.104.203.96"))
        XCTAssertTrue(CompanionPairingBuilder.isTailscaleIPv4("100.127.255.255"))
        XCTAssertFalse(CompanionPairingBuilder.isTailscaleIPv4("100.63.0.1"))
        XCTAssertFalse(CompanionPairingBuilder.isTailscaleIPv4("100.128.0.1"))
    }

    func testCompareSemverAndNVMResolution() throws {
        XCTAssertEqual(CompanionPairingBuilder.compareSemver("v22.18.0", "v20.11.1"), .orderedDescending)
        XCTAssertEqual(CompanionPairingBuilder.compareSemver("v18.9.0", "v18.19.0"), .orderedAscending)
        XCTAssertEqual(CompanionPairingBuilder.compareSemver("v20.10", "20.10.0"), .orderedSame)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xi-node-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        for ver in ["v18.19.0", "v22.12.0", "v20.18.1"] {
            let binDir = tmp.appendingPathComponent(".nvm/versions/node/\(ver)/bin")
            try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
            let node = binDir.appendingPathComponent("node")
            FileManager.default.createFile(atPath: node.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }
        let resolved = CompanionPairingBuilder.resolveNodeExecutable(
            environment: [:],
            homeDirectory: tmp,
            systemCandidates: []
        )
        XCTAssertTrue(resolved?.path.hasSuffix(".nvm/versions/node/v22.12.0/bin/node") == true)

        // Volta 应优先于 nvm 旧版本扫描。
        let voltaDir = tmp.appendingPathComponent(".volta/bin")
        try FileManager.default.createDirectory(at: voltaDir, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: voltaDir.appendingPathComponent("node").path,
            contents: Data("#!/bin/sh\n".utf8),
            attributes: [.posixPermissions: 0o755]
        )
        let voltaResolved = CompanionPairingBuilder.resolveNodeExecutable(
            environment: [:],
            homeDirectory: tmp,
            systemCandidates: []
        )
        XCTAssertTrue(voltaResolved?.path.hasSuffix(".volta/bin/node") == true)

        // 真实本机检测结果不应包含 Fake-IP 或虚拟网桥。
        let liveInterfaces = CompanionPairingBuilder.detectLANInterfaces()
        XCTAssertFalse(liveInterfaces.contains { $0.name.hasPrefix("bridge") || CompanionPairingBuilder.isFakeIPv4($0.ip) })
    }

    func testParsePairedDevicesAndPairingStatus() {
        let json = """
        {
          "hostFingerprintShort": "abcdef0123456789",
          "devices": [
            {
              "pairingId": "p1",
              "name": "iPhone 16 Pro",
              "fingerprintShort": "1122334455667788",
              "guestScopes": ["view", "approve"],
              "status": "redeemed",
              "isCurrent": true,
              "lastSeenAt": "2026-12-31T00:00:00Z"
            },
            {
              "pairingId": "p2",
              "name": "",
              "fingerprintShort": "9988776655443322",
              "guestScopes": ["view"],
              "status": "revoked",
              "isCurrent": false
            }
          ]
        }
        """.data(using: .utf8)!
        let devices = CompanionPairingBuilder.parsePairedDevices(data: json)
        XCTAssertEqual(devices?.count, 2)
        XCTAssertEqual(devices?[0].displayName, "iPhone 16 Pro")
        XCTAssertEqual(devices?[0].scopeSummary, "查看 / 审批")
        XCTAssertTrue(devices?[0].isActive == true)
        XCTAssertEqual(devices?[1].displayName, "手机设备")
        XCTAssertFalse(devices?[1].isActive == true)

        let statusJSON = #"{"status":"redeemed","pairingId":"p1"}"#.data(using: .utf8)!
        XCTAssertEqual(CompanionPairingBuilder.parsePairingStatus(data: statusJSON), "redeemed")
        XCTAssertNil(CompanionPairingBuilder.parsePairingStatus(data: Data("bad".utf8)))
    }
}
