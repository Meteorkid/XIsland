import XCTest
import os
@testable import XIsland

@MainActor
final class IntegrationSetupDiscoveryTests: XCTestCase {
    func testAlternateHookHomeInvalidatesPreviousActivityAndBadOverridesBlockPreparation() throws {
        for (agent, key, cli) in [(AgentType.codex, "CODEX_HOME", "codex"),
                                  (.claudeCode, "CLAUDE_CONFIG_DIR", "claude"), (.pi, "PI_CODING_AGENT_DIR", "pi")] {
            var env = environment(executablePaths: ["/fixture/bin/" + cli], configured: { _ in true })
            func snapshot(_ env: IntegrationSetupDiscovery.Environment) throws -> IntegrationSetupDiscoveryEntry {
                try XCTUnwrap(IntegrationSetupDiscovery.scan(environment: env).first { $0.agent == agent })
            }
            let standard = try snapshot(env)
            XCTAssertTrue(standard.configured)
            env.configDirectories[key] = "/fixture/alternate"
            let custom = try snapshot(env)
            XCTAssertTrue(custom.configured)
            XCTAssertNotEqual(standard.fingerprint, custom.fingerprint)
            env.configDirectories[key] = "relative"
            let invalid = try snapshot(env)
            XCTAssertFalse(invalid.canAutoConfigure)
            XCTAssertFalse(invalid.configured)
            XCTAssertTrue(invalid.detail?.contains(key) == true)
        }
    }

    func testScansEverySupportedAgentButDoesNotInventInstallations() {
        let configurationReads = OSAllocatedUnfairLock(initialState: 0)
        let entries = IntegrationSetupDiscovery.scan(environment: environment(configured: { _ in
            configurationReads.withLock { $0 += 1 }
            return true
        }))
        XCTAssertEqual(Set(entries.map(\.agent)), Set(AgentType.allCases.filter(\.isSupported)))
        XCTAssertTrue(entries.contains { $0.agent == .hermes && !$0.installed })
        XCTAssertFalse(entries.contains { $0.installed || $0.configured || $0.canAutoConfigure })
        XCTAssertEqual(configurationReads.withLock { $0 }, 0)
    }

    func testOldConfigurationDirectoriesDoNotProveInstallation() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for directory in [".codex", ".claude", ".kimi", ".qwen", ".trae-cn", ".kiro", ".codebuddy"] {
            let url = home.appendingPathComponent(directory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: url.appendingPathComponent("settings.json"))
        }
        XCTAssertFalse(IntegrationSetupDiscovery.scan(environment: environment(home: home)).contains(where: \.installed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".xisland").path))
    }

    func testDiscoversStandardLocalBinaryWithoutExecutingIt() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let binary = home.appendingPathComponent(".local/bin/claude")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sentinel = home.appendingPathComponent("executed")
        try "#!/bin/sh\ntouch '\(sentinel.path)'\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let entry = try find(.claudeCode, in: environment(home: home, executablePaths: [binary.path]))
        XCTAssertTrue(entry.installed)
        XCTAssertTrue(entry.canAutoConfigure)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sentinel.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".xisland").path))
    }

    func testIgnoresRelativePathDirectories() throws {
        let entry = try find(.claudeCode, in: environment(path: ".:bin", executablePaths: ["bin/claude", "./claude"]))
        XCTAssertFalse(entry.installed)
    }

    func testOverlappingSearchDirectoriesAreCheckedOncePerBinary() {
        let probe = expectation(description: "PATH 和内置查找路径重复时只查一次")
        probe.assertForOverFulfill = true
        let fixture = IntegrationSetupDiscovery.Environment(homeDirectory: URL(fileURLWithPath: "/fixture/home"),
            path: "/opt/homebrew/bin:/opt/homebrew/bin/:/opt/homebrew/bin", applicationURL: { _ in nil },
            isExecutable: { url in
                if url.path == "/opt/homebrew/bin/hermes" { probe.fulfill() }
                return false
            }, extensionIDs: [], hasConfiguration: { _ in false })
        _ = IntegrationSetupDiscovery.scan(environment: fixture)
        wait(for: [probe], timeout: 1)
    }

    func testCodexPrefersDesktopCoreOverPathBinary() throws {
        let app = URL(fileURLWithPath: "/Applications/ChatGPT.app")
        let embedded = app.appendingPathComponent("Contents/Resources/codex-cli/bin/codex")
        let entry = try find(.codex, in: environment(applications: ["com.openai.codex": app],
            executablePaths: [embedded.path, "/opt/homebrew/bin/codex"]))
        XCTAssertTrue(entry.installed)
        XCTAssertEqual(entry.appURL, app)
        XCTAssertEqual(entry.codexBinary, embedded)
    }

    func testCodexCanUseStandaloneBinary() throws {
        let entry = try find(.codex, in: environment(executablePaths: ["/fixture/bin/codex"]))
        XCTAssertTrue(entry.installed)
        XCTAssertNil(entry.appURL)
        XCTAssertEqual(entry.codexBinary?.path, "/fixture/bin/codex")
    }

    func testTraeUsesTheInstalledEditionAndLeavesSoloManual() throws {
        for id in ["com.trae.app", "cn.trae.solo.app", "cn.trae.app"] {
            let entry = try find(.trae, in: environment(applications: [id: URL(fileURLWithPath: "/Applications/Trae.app")]))
            XCTAssertTrue(entry.installed)
            XCTAssertEqual(entry.canAutoConfigure, id != "cn.trae.solo.app")
        }
    }

    func testHermesIsDiscoveredByItsExecutableAndRequiresNativeEnablement() throws {
        let entry = try find(.hermes, in: environment(executablePaths: ["/fixture/bin/hermes"]))
        XCTAssertTrue(entry.installed)
        XCTAssertFalse(entry.canAutoConfigure)
        XCTAssertFalse(entry.configured)
        XCTAssertTrue(IntegrationSetupArtifacts.supportsPreparation(for: .hermes))
    }

    func testQoderCNExecutableIsRecognized() throws {
        let entry = try find(.qoder, in: environment(executablePaths: ["/fixture/bin/qodercn"]))
        XCTAssertTrue(entry.installed)
        XCTAssertTrue(entry.canAutoConfigure)
    }

    func testDoubaoWorkIsDetectedButNeverAutoConfigured() throws {
        let bundle = try find(.doubaoWork, in: environment(applications: [
            "com.bot.pc.doubao": URL(fileURLWithPath: "/Applications/Doubao.app")
        ]))
        XCTAssertTrue(bundle.installed)
        XCTAssertFalse(bundle.canAutoConfigure)

        // 独立端 /Applications/DoubaoWork.app 未公布 bundle id，按应用名识别。
        let standalone = try find(.doubaoWork, in: environment(
            namedApplications: ["DoubaoWork": URL(fileURLWithPath: "/Applications/DoubaoWork.app")]
        ))
        XCTAssertTrue(standalone.installed)
        XCTAssertFalse(standalone.canAutoConfigure)
    }

    func testManualIntegrationsNeedRealInstallationEvidence() throws {
        let environment = environment(applications: ["com.tencent.workbuddy.mac": URL(fileURLWithPath: "/Applications/WorkBuddy.app")],
                                      executablePaths: ["/fixture/bin/kiro-cli"])
        for agent in [AgentType.workBuddy, .kiro] {
            let entry = try find(agent, in: environment)
            XCTAssertTrue(entry.installed)
            XCTAssertFalse(entry.canAutoConfigure)
        }
        XCTAssertFalse(try find(.glm, in: environment).installed)
    }

    func testChangingTraeEditionInvalidatesPreviouslyObservedConfiguration() throws {
        let cn = try find(.trae, in: environment(applications: ["cn.trae.app": URL(fileURLWithPath: "/Applications/Trae CN.app")], configured: { _ in true }))
        let international = try find(.trae, in: environment(applications: ["com.trae.app": URL(fileURLWithPath: "/Applications/Trae.app")], configured: { _ in true }))
        XCTAssertNotEqual(cn.fingerprint, international.fingerprint)
        XCTAssertTrue(international.canAutoConfigure)
    }

    func testRetiredSourcesAreNotOfferedEvenWhenTheirBinariesExist() throws {
        let environment = environment(executablePaths: ["/fixture/bin/cn", "/fixture/bin/qchat"])
        let offered = Set(IntegrationSetupDiscovery.scan(environment: environment).map(\.agent))
        for agent in [AgentType.continue, .amazonQ, .windsurf, .rooCode] {
            XCTAssertFalse(offered.contains(agent), "\(agent.rawValue) 已停用，不应出现在接入列表")
            XCTAssertNotNil(agent.successor, "\(agent.rawValue) 应指向继任入口")
        }
        XCTAssertEqual(AgentType(rawValue: "continue"), .continue)
        XCTAssertEqual(AgentType(rawValue: "amazon_q"), .amazonQ)
    }

    func testVSCodeNeedsCopilotExtensionAndProvidesHostForExtensions() throws {
        let app = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        XCTAssertFalse(try find(.copilot, in: environment(applications: ["com.microsoft.VSCode": app])).installed)
        let environment = environment(applications: ["com.microsoft.VSCode": app],
                                      extensions: ["GitHub.copilot-chat", "saoudrizwan.claude-dev"])
        for agent in [AgentType.copilot, .cline] {
            let entry = try find(agent, in: environment)
            XCTAssertTrue(entry.installed)
            XCTAssertTrue(entry.canAutoConfigure)
            XCTAssertEqual(entry.appURL, app)
        }
    }

    func testBundledCopilotNeedsAGenuineManifestAndDoesNotInstallLegacyHooks() throws {
        let home = try temporaryHome()
        let stable = home.appendingPathComponent("Visual Studio Code.app")
        let insiders = home.appendingPathComponent("Visual Studio Code - Insiders.app")
        let manifest = insiders.appendingPathComponent("Contents/Resources/app/extensions/copilot/package.json")
        try FileManager.default.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        var scan = environment(home: home, applications: [
            "com.microsoft.VSCode": stable, "com.microsoft.VSCodeInsiders": insiders
        ], extensions: nil)
        XCTAssertFalse(try find(.copilot, in: scan).installed)
        try Data(#"{"publisher":"other","name":"copilot-chat"}"#.utf8).write(to: manifest)
        XCTAssertFalse(try find(.copilot, in: scan).installed)
        try Data(#"{"publisher":"GitHub","name":"copilot-chat"}"#.utf8).write(to: manifest)
        let bundled = try find(.copilot, in: scan)
        XCTAssertTrue(bundled.installed)
        XCTAssertEqual(bundled.appURL, insiders)
        XCTAssertFalse(bundled.canAutoConfigure)
        XCTAssertFalse(bundled.configured)
        XCTAssertFalse(IntegrationSetupDiscovery.automaticAgents(in: [bundled]).contains(.copilot))
        scan.hasCopilotConfiguration = { $0 == [.insiders] }
        XCTAssertTrue(try find(.copilot, in: scan).configured)
        let modern = try find(.copilotCli, in: scan)
        XCTAssertTrue(modern.installed)
        XCTAssertTrue(modern.canAutoConfigure)
        XCTAssertEqual(modern.appURL, insiders)
        XCTAssertFalse(modern.configured)
    }

    func testVSCodeLauncherAloneDoesNotProveACopilotCLIInstallation() throws {
        let home = try temporaryHome()
        let shim = home.appendingPathComponent("Code.app/Contents/Resources/app/bin/copilot-shim/copilot")
        let alias = home.appendingPathComponent(".local/bin/copilot")
        for file in [shim, alias] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data().write(to: shim)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: shim)
        let alone = environment(home: home, path: shim.deletingLastPathComponent().path, executablePaths: [shim.path, alias.path])
        XCTAssertFalse(try find(.copilotCli, in: alone).installed)
        let other = environment(home: home, path: shim.deletingLastPathComponent().path + ":/fixture/bin",
                                executablePaths: [shim.path, alias.path, "/fixture/bin/copilot"])
        XCTAssertTrue(try find(.copilotCli, in: other).installed)
    }

    func testCopilotSharedRuntimeHasOneRegistrationWhenCLIAndBuiltInExtensionCoexist() throws {
        let home = try temporaryHome()
        let host = home.appendingPathComponent("VSCode.app")
        let manifest = host.appendingPathComponent("Contents/Resources/app/extensions/copilot/package.json")
        try FileManager.default.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"name":"copilot-chat","publisher":"GitHub"}"#.utf8).write(to: manifest)
        var scan = environment(home: home, applications: ["com.microsoft.VSCode":host],
            executablePaths: ["/fixture/bin/copilot"], extensions: nil, configured: { $0 == .copilotCli })
        let snapshot = IntegrationSetupDiscovery.scan(environment: scan)
        XCTAssertEqual(snapshot.filter { $0.installed && $0.canAutoConfigure }.map(\.agent), [.copilotCli])
        let standard = try find(.copilotCli, in: scan)
        scan.configDirectories["COPILOT_HOME"] = "/tmp/profile-a"
        XCTAssertNotEqual(try find(.copilotCli, in: scan).fingerprint, standard.fingerprint)
        scan.configDirectories["COPILOT_HOME"] = "relative"
        XCTAssertFalse(try find(.copilotCli, in: scan).canAutoConfigure)
        XCTAssertFalse(try find(.copilotCli, in: scan).configured)
    }

    func testChangingVSCodeEditionRequiresFreshCopilotActivity() throws {
        let home = try temporaryHome()
        let stable = home.appendingPathComponent("stable.app")
        let insiders = home.appendingPathComponent("insiders.app")
        let manifest = home.appendingPathComponent(".vscode/extensions/copilot/package.json")
        try FileManager.default.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"publisher":"GitHub","name":"copilot-chat"}"#.utf8).write(to: manifest)
        let scan = environment(home: home, applications: [
            "com.microsoft.VSCode": stable, "com.microsoft.VSCodeInsiders": insiders
        ], extensions: nil, configured: { $0 == .copilot })
        let first = try find(.copilot, in: scan)
        try FileManager.default.moveItem(at: home.appendingPathComponent(".vscode"),
                                         to: home.appendingPathComponent(".vscode-insiders"))
        let second = try find(.copilot, in: scan)
        XCTAssertEqual(first.appURL, stable)
        XCTAssertEqual(second.appURL, insiders)
        XCTAssertNotEqual(first.fingerprint, second.fingerprint)
    }

    func testCursorCLIIsDiscoveredWithoutAnEditorAndDoesNotClaimAnUnrelatedAgent() throws {
        let cli = try find(.cursor, in: environment(executablePaths: ["/fixture/bin/cursor-agent"]))
        XCTAssertTrue(cli.installed)
        XCTAssertTrue(cli.canAutoConfigure)
        XCTAssertNil(cli.appURL)
        let plain = environment(executablePaths: ["/fixture/bin/agent", "/fixture/bin/cursor"])
        XCTAssertFalse(try find(.cursor, in: plain).installed)

        let app = URL(fileURLWithPath: "/Applications/Grok Build.app")
        let both = try find(.cursor, in: environment(
            applications: ["com.todesktop.230313mzl4w4u92": app],
            executablePaths: ["/fixture/bin/cursor-agent"], configured: { $0 == .cursor }))
        XCTAssertTrue(both.configured)
        XCTAssertEqual(both.appURL, app)
    }

    func testCursorAgentAliasRequiresASpecificExecutableTarget() throws {
        let home = try temporaryHome()
        let alias = home.appendingPathComponent(".local/bin/agent")
        let cli = home.appendingPathComponent("versions/v1/cursor-agent")
        try FileManager.default.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: cli)
        let aliasOnly = environment(home: home, executablePaths: [alias.path])
        XCTAssertTrue(try find(.cursor, in: aliasOnly).installed)
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home.appendingPathComponent("unrelated"))
        XCTAssertFalse(try find(.cursor, in: aliasOnly).installed)
    }

    func testKiloExtensionAndCLIShareThePluginRoute() throws {
        let app = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        let extensionEntry = try find(.kiloCode, in: environment(
            applications: ["com.microsoft.VSCode": app],
            extensions: ["kilocode.kilo-code"]
        ))
        XCTAssertTrue(extensionEntry.installed)
        XCTAssertTrue(extensionEntry.canAutoConfigure)
        XCTAssertEqual(extensionEntry.appURL, app)

        let cliEntry = try find(.kiloCode, in: environment(executablePaths: ["/fixture/bin/kilo"]))
        XCTAssertTrue(cliEntry.installed)
        XCTAssertTrue(cliEntry.canAutoConfigure)
        XCTAssertNil(cliEntry.appURL)
    }

    func testTabnineExtensionAndOldDeepseekAreNotAutomaticallyConfigured() throws {
        let entries = IntegrationSetupDiscovery.scan(environment: environment(executablePaths: ["/fixture/bin/deepseek"],
                                                                             extensions: ["tabnine.tabnine-vscode"]))
        for agent in [AgentType.tabnine, .deepseek] {
            let entry = try XCTUnwrap(entries.first { $0.agent == agent })
            XCTAssertTrue(entry.installed)
            XCTAssertFalse(entry.canAutoConfigure)
        }
        XCTAssertTrue(try find(.deepseek, in: environment(executablePaths: ["/fixture/bin/codewhale"])).canAutoConfigure)
    }

    func testExtensionDiscoveryRequiresARealManifest() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fake = home.appendingPathComponent(".vscode/extensions/saoudrizwan.claude-dev-99")
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        XCTAssertTrue(IntegrationSetupDiscovery.installedExtensionIDs(home: home).isEmpty)
        try Data("{\"publisher\":\"saoudrizwan\",\"name\":\"claude-dev\"}".utf8)
            .write(to: fake.appendingPathComponent("package.json"))
        XCTAssertEqual(IntegrationSetupDiscovery.installedExtensionIDs(home: home), ["saoudrizwan.claude-dev"])
    }

    func testFingerprintOnlyTracksOwnedDefinitionAndConfiguredState() throws {
        let unconfigured = try find(.codex, in: environment(executablePaths: ["/fixture/bin/codex"]))
        let configured = try find(.codex, in: environment(executablePaths: ["/fixture/bin/codex"], configured: { _ in true }))
        XCTAssertNotEqual(unconfigured.fingerprint, configured.fingerprint)
        let movedBinary = try find(.codex, in: environment(executablePaths: ["/opt/homebrew/bin/codex"]))
        XCTAssertEqual(unconfigured.fingerprint, movedBinary.fingerprint)
        let movedHome = try find(.codex, in: environment(home: URL(fileURLWithPath: "/different-home"),
                                                       executablePaths: ["/fixture/bin/codex"]))
        XCTAssertNotEqual(unconfigured.fingerprint, movedHome.fingerprint)
        XCTAssertEqual(unconfigured.fingerprint.count, 64)
        let manual = try find(.kiro, in: environment(executablePaths: ["/fixture/bin/kiro-cli"]))
        let manualMoved = try find(.kiro, in: environment(home: URL(fileURLWithPath: "/different-home"),
                                                        executablePaths: ["/fixture/bin/kiro-cli"]))
        XCTAssertNotEqual(manual.fingerprint, manualMoved.fingerprint, "Kiro 模板包含桥接路径，迁移目录后需要重新核对")
    }

    func testCodexExpectedCommandsUseExactCurrentGeneratedProfile() throws {
        let home = URL(fileURLWithPath: "/Users/O'Brien")
        let commands = IntegrationSetupDiscovery.codexExpectedCommands(homeDirectory: home)
        XCTAssertEqual(commands.count, 12)
        XCTAssertTrue(commands.allSatisfy { $0.hasPrefix("'/Users/O'\\''Brien/.xisland/bin/di-bridge' --agent codex --hook ") })
        XCTAssertTrue(commands.contains("'/Users/O'\\''Brien/.xisland/bin/di-bridge' --agent codex --hook PermissionRequest"))
    }

    func testFactoryFallbackDefinitionChangesFingerprintButUserContentDoesNot() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = environment(home: home, executablePaths: ["/fixture/bin/droid"])
        let initial = try find(.droid, in: environment)
        let settings = home.appendingPathComponent(".factory/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"unrelated\":\"first-private-value\"}".utf8).write(to: settings)
        let fallback = try find(.droid, in: environment)
        XCTAssertNotEqual(initial.fingerprint, fallback.fingerprint)
        try Data("{\"unrelated\":\"second-private-value\"}".utf8).write(to: settings)
        XCTAssertEqual(fallback.fingerprint, try find(.droid, in: environment).fingerprint)
    }

    func testAutomaticSelectionIntersectsInstalledRoutesAndRequestedSet() {
        let entries = IntegrationSetupDiscovery.scan(environment: environment(
            applications: ["com.trae.app": URL(fileURLWithPath: "/Applications/Trae.app")],
            executablePaths: ["/fixture/bin/claude", "/fixture/bin/codex", "/fixture/bin/kiro-cli"]))
        XCTAssertEqual(IntegrationSetupDiscovery.automaticAgents(in: entries), [.claudeCode, .codex, .trae])
        XCTAssertEqual(IntegrationSetupDiscovery.automaticAgents(in: entries, requested: [.codex, .kiro, .trae, .hermes]), [.codex, .trae])
        XCTAssertTrue(IntegrationSetupDiscovery.automaticAgents(in: entries, requested: []).isEmpty)
    }

    private func environment(home: URL = URL(fileURLWithPath: "/fixture/home"), path: String = "/fixture/bin",
                             applications: [String: URL] = [:], namedApplications: [String: URL] = [:],
                             executablePaths: Set<String> = [],
                             extensions: Set<String>? = [], configured: @escaping @Sendable (AgentType) -> Bool = { _ in false }) -> IntegrationSetupDiscovery.Environment {
        .init(homeDirectory: home, path: path, applicationURL: { applications[$0] },
              applicationNamedURL: { namedApplications[$0] },
              isExecutable: { executablePaths.contains($0.path) }, extensionIDs: extensions, hasConfiguration: configured)
    }

    private func find(_ agent: AgentType, in environment: IntegrationSetupDiscovery.Environment) throws -> IntegrationSetupDiscoveryEntry {
        try XCTUnwrap(IntegrationSetupDiscovery.scan(environment: environment).first { $0.agent == agent })
    }

    private func temporaryHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xisland-discovery-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
