import DIShared
import XCTest
@testable import XIsland

final class IntegrationHealthTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var bridge: String { home.appendingPathComponent(".xisland/bin/di-bridge").path }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    private func write(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    private func entry(_ agent: AgentType, files: EditionHookFiles? = nil) -> IntegrationSetupDiscoveryEntry {
        .init(agent: agent, installed: true, configured: false, fingerprint: "test",
              appURL: nil, codexBinary: nil, detail: nil, canAutoConfigure: true, editionHooks: files)
    }

    func testPreviewUsesTheInstalledWritersAndNeverCreatesOrUpdatesFiles() throws {
        let agents = AgentType.allCases.filter { NativeHookProfile.profile(for: $0) != nil }
            + [.cursor, .trae, .codeBuddy, .copilotCli, .antigravity, .windsurf, .devin]
        for agent in agents {
            let file = home.appendingPathComponent(agent.rawValue + ".json")
            guard case .preview(let before, let after, let kept) =
                    IntegrationHealthCheck.preview(agent, file: file, bridge: bridge) else {
                XCTFail("missing preview for \(agent)")
                continue
            }
            XCTAssertEqual(before, 0)
            XCTAssertGreaterThan(after, 0)
            XCTAssertEqual(kept, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
        let file = home.appendingPathComponent(".cursor/hooks.json")
        let config: [String: Any] = ["hooks": ["stop": [["command": "private-task"]]],
                                     "mcpServers": ["local": ["command": "other-private-task"]]]
        let old = try CursorHookConfiguration.merging(into: config, bridgePath: "/old/di-bridge")
        try write(old, to: file)
        let content = try Data(contentsOf: file)
        let count = CursorHookConfiguration.events.count
        XCTAssertEqual(IntegrationHealthCheck.preview(.cursor, file: file, bridge: bridge),
                       .preview(before: count, after: count, retained: 1))
        XCTAssertEqual(IntegrationHealthCheck.preview(.cursor, file: file, bridge: "/old/di-bridge"), .verified(count))
        XCTAssertEqual(try Data(contentsOf: file), content)
        try Data("{".utf8).write(to: file)
        XCTAssertEqual(IntegrationHealthCheck.preview(.cursor, file: file, bridge: bridge), .unavailable)
        XCTAssertEqual(try Data(contentsOf: file), Data("{".utf8))
    }

    func testSeparateEditionsAndProfileOverridesHonorDisabledClients() throws {
        let files = EditionHookFiles.trae(home: home, cn: true, international: true)
        try write(TraeHookConfiguration.merging(into: [:], bridgePath: bridge), to: files.urls[0])
        let custom = home.appendingPathComponent("Custom Profile")
        let codex = try XCTUnwrap(NativeHookProfile.profile(for: .codex))
        try write(codex.merging(into: [:], bridgePath: bridge), to: custom.appendingPathComponent("hooks.json"))
        let records = IntegrationHealthCheck.scan(
            [entry(.trae, files: files), entry(.codex), entry(.cursor), entry(.copilotCli)],
            home: home, environment: ["CODEX_HOME": custom.path, "COPILOT_HOME": "invalid-relative"],
            phases: [.cursor: .disabled, .codex: .needsAuthorization])
        XCTAssertEqual(records.first { $0.title == "TRAE CN" }?.issue, .verified(6))
        XCTAssertEqual(records.first { $0.title == "TRAE Global" }?.issue, .preview(before: 0, after: 6, retained: 0))
        XCTAssertFalse(records.contains { $0.agent == .cursor })
        XCTAssertTrue(records.contains { $0.agent == .codex && $0.issue == .verified(codex.bindings.count) })
        XCTAssertTrue(records.contains { $0.agent == .codex && $0.issue == .awaitingAuthorization })
        XCTAssertTrue(records.contains { $0.agent == .copilotCli && $0.issue == .unavailable })
        XCTAssertEqual(Set(records.map(\.id)).count, records.count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.urls[1].path))
        let shared = EditionHookFiles.qoder(home: home, cn: true, international: true,
                                            cnDirectory: home.appendingPathComponent(".qoder").path)
        XCTAssertEqual(shared.editionName(for: shared.urls[0]), "Qoder CN / Global")
    }

    func testFailedTrustCheckSurvivesAnOtherwiseValidProfile() throws {
        let profile = try XCTUnwrap(NativeHookProfile.profile(for: .codex))
        try write(profile.merging(into: [:], bridgePath: bridge), to: home.appendingPathComponent(".codex/hooks.json"))
        let items = IntegrationHealthCheck.scan([entry(.codex)], home: home, environment: [:],
                                                phases: [.codex: .checkFailed])
        XCTAssertTrue(items.contains { $0.agent == .codex && $0.issue == .verified(12) })
        XCTAssertTrue(items.contains { $0.agent == .codex && $0.issue.needsAttention })
    }

    func testMissingMapDoesNotTurnValidHooksIntoARepairPreview() throws {
        let profile = try XCTUnwrap(NativeHookProfile.profile(for: .claudeCode))
        try write(profile.merging(into: [:], bridgePath: bridge), to: home.appendingPathComponent(".claude/settings.json"))
        let source = IntegrationSetupDiscoveryEntry(agent: .claudeCode, installed: true, configured: false,
            fingerprint: "map", appURL: nil, codexBinary: nil, detail: nil, canAutoConfigure: true, mcpRequired: true)
        try FileManager.default.createDirectory(atPath: bridge, withIntermediateDirectories: true)
        let items = IntegrationHealthCheck.scan([source], home: home, environment: [:], phases: [:])
        XCTAssertTrue(items.contains { $0.issue == .bridgeMissing })
        XCTAssertTrue(items.contains { $0.issue == .verified(profile.bindings.count) })
        XCTAssertTrue(items.contains { $0.issue == .missingMap && $0.issue.needsAttention })
    }

    func testWorkBuddyIgnoresInactiveCopiesAndRespectsPluginRoot() throws {
        let settings = home.appendingPathComponent(".workbuddy/settings.json")
        let plugins = home.appendingPathComponent(".workbuddy/plugins")
        let index = plugins.appendingPathComponent("installed_plugins.json")
        let observer = "xisland-workbuddy-observer@local"
        let other = "xisland-workbuddy-active@private-marketplace"
        let current = plugins.appendingPathComponent("current"), previous = plugins.appendingPathComponent("old")
        let normal = try XCTUnwrap(WorkBuddyPluginConfiguration.files(bridgePath: bridge)["hooks/hooks.json"])
        let url = current.appendingPathComponent("hooks/hooks.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try normal.write(to: url)
        let command = "DI_SOCKET_PATH=\(home.path)/.old/di.sock \(bridge) --agent workbuddy --hook Stop"
        try write(["hooks": ["Stop": [["hooks": [["command": command]]]]]], to: previous.appendingPathComponent("hooks/hooks.json"))
        try write(["plugins": [observer: [["installPath": current.path]], other: [["installPath": previous.path]]]], to: index)
        try write(["enabledPlugins": [observer: true, other: false]], to: settings)
        XCTAssertEqual(IntegrationHealthCheck.workBuddy(in: home), .plugin(enabled: 1, stale: 0, redirected: 0))
        try write(["enabledPlugins": [observer: true, other: true]], to: settings)
        let content = try Data(contentsOf: settings)
        let issue = IntegrationHealthCheck.workBuddy(in: home)
        XCTAssertEqual(issue, .plugin(enabled: 2, stale: 1, redirected: 1, variant: "xisland-workbuddy-active"))
        XCTAssertTrue(issue.needsAttention)
        XCTAssertEqual(try Data(contentsOf: settings), content)
        XCTAssertEqual(try Data(contentsOf: url), normal)
        try write(["plugins": [observer: [["installPath": home.path]], other: [["installPath": previous.path]]]], to: index)
        XCTAssertEqual(IntegrationHealthCheck.workBuddy(in: home), .unavailable)
    }
}
