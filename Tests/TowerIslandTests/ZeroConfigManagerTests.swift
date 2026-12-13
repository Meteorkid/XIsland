import XCTest
@testable import DIBridge
@testable import XIsland

final class ZeroConfigManagerTests: XCTestCase {
    private let bridge = "/tmp/X Island/di-bridge"

    func testLegacyCursorEntryMigratesWithoutClaimingThirdPartyPythonCommands() throws {
        let user = "python3 ~/.claude/hooks/codeisland-state.py --agent cursor --hook UserPromptSubmit"
        let old = "/Users/test/.tower-island/bin/di-bridge --agent cursor --hook session_start"
        let config: [String: Any] = ["version": 1, "hooks": ["beforeSubmitPrompt": [
            ["command": user], ["command": old]
        ]]]
        let updated = try CursorHookConfiguration.merging(into: config, bridgePath: bridge)
        XCTAssertTrue(CursorHookConfiguration.isConfigured(in: updated, bridgePath: bridge))
        let hooks = try XCTUnwrap(updated["hooks"] as? [String: [[String: Any]]])
        let commands = try XCTUnwrap(hooks["beforeSubmitPrompt"]).compactMap { $0["command"] as? String }
        XCTAssertEqual(commands.count, 2)
        XCTAssertTrue(commands.contains(user))
        XCTAssertFalse(commands.contains(old))
    }

    func testTraeNativeProfileDoesNotInventClaudeApprovalOrCursorEvents() throws {
        let updated = try TraeHookConfiguration.merging(into: [:], bridgePath: bridge)
        let hooks = try XCTUnwrap(updated["hooks"] as? [String: Any])
        XCTAssertEqual(Set(hooks.keys), ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "Notification"])
        for (event, raw) in hooks {
            let groups = try XCTUnwrap(raw as? [[String: Any]])
            let handlers = try XCTUnwrap(groups.first?["hooks"] as? [[String: Any]])
            let command = try XCTUnwrap(handlers.first?["command"] as? String)
            XCTAssertTrue(command.contains("--agent trae --hook \(event) --adapter trae_cn"))
            XCTAssertFalse(command.contains("--agent cursor"))
        }
    }

    func testUnverifiedArrayTemplateCannotConfigureAClientOrDeliverRequests() throws {
        let agents: [AgentType] = [.workBuddy, .hermes, .doubaoWork, .kiro, .cody, .pearai,
                                   .zed, .jetbrainsAi, .copilot, .openCode, .kiloCode, .trae, .aider]
        for agent in agents {
            XCTAssertNil(NativeHookProfile.profile(for: agent))
            XCTAssertThrowsError(try DIBridge.makeMessage(agentType: agent.rawValue, hookType: "PermissionRequest",
                sessionId: "legacy", stdinData: ["session_id": "legacy", "tool_name": "Bash",
                                                  "tool_input": ["command": "fixture"]]), agent.rawValue)
            if ZeroConfigManager.usesExternalIntegration(agent) {
                XCTAssertFalse(ZeroConfigManager.hasConfiguration(for: agent))
            }
        }
    }

    func testGeneratedNativeCommandsDoNotSwallowApprovalOutput() throws {
        for agent in [AgentType.claudeCode, .codex, .qwen, .qoder, .droid, .geminiCli, .tabnine] {
            let profile = try XCTUnwrap(NativeHookProfile.profile(for: agent))
            let config = try profile.merging(into: [:], bridgePath: bridge)
            let hooks = try XCTUnwrap(profile.hooksAreAtRoot ? config : config["hooks"] as? [String: Any])
            for binding in profile.bindings {
                let groups = try XCTUnwrap(hooks[binding.event] as? [[String: Any]])
                let handlers = try XCTUnwrap(groups.first?["hooks"] as? [[String: Any]])
                let command = try XCTUnwrap(handlers.first?["command"] as? String)
                XCTAssertTrue(command.hasPrefix("'\(bridge)' --agent \(agent.rawValue) --hook "))
                XCTAssertEqual(command.hasSuffix(" || true"), binding.event != "PermissionRequest")
            }
        }
    }

    func testCustomDirectoriesAreUsedForDetectionAndRepairWithoutDefaultFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (agent, key, file) in [(AgentType.codex, "CODEX_HOME", "hooks.json"),
                                   (.claudeCode, "CLAUDE_CONFIG_DIR", "settings.json")] {
            let profile = try XCTUnwrap(NativeHookProfile.profile(for: agent))
            let directory = root.appendingPathComponent("Custom \(agent.rawValue)")
            let env = [key: directory.path]
            let url = try XCTUnwrap(profile.configurationURL(homeDirectory: root, environment: env))
            XCTAssertEqual(url.path, directory.appendingPathComponent(file).path)
            let mcp = agent == .codex ? "config.toml" : ".claude.json"
            XCTAssertEqual(MCPConfigurationManager.configurationPath(for: agent, homeDirectory: root, environment: env),
                           directory.appendingPathComponent(mcp).path)
            let standard = root.appendingPathComponent(profile.relativeConfigPath)
            try HookConfigurationFile.update(at: standard) { _ in ["other": "preserve"] }
            try HookConfigurationFile.update(at: url) { _ in ["other": "preserve"] }
            let bridge = root.appendingPathComponent(".xisland/bin/di-bridge").path
            XCTAssertTrue(ZeroConfigManager.shouldRepairNativeHooks(for: agent, homeDirectory: root.path, environment: env))
            try HookConfigurationFile.update(at: url) { try profile.merging(into: $0, bridgePath: bridge) }
            XCTAssertFalse(ZeroConfigManager.shouldRepairNativeHooks(for: agent, homeDirectory: root.path, environment: env))
            XCTAssertTrue(ZeroConfigManager.shouldRepairNativeHooks(for: agent, homeDirectory: root.path, environment: [:]))
            try HookConfigurationFile.update(at: url) { try profile.removing(from: $0) }
            for target in [url, standard] {
                XCTAssertEqual(try HookConfigurationFile.read(at: target)["other"] as? String, "preserve")
            }
            for invalid in ["relative", "~/.custom", "/", "/a/..", "/tmp/bad\u{0}path"] {
                XCTAssertNil(profile.configurationURL(homeDirectory: root, environment: [key: invalid]))
                XCTAssertNil(MCPConfigurationManager.configurationPath(for: agent, homeDirectory: root,
                                                                        environment: [key: invalid]))
                XCTAssertFalse(ZeroConfigManager.shouldRepairNativeHooks(for: agent, homeDirectory: root.path,
                                                                         environment: [key: invalid]))
            }
        }
    }
}
