import Foundation
import XCTest
@testable import XIsland

final class EditionHookFilesTests: XCTestCase {
    private func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("editions-\(UUID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: home) }
        return home
    }

    private func discovery(home: URL, apps: Set<String> = [], commands: Set<String> = [],
                           override: String? = nil) -> IntegrationSetupDiscovery.Environment {
        .init(homeDirectory: home, path: "/fixture/bin",
              applicationURL: { apps.contains($0) ? home.appendingPathComponent($0 + ".app") : nil },
              isExecutable: { commands.contains($0.lastPathComponent) }, extensionIDs: [],
              hasConfiguration: { _ in false }, qoderCNDirectory: override)
    }

    func testSingleEditionNeverWritesTheOtherEdition() throws {
        for (agent, name, expected, excluded) in [
            (AgentType.trae, "com.trae.app", ".trae/hooks.json", ".trae-cn/hooks.json"),
            (.trae, "cn.trae.app", ".trae-cn/hooks.json", ".trae/hooks.json"),
            (.qoder, "qodercn", ".qoder-cn/settings.json", ".qoder/settings.json"),
            (.qoder, "qodercli", ".qoder/settings.json", ".qoder-cn/settings.json")
        ] {
            let home = try temporaryHome()
            let environment = discovery(home: home, apps: [name], commands: [name])
            let entry = try XCTUnwrap(IntegrationSetupDiscovery.scan(environment: environment).first { $0.agent == agent })
            XCTAssertTrue(entry.canAutoConfigure)
            XCTAssertFalse(entry.configured)
            let files = try XCTUnwrap(entry.editionHooks)
            XCTAssertEqual(files.urls, [home.appendingPathComponent(expected)])
            XCTAssertEqual(files.fingerprintSuffix.isEmpty, name == "cn.trae.app" || name == "qodercli")
            try files.update(.automatic, bridgePath: home.appendingPathComponent(".xisland/bin/di-bridge").path)
            let refreshed = IntegrationSetupDiscovery.scan(environment: environment).first { $0.agent == agent }
            XCTAssertEqual(refreshed?.configured, true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(excluded).path))
        }
    }

    func testDualEditionsProtectThirdPartyEntriesAndUserPruningUntilManualRetry() throws {
        let home = try temporaryHome()
        let bridge = home.appendingPathComponent(".xisland/bin/di-bridge").path
        for files in [EditionHookFiles.trae(home: home, cn: true, international: true),
                      .qoder(home: home, cn: true, international: true, cnDirectory: nil)] {
            XCTAssertEqual(files.urls.count, 2)
            let first = files.urls[0]
            let second = files.urls[1]
            try files.update(.repair, bridgePath: bridge)
            XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
            let other: [String: Any] = ["hooks": [["type": "command", "command": "third-party"]]]
            try HookConfigurationFile.update(at: first) { _ in ["theme": "light", "hooks": ["PreToolUse": [other]]] }
            try files.update(.automatic, bridgePath: bridge)
            XCTAssertTrue(files.isConfigured(bridgePath: bridge))
            let stable = try Data(contentsOf: first)
            try files.update(.prepare, bridgePath: bridge)
            XCTAssertEqual(try Data(contentsOf: first), stable)
            try HookConfigurationFile.update(at: second) { original in
                var config = original
                var hooks = try XCTUnwrap(config["hooks"] as? [String: Any])
                hooks.removeValue(forKey: "PreToolUse")
                config["hooks"] = hooks
                return config
            }
            let pruned = try Data(contentsOf: second)
            for operation in [EditionHookFiles.Operation.repair, .automatic] {
                try files.update(operation, bridgePath: bridge)
                XCTAssertEqual(try Data(contentsOf: second), pruned)
                XCTAssertEqual(files.firstUnconfigured(bridgePath: bridge), second)
            }
            try files.update(.prepare, bridgePath: bridge)
            XCTAssertTrue(files.isConfigured(bridgePath: bridge))
            try files.update(.remove, bridgePath: bridge)
            let config = try HookConfigurationFile.read(at: first)
            XCTAssertEqual(config["theme"] as? String, "light")
            let hooks = try XCTUnwrap(config["hooks"] as? [String: Any])
            XCTAssertTrue(NSDictionary(dictionary: hooks).isEqual(to: ["PreToolUse": [other]]))
            XCTAssertEqual((try HookConfigurationFile.read(at: second)["hooks"] as? NSDictionary)?.count, 0)
            try FileManager.default.removeItem(at: second)
            try files.update(.remove, bridgePath: bridge)
            XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        }
    }

    func testBrokenFileIsNotOverwrittenAndDoesNotPreventOtherEditionFromPreparing() throws {
        let home = try temporaryHome()
        let files = EditionHookFiles.trae(home: home, cn: true, international: true)
        let broken = files.urls[0]
        try FileManager.default.createDirectory(at: broken.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("{invalid".utf8)
        try original.write(to: broken)
        XCTAssertThrowsError(try files.update(.automatic, bridgePath: "/test/di-bridge"))
        XCTAssertEqual(try Data(contentsOf: broken), original)
        XCTAssertEqual(files.firstUnconfigured(bridgePath: "/test/di-bridge"), broken)
        let international = EditionHookFiles.trae(home: home, cn: false, international: true)
        XCTAssertTrue(international.isConfigured(bridgePath: "/test/di-bridge"))
    }

    func testQoderCNProfileIsPartOfFingerprintAndInvalidOverridesNeverFallBack() throws {
        let home = try temporaryHome()
        func detect(_ path: String?) throws -> IntegrationSetupDiscoveryEntry {
            let environment = discovery(home: home, commands: ["qodercn", "qoder"], override: path)
            return try XCTUnwrap(IntegrationSetupDiscovery.scan(environment: environment).first { $0.agent == .qoder })
        }
        let custom = home.appendingPathComponent("配置 CN")
        let entry = try detect(custom.path)
        let files = try XCTUnwrap(entry.editionHooks)
        XCTAssertEqual(files.urls, [home.appendingPathComponent(".qoder/settings.json"), custom.appendingPathComponent("settings.json")])
        XCTAssertNotEqual(entry.fingerprint, try detect(nil).fingerprint)
        let sharedDirectory = home.appendingPathComponent(".qoder").path
        let shared = try detect(sharedDirectory)
        XCTAssertEqual(shared.editionHooks?.urls.count, 1)
        XCTAssertEqual(shared.editionHooks?.hasBothEditions, true)
        let cnOnly = try XCTUnwrap(IntegrationSetupDiscovery.scan(environment:
            discovery(home: home, commands: ["qodercn"], override: sharedDirectory)).first { $0.agent == .qoder })
        let internationalOnly = try XCTUnwrap(IntegrationSetupDiscovery.scan(environment:
            discovery(home: home, commands: ["qoder"])).first { $0.agent == .qoder })
        XCTAssertEqual(Set([cnOnly.fingerprint, internationalOnly.fingerprint, shared.fingerprint]).count, 3)
        for invalid in ["../shared", "~/.settings", "/", "/tmp/\nunsafe"] {
            let invalidEntry = try detect(invalid)
            XCTAssertFalse(invalidEntry.canAutoConfigure)
            XCTAssertFalse(invalidEntry.configured)
            XCTAssertTrue(invalidEntry.detail?.contains("QODERCN_CONFIG_DIR") == true)
        }
        try files.update(.automatic, bridgePath: home.appendingPathComponent(".xisland/bin/di-bridge").path)
        XCTAssertTrue(try detect(custom.path).configured)
        XCTAssertFalse(try detect(nil).configured)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".qoder-cn").path))
    }

    @MainActor
    func testBatchUsesSameDiscoveredTargetsAndNeverPromotesFileEvidenceToConnected() async throws {
        let home = try temporaryHome()
        let bridge = home.appendingPathComponent(".xisland/bin/di-bridge").path
        let fixture = discovery(home: home, apps: ["cn.trae.app", "com.trae.app"],
                                commands: ["qodercn", "qodercli", "hermes"])
        let suite = "xisland.editions.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var scans = 0
        var writes: [AgentType] = []
        var environment = IntegrationSetupManager.Environment.isolated
        environment.scan = {
            scans += 1
            return IntegrationSetupDiscovery.scan(environment: fixture)
        }
        environment.isEnabled = { _ in true }
        environment.configure = { entry, userInitiated in
            writes.append(entry.agent)
            do {
                let files = try XCTUnwrap(entry.editionHooks)
                XCTAssertEqual(files.urls.count, 2)
                try files.update(userInitiated ? .prepare : .automatic, bridgePath: bridge)
            } catch { XCTFail("写入隔离文件失败 \(error)") }
        }
        environment.configurationDiagnostic = { entry in
            entry.editionHooks?.firstUnconfigured(bridgePath: bridge)?.lastPathComponent
        }
        environment.prepareArtifact = { _ in home }
        let manager = IntegrationSetupManager(defaults: defaults, environment: environment)
        func phase(_ agent: AgentType) -> IntegrationSetupPhase? {
            manager.rows.first { $0.agent == agent }?.phase
        }
        await manager.prepareAll()
        XCTAssertEqual(scans, 2)
        XCTAssertEqual(writes, [.trae, .qoder])
        XCTAssertEqual(phase(.trae), .waitingForActivity)
        XCTAssertEqual(phase(.qoder), .waitingForActivity)
        XCTAssertEqual(phase(.hermes), .needsSetup)
        for agent in [AgentType.trae, .qoder, .hermes] {
            manager.recordActivity(from: agent)
            XCTAssertEqual(phase(agent), .connected)
        }
        await manager.prepareAll()
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(scans, 3)
        let url = home.appendingPathComponent(".trae/hooks.json")
        try HookConfigurationFile.update(at: url) { original in
            var config = original
            var hooks = try XCTUnwrap(config["hooks"] as? [String: Any])
            hooks.removeValue(forKey: "Stop")
            config["hooks"] = hooks
            return config
        }
        await manager.refresh(prepareAutomatically: true)
        XCTAssertEqual(phase(.trae), .checkFailed)
        XCTAssertEqual(phase(.qoder), .connected)
        await manager.prepareAll()
        XCTAssertEqual(phase(.trae), .checkFailed, "批量重试也应保留用户精简的条目")
        await manager.configure(.trae)
        XCTAssertNotEqual(phase(.trae), .checkFailed)
        XCTAssertEqual(writes, [.trae, .qoder, .trae, .trae, .trae])
    }
}
