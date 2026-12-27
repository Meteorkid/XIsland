import DIShared
import XCTest
@testable import XIsland

/// 仅使用调用方指定的官方 CLI 和 Node，不自动下载或修改宿主配置。
@MainActor
final class OfflineAgentClientTests: XCTestCase {
    func testOfficialPiDiscoversMacExtensionAndDeliversRead() async throws {
        try await exercise(.pi, cliKey: "X_ISLAND_TEST_PI_CLI")
    }

    func testOfficialQwenDiscoversUserHooksAndDeliversRead() async throws {
        try await exercise(.qwen, cliKey: "X_ISLAND_TEST_QWEN_CLI")
    }

    func testOfficialGeminiDiscoversUserHooksAndDeliversRead() async throws {
        try await exercise(.geminiCli, cliKey: "X_ISLAND_TEST_GEMINI_CLI")
    }

    func testOfficialAiderNotification() async throws {
        try await exercise(.aider, cliKey: "X_ISLAND_TEST_AIDER_CLI")
    }

    private func exercise(_ agent: AgentType, cliKey: String) async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["X_ISLAND_TEST_MODE"] == "1",
              let runtime = env["X_ISLAND_TEST_RUNTIME_DIR"], let cli = env[cliKey],
              let node = env["X_ISLAND_TEST_NODE"] else {
            throw XCTSkip("指定空白临时目录、官方 CLI 和 Node 后运行")
        }
        try DISocketConfig.validateTestRuntimeDirectory(runtime)
        guard AppPreferences.isIsolated, DISocketConfig.socketDir == runtime,
              runtime.hasPrefix("/tmp/xi-\(agent.rawValue)-"), !runtime.dropFirst(5).contains("/"),
              try FileManager.default.contentsOfDirectory(atPath: runtime).isEmpty,
              cli.hasPrefix("/"), node.hasPrefix("/") else { return XCTFail("需要本轮独立的临时目录") }
        let home = URL(fileURLWithPath: runtime, isDirectory: true)
        let manager = SessionManager()
        let server = SocketServer(sessionManager: manager)
        var accepted = 0
        manager.onIntegrationActivity = { source in
            XCTAssertEqual(source, agent)
            accepted += 1
        }
        server.start()
        defer { server.stop() }
        let product = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("DIBridge")
        let bridge = home.appendingPathComponent("di-bridge")
        try FileManager.default.copyItem(at: product, to: bridge)
        if agent == .pi {
            let profile = try XCTUnwrap(PiPluginConfiguration.pluginURL(homeDirectory: runtime, environment: env))
            guard profile.path == runtime + "/Pi Profile/extensions/xisland.ts" else { return XCTFail("扩展目标错误") }
            try FileManager.default.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let plugin = try PiPluginConfiguration.source(bridgePath: bridge.path)
            try Data(plugin.utf8).write(to: profile, options: .withoutOverwriting)
        } else if agent != .aider {
            let profile = try XCTUnwrap(NativeHookProfile.profile(for: agent))
            let file = try XCTUnwrap(profile.configurationURL(homeDirectory: home, environment: [:]))
            let client = agent == .qwen ? ".qwen" : ".gemini"
            guard file.path == runtime + "/" + client + "/settings.json" else { return XCTFail("用户配置目标错误") }
            var settings: [String: Any] = ["telemetry": ["enabled": false], "general": ["enableAutoUpdate": false]]
            if agent == .geminiCli {
                settings["security"] = ["auth": ["selectedType": "gemini-api-key"]]
            }
            try HookConfigurationFile.update(at: file) { _ in
                try profile.merging(into: settings, bridgePath: bridge.path)
            }
        }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/clients/offline-agent.mjs")
        let process = Process()
        process.currentDirectoryURL = home
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [fixture.path, cli, agent.rawValue]
        process.environment = [
            "HOME": runtime, "CFFIXED_USER_HOME": runtime, "TMPDIR": runtime,
            "X_ISLAND_TEST_MODE": "1", "X_ISLAND_TEST_RUNTIME_DIR": runtime, "DI_BRIDGE_DEBUG_LOG": "1",
            "PI_CODING_AGENT_DIR": runtime + "/Pi Profile", "PI_OFFLINE": "1", "PI_TELEMETRY": "0",
            "X_ISLAND_TEST_PI_RPC": env["X_ISLAND_TEST_PI_RPC"] == "1" ? "1" : "0",
            "PATH": "/usr/bin:/bin", "NO_COLOR": "1", "TERM": "dumb",
            "XDG_CONFIG_HOME": runtime + "/xdg-config", "XDG_CACHE_HOME": runtime + "/xdg-cache",
            "XDG_DATA_HOME": runtime + "/xdg-data", "XDG_STATE_HOME": runtime + "/xdg-state",
        ]
        process.standardInput = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ProcessInfo.processInfo.systemUptime + 28
        while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard !process.isRunning else { return XCTFail("本地 CLI 验收超时") }
        guard process.terminationStatus == 0 else { return XCTFail("隔离客户端或固定响应异常") }
        for _ in 0..<100 where manager.sessions.first?.status != .completed {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let session = try XCTUnwrap(manager.sessions.first)
        XCTAssertEqual(manager.sessions.count, 1)
        XCTAssertEqual(session.agentType, agent)
        print("Offline client \(agent.rawValue) status=\(session.status) accepted=\(accepted) events=\(session.events.count)")
        // 固定版本的 Qwen 非交互进程可能只发 Stop。不能因为进程退出就推断收到 SessionEnd。
        XCTAssertEqual(session.status, agent == .qwen ? .completionUnconfirmed : .completed)
        XCTAssertGreaterThanOrEqual(accepted, 3)
        if agent == .aider {
            XCTAssertTrue(session.id.hasPrefix("aider-wrapper-"))
            XCTAssertTrue(session.events.isEmpty)
            XCTAssertTrue(session.statusText.contains("退出码 0"))
            XCTAssertFalse(session.hasPendingInteraction)
            _ = await manager.drainPersistenceOperations()
            return
        }
        let calls = session.events.filter { $0.tool == (agent == .pi ? "read" : "read_file") }
        XCTAssertEqual(calls.count, 1)
        let call = try XCTUnwrap(calls.first)
        if agent == .pi {
            XCTAssertEqual(call.toolCallId, "call-pi-read")
        } else if agent == .qwen {
            // Qwen 独立生成 tool_use_id，不能假定等于模拟响应的 tool_call_id。
            XCTAssertFalse(try XCTUnwrap(call.toolCallId).isEmpty)
        }
        XCTAssertTrue(call.isComplete)
        XCTAssertTrue(call.input?.contains("fixture.txt") == true)
        XCTAssertTrue(call.result?.contains("xisland-local-read-marker") == true)
        XCTAssertFalse(session.hasPendingInteraction)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime + "/.pi/agent/extensions/xisland.ts"))
        _ = await manager.drainPersistenceOperations()
    }
}
