import DIShared
import XCTest
@testable import XIsland

/// 使用生成的 Cursor 真实 shell 命令和编译后的桥接进程，客户端输入来自本地夹具。
@MainActor
final class OfflineHookFlowTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/")
    private let id = UUID().uuidString
    private let turn = UUID().uuidString
    private let manager = SessionManager()

    func testCursorStopAndSharedObservers() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["X_ISLAND_TEST_HOOK_FLOW"] == "1", let path = env["X_ISLAND_TEST_RUNTIME_DIR"] else {
            throw XCTSkip("单独指定空白临时目录后验证编译桥接")
        }
        try DISocketConfig.validateTestRuntimeDirectory(path)
        guard AppPreferences.isIsolated, !SocketServer.isTestMode, DISocketConfig.socketDir == path,
              path.hasPrefix("/private/tmp/xi-flow-"), !path.dropFirst("/private/tmp/".count).contains("/"),
              try FileManager.default.contentsOfDirectory(atPath: path).isEmpty else {
            return XCTFail("必须使用本次空白临时目录及正式进程校验")
        }
        root = URL(fileURLWithPath: path, isDirectory: true)
        let bridge = root.appendingPathComponent("bin/di-bridge")
        try FileManager.default.createDirectory(at: bridge.deletingLastPathComponent(), withIntermediateDirectories: false)
        let product = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("DIBridge")
        try FileManager.default.copyItem(at: product, to: bridge)

        let agents: [AgentType] = [.cursor, .grokTerminal, .copilotCli]
        let registry = await OfflineReplyClientTests.registry(for: agents)
        manager.onIntegrationActivity = { registry.recordActivity(from: $0) }
        let server = SocketServer(sessionManager: manager)
        server.start()
        defer { server.stop() }
        try await cursor(bridge)
        try await observers(bridge)
        for agent in agents {
            XCTAssertEqual(registry.rows.first { $0.agent == agent }?.phase, .connected, agent.rawValue)
        }
        XCTAssertNotEqual(registry.rows.first { $0.agent == .copilot }?.phase, .connected)
        _ = await manager.drainPersistenceOperations()
    }

    private func cursor(_ bridge: URL) async throws {
        let config = try CursorHookConfiguration.merging(into: [:], bridgePath: bridge.path)
        let hooks = try XCTUnwrap(config["hooks"] as? [String: [[String: Any]]])
        let prompt = try XCTUnwrap(hooks["beforeSubmitPrompt"]?.first?["command"] as? String)
        let stop = try XCTUnwrap(hooks["stop"]?.first?["command"] as? String)

        func cursorEvent(_ submit: Bool, conversation: String, generation: String, text: String = "XI_FIXTURE") async throws -> [String: Any] {
            let input: [String: Any] = [
                "conversation_id": conversation, "generation_id": generation, "workspace_roots": [root.path],
                "hook_event_name": submit ? "beforeSubmitPrompt" : "stop",
                "status": "completed", "loop_count": 0, "prompt": text,
            ]
            let data = try await invoke("/bin/bash", ["-c", submit ? prompt : stop], input)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }

        func waitForOffer(_ chat: AgentSession, turn: String) async throws {
            for _ in 0..<150 where chat.quickReplyTarget == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(try XCTUnwrap(chat.quickReplyTarget).turnID, turn)
        }

        let prefs = AppPreferences.defaults
        let key = TaskAttentionSettings.cursorReplyKey
        let previous = prefs.object(forKey: key)
        defer { prefs.set(previous, forKey: key) }
        prefs.set(false, forKey: key)
        let other = UUID().uuidString
        _ = try await cursorEvent(true, conversation: other, generation: turn)
        let neutral = try await cursorEvent(false, conversation: other, generation: turn)
        XCTAssertTrue(neutral.isEmpty)
        let second = try XCTUnwrap(manager.sessionForNavigation("cursor-" + other))
        XCTAssertNil(second.quickReplyTarget)
        XCTAssertEqual(second.status, .idle)

        prefs.set(true, forKey: key)
        let oldTurn = "BCAA6235-2E4A-4305-A6FC-4DCAD7CC682B"
        let phrase = "只续聊 A\n保留引号 ' \" 和 $ 符号"
        _ = try await cursorEvent(true, conversation: id, generation: oldTurn, text: phrase)
        let start = try await cursorEvent(true, conversation: id, generation: turn)
        XCTAssertEqual(start["continue"] as? Bool, true)
        let waiting = Task { try await cursorEvent(false, conversation: id, generation: turn) }
        let session = try XCTUnwrap(manager.sessionForNavigation("cursor-" + id))
        try await waitForOffer(session, turn: turn)
        let editor = manager.quickReply
        editor.present(session)
        editor.draft = phrase
        let send = Task { await editor.submit(in: manager) }
        let json = try await waiting.value
        XCTAssertEqual(json as? [String: String], ["followup_message": phrase])
        XCTAssertEqual(editor.draft, phrase)
        XCTAssertNotNil(editor.sending)
        _ = try await cursorEvent(true, conversation: other, generation: UUID().uuidString, text: phrase)
        XCTAssertNotNil(editor.sending)
        _ = try await cursorEvent(true, conversation: id, generation: oldTurn, text: phrase)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotNil(editor.sending, "迟到的同文旧回合不能清空草稿")
        XCTAssertEqual(editor.draft, phrase)
        _ = try await cursorEvent(true, conversation: id, generation: oldTurn.lowercased(), text: phrase)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotNil(editor.sending, "同一回合 UUID 的大小写变化不是一次新提交")
        _ = try await cursorEvent(true, conversation: id, generation: UUID().uuidString, text: phrase)
        let delivered = await send.value
        XCTAssertTrue(delivered)
        XCTAssertNil(editor.selected)
        XCTAssertNil(second.quickReplyTarget)

        // 用完整真实等待窗口区分计时到期和用户提前关闭，无屏幕交互。
        let next = UUID().uuidString
        _ = try await cursorEvent(true, conversation: other, generation: next)
        let began = ProcessInfo.processInfo.systemUptime
        let expiration = Task { try await cursorEvent(false, conversation: other, generation: next) }
        try await waitForOffer(second, turn: next)
        editor.present(second)
        editor.draft = phrase
        XCTAssertEqual(editor.action(in: manager), .send)
        let expired = try await expiration.value
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        print("Cursor idle expiry elapsedSeconds=\(elapsed) neutral=\(expired.isEmpty)")
        // 消息时间精度为秒，计时会扣除桥接交付消耗的时间。
        XCTAssertGreaterThanOrEqual(elapsed, Double(DIQuickReply.cursorOfferSeconds - 1))
        XCTAssertLessThan(elapsed, Double(DIQuickReply.cursorBridgeSeconds))
        XCTAssertTrue(expired.isEmpty)
        XCTAssertNil(second.quickReplyTarget)
        XCTAssertEqual(editor.draft, phrase)
        XCTAssertNotEqual(editor.action(in: manager), .send)
        editor.dismiss()
    }

    private func observers(_ bridge: URL) async throws {
        for agent in [AgentType.grokTerminal, .copilotCli] {
            let copilot = agent == .copilotCli
            let events = copilot ? ["userPromptSubmitted", "preToolUse", "postToolUse", "agentStop", "sessionEnd"]
                                 : ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "SessionEnd"]
            for (index, event) in events.enumerated() {
                let input: [String: Any] = [
                    "sessionId": id, "hookEventName": event, "cwd": root.path, "timestamp": 1_790_000_000_000 + index,
                    "prompt": "XI_FLOW", "toolName": "Read", "toolArgs": ["path": "fixture.txt"],
                    "toolInput": ["path": "fixture.txt"], "toolCallId": "one", "toolResult": ["resultType": "success"],
                ]
                for _ in 0..<(copilot ? 2 : 1) {
                    _ = try await invoke(bridge.path, ["--agent", agent.rawValue, "--hook", event], input)
                }
            }
            let key = agent.rawValue + "-" + id
            for _ in 0..<100 where manager.sessionForNavigation(key)?.status != .completed {
                try await Task.sleep(for: .milliseconds(10))
            }
            let session = try XCTUnwrap(manager.sessionForNavigation(key))
            XCTAssertEqual(session.agentType, agent)
            XCTAssertEqual(session.status, .completed, agent.rawValue)
            let reads = session.events.filter { $0.tool == "Read" }
            XCTAssertEqual(reads.count, 1)
            XCTAssertTrue(reads.first?.isComplete == true)
        }
    }

    private func invoke(_ binary: String, _ arguments: [String], _ payload: [String: Any]) async throws -> Data {
        let process = Process()
        process.environment = ["HOME": root.path, "CFFIXED_USER_HOME": root.path, "PATH": "/usr/bin:/bin",
                               "X_ISLAND_TEST_MODE": "1", "X_ISLAND_TEST_RUNTIME_DIR": root.path]
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: payload))
        try input.fileHandleForWriting.close()
        let timeout = payload["hook_event_name"] as? String == "stop" ? DIQuickReply.cursorHookSeconds : 5
        let deadline = ProcessInfo.processInfo.systemUptime + Double(timeout)
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard !process.isRunning, process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        return output.fileHandleForReading.readDataToEndOfFile()
    }
}
