import DIShared
import XCTest
@testable import XIsland

/// 真实桥接子进程与生产 SocketServer / SessionManager 对接。Codex 输入来自夹具，不启动模型或信任流程。
@MainActor
final class CodexApprovalRoundTripTests: XCTestCase {
    func testBridgeAndSessionManagerRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["X_ISLAND_TEST_MODE"] == "1", let directory = env["X_ISLAND_TEST_RUNTIME_DIR"],
              env["X_ISLAND_TEST_CODEX_ROUNDTRIP"] == "1" else {
            throw XCTSkip("单独指定空白临时运行目录后验证 Codex 审批往返")
        }
        try DISocketConfig.validateTestRuntimeDirectory(directory)
        guard AppPreferences.isIsolated, DISocketConfig.socketDir == directory,
              directory.hasPrefix("/tmp/xi-codex-"), !directory.dropFirst(5).contains("/"),
              try FileManager.default.contentsOfDirectory(atPath: directory).isEmpty else {
            return XCTFail("需要全新独立的 /tmp/xi-codex-* 目录")
        }
        let product = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("DIBridge")
        // 客户端配置只认正式安装名 di-bridge，不能让 SwiftPM 的产品名改变归属核对。
        let bridge = URL(fileURLWithPath: directory).appendingPathComponent(".xisland/bin/di-bridge")
        try FileManager.default.createDirectory(at: bridge.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: product, to: bridge)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bridge.path))
        let manager = SessionManager()
        guard !manager.bypassMode else { return XCTFail("测试需要手动裁决") }
        let server = SocketServer(sessionManager: manager)
        server.start()
        defer { server.stop() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: DISocketConfig.socketPath))
        for action in ["foreign", "allow", "deny", "defer"] {
            try await exchange(action: action, manager: manager, bridge: bridge, directory: directory)
        }
        if let cli = env["X_ISLAND_TEST_CLAUDE_BINARY"] {
            try await verifyClaudeUserHooks(cli: cli, directory: directory, bridge: bridge, manager: manager)
        }
        _ = await manager.drainPersistenceOperations()
    }

    /// 只启动 Claude 官方的初始化流程，用户配置由产品的实际生成器写入本轮临时目录。
    private func verifyClaudeUserHooks(cli: String, directory: String, bridge: URL, manager: SessionManager) async throws {
        let home = URL(fileURLWithPath: directory, isDirectory: true)
        let config = home.appendingPathComponent("claude-config", isDirectory: true)
        guard cli.hasPrefix("/"), ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] == config.path else {
            return XCTFail("Claude 验证必须共用本轮临时配置目录")
        }
        let env = ["HOME": directory, "CFFIXED_USER_HOME": directory, "TMPDIR": directory,
                   "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
                   "X_ISLAND_TEST_MODE": "1", "X_ISLAND_TEST_RUNTIME_DIR": directory,
                   "CLAUDE_CONFIG_DIR": config.path, "DISABLE_TELEMETRY": "1",
                   "DISABLE_ERROR_REPORTING": "1", "DISABLE_AUTOUPDATER": "1"]
        let profile = try XCTUnwrap(NativeHookProfile.profile(for: .claudeCode))
        let url = try XCTUnwrap(profile.configurationURL(homeDirectory: home, environment: env))
        guard url.path == config.appendingPathComponent("settings.json").path else { return XCTFail("临时目录不符") }
        try HookConfigurationFile.update(at: url) { try profile.merging(into: $0, bridgePath: bridge.path) }
        let settings = try HookConfigurationFile.read(at: url)
        XCTAssertTrue(profile.isConfigured(in: settings, bridgePath: bridge.path))
        XCTAssertEqual((settings["hooks"] as? [String: Any])?.count, 12)
        var observed: [AgentType] = []
        manager.onIntegrationActivity = { observed.append($0) }
        defer { manager.onIntegrationActivity = nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.currentDirectoryURL = home
        process.environment = env
        process.arguments = ["--init-only", "--setting-sources", "user", "--strict-mcp-config",
                             "--mcp-config", #"{"mcpServers":{}}"#]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while (process.isRunning || observed.count < 2), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        guard !process.isRunning else { return XCTFail("Claude Code 初始化超时") }
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(observed, [.claudeCode, .claudeCode])
        let sessions = manager.sessions.filter { $0.agentType == .claudeCode }
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.status, .completed)
    }

    private func exchange(action: String, manager: SessionManager, bridge: URL, directory: String) async throws {
        let sessionID = "approval-" + action
        let process = Process()
        process.executableURL = bridge
        process.arguments = ["--agent", "codex", "--hook", "PermissionRequest"]
        var env = ["X_ISLAND_TEST_MODE": "1", "X_ISLAND_TEST_RUNTIME_DIR": directory,
                   "HOME": directory, "CFFIXED_USER_HOME": directory, "PATH": "/usr/bin:/bin"]
        env["CODEX_HOME"] = action == "foreign" ? directory + "/old" : ProcessInfo.processInfo.environment["CODEX_HOME"]
        process.environment = env
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let payload: [String: Any] = [
            "hook_event_name": "PermissionRequest", "session_id": sessionID, "turn_id": "turn-" + action,
            "cwd": directory, "model": "fixture", "permission_mode": "default", "transcript_path": NSNull(),
            "tool_name": "Bash", "tool_input": ["command": "fixture-only", "description": "Check tests"],
        ]
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: payload))
        try input.fileHandleForWriting.close()
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        while !manager.sessions.contains(where: { $0.id == "codex-" + sessionID && $0.pendingPermission != nil }),
              process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        if action == "foreign" {
            guard !process.isRunning else { return XCTFail("旧配置目录不应阻塞原生确认") }
            XCTAssertFalse(manager.sessions.contains { $0.id == "codex-" + sessionID })
            XCTAssertEqual(process.terminationStatus, 0)
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            XCTAssertEqual(try JSONSerialization.jsonObject(with: bytes) as? NSDictionary, [:])
            return
        }
        let session = try XCTUnwrap(manager.sessions.first { $0.id == "codex-" + sessionID })
        let request = try XCTUnwrap(session.pendingPermission)
        XCTAssertEqual(request.requestingAgent, .codex)
        XCTAssertEqual(request.operationText, "fixture-only")
        XCTAssertEqual(request.description, "Check tests")
        XCTAssertTrue(request.canApprove && request.canDenyWithReason && request.canDeferToClient)
        switch action {
        case "allow": manager.approvePermission(session: session, requestID: request.id)
        case "deny": manager.denyPermission(session: session, requestID: request.id, message: "Only tests")
        case "defer": manager.deferPermission(session: session, requestID: request.id)
        default: return XCTFail("Unexpected fixture")
        }
        while (process.isRunning || session.pendingPermission != nil), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard !process.isRunning else { return XCTFail("桥接等待响应超时") }
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertNil(session.pendingPermission)
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        if action == "defer" {
            XCTAssertTrue(response.isEmpty)
            return
        }
        let envelope = try XCTUnwrap(response["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(envelope["hookEventName"] as? String, "PermissionRequest")
        XCTAssertEqual(envelope["decision"] as? [String: String], action == "allow"
                       ? ["behavior": "allow"] : ["behavior": "deny", "message": "Only tests"])
    }
}
