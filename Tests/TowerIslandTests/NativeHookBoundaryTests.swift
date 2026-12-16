import XCTest
import DIShared
@testable import DIBridge
@testable import XIsland

@MainActor
final class NativeHookBoundaryTests: XCTestCase {
    func testCreatingAProfileAfterLaunchDoesNotChangeItsScope() throws {
        let home = URL(fileURLWithPath: "/private/tmp/xi-profile-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for (agent, key) in ClientHookScope.variables {
            let directory = home.appendingPathComponent("custom/\(key)", isDirectory: true)
            let before = try XCTUnwrap(ClientHookScope(agent: agent, home: home, environment: [key: directory.path]))
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for path in [directory.path, directory.standardizedFileURL.path] {
                let after = try XCTUnwrap(ClientHookScope(agent: agent, home: home, environment: [key: path]))
                XCTAssertEqual(before.identifier, after.identifier)
                XCTAssertEqual(before.mcpIdentifier, after.mcpIdentifier)
                XCTAssertEqual(before.directory.path, after.directory.path)
            }
        }
    }

    func testForeignProfileCannotConfirmCurrentInstallationOrDeliverAnApproval() throws {
        for agent in [AgentType.codex, .claudeCode, .pi] {
            let key = try XCTUnwrap(ClientHookScope.variables[agent.rawValue])
            let home = URL(fileURLWithPath: "/tmp/fixture")
            let first = try XCTUnwrap(ClientHookScope(agent: agent.rawValue, home: home, environment: [key: "/tmp/one"]))
            let second = try XCTUnwrap(ClientHookScope(agent: agent.rawValue, home: home, environment: [key: "/tmp/two"]))
            XCTAssertNotEqual(first.identifier, second.identifier)
            XCTAssertEqual(first.identifier?.count, 64)
            let manager = SessionManager()
            manager.onIntegrationActivity = { _ in XCTFail("旧目录不应证明新目录已接入") }
            var message = DIMessage(type: .sessionStart, sessionId: "old-profile")
            message.agentType = agent.rawValue
            message.clientScopeID = first.identifier
            XCTAssertTrue(first.accepts(message))
            XCTAssertFalse(second.accepts(message))
            manager.handleMessage(message)
            message.type = .permissionRequest
            let closed = expectation(description: "旧目录交回客户端")
            manager.handlePermissionRequest(message, cancel: { closed.fulfill() },
                                            respond: { _ in XCTFail("不作决定") })
            wait(for: [closed], timeout: 1)
            XCTAssertTrue(manager.sessions.isEmpty)
        }
    }

    func testClaudeDefaultAndExplicitDotClaudeShareHooksButHaveDifferentMCPFiles() throws {
        let home = URL(fileURLWithPath: "/tmp/home")
        let normal = try XCTUnwrap(ClientHookScope(agent: "claude_code", home: home, environment: [:]))
        let explicit = try XCTUnwrap(ClientHookScope(agent: "claude_code", home: home,
            environment: ["CLAUDE_CONFIG_DIR": "/tmp/home/.claude"]))
        XCTAssertEqual(normal.identifier, explicit.identifier)
        XCTAssertEqual(normal.mcpFile?.path, "/tmp/home/.claude.json")
        XCTAssertEqual(explicit.mcpFile?.path, "/tmp/home/.claude/.claude.json")
        XCTAssertNotEqual(normal.mcpIdentifier, explicit.mcpIdentifier)
        for type in [DIMessageType.mcpHandshake, .approvalGraphRequest] {
            var packet = DIMessage(type: type, sessionId: "mcp")
            XCTAssertTrue(normal.accepts(packet))
            XCTAssertFalse(explicit.accepts(packet))
            packet.clientScopeID = explicit.mcpIdentifier
            XCTAssertFalse(normal.accepts(packet))
            XCTAssertTrue(explicit.accepts(packet))
        }
    }

    func testCompactionCannotReplaceAnApprovalOrKeepStaleTextInEitherOrder() throws {
        for agent in [AgentType.qwen, .qoder] {
            for preFirst in [true, false] {
                let manager = SessionManager()
                let id = agent.rawValue + "-pending"
                var before = DIMessage(type: .contextCompact, sessionId: id)
                before.agentType = agent.rawValue
                before.nativeEvent = "PreCompact"
                if preFirst { manager.handleMessage(before) }
                var request = DIMessage(type: .permissionRequest, sessionId: id)
                request.agentType = agent.rawValue
                request.tool = "Bash"
                manager.handlePermissionRequest(request) { _ in XCTFail("摘要不能裁决审批") }
                let session = try XCTUnwrap(manager.sessions.first)
                let current = try XCTUnwrap(session.pendingPermission)
                if !preFirst { manager.handleMessage(before) }
                XCTAssertEqual(session.status, .waitingPermission)
                var after = DIMessage(type: .recap, sessionId: id)
                after.agentType = agent.rawValue
                after.nativeEvent = "PostCompact"
                after.recapText = "summary"
                manager.handleMessage(after)
                XCTAssertEqual(session.recapText, "summary")
                XCTAssertEqual(session.pendingPermission?.id, current.id)
                XCTAssertEqual(session.status, .waitingPermission)
                XCTAssertFalse(session.statusText.contains("compacting"))
            }
        }
    }

    func testObservationProfilesCannotAccidentallyBecomeApprovalBridges() throws {
        for agent in [AgentType.droid, .geminiCli, .tabnine] {
            let data: [String: Any] = ["session_id": "s", "hook_event_name": "PermissionRequest",
                                       "tool_name": "Bash", "tool_input": ["command": "fixture"]]
            XCTAssertThrowsError(try DIBridge.makeMessage(agentType: agent.rawValue,
                hookType: "PermissionRequest", sessionId: "s", stdinData: data))
            XCTAssertThrowsError(try DIBridge.makeMessage(agentType: agent.rawValue,
                hookType: "Notification", sessionId: "s", stdinData: data))
            let waiting = try DIBridge.makeMessage(agentType: agent.rawValue, hookType: "Notification",
                sessionId: "s", stdinData: ["session_id": "s", "hook_event_name": "Notification",
                                             "notification_type": "permission_prompt", "message": "Review"])
            XCTAssertEqual(waiting.type, .statusUpdate)
            XCTAssertEqual(waiting.observedState, "waitingPermission")
        }
    }

    func testGeminiAndTabnineUseStructuredAfterToolErrorOnly() throws {
        for agent in [AgentType.geminiCli, .tabnine] {
            for failed in [true, false] {
                var response: [String: Any] = ["llmContent": "No errors found"]
                if failed { response["error"] = ["message": "fixture"] }
                let message = try DIBridge.makeMessage(agentType: agent.rawValue, hookType: "PostToolUse",
                    sessionId: "s", stdinData: ["session_id": "s", "hook_event_name": "AfterTool",
                        "tool_name": "test", "tool_input": [:], "tool_response": response])
                XCTAssertEqual(message.type, .toolComplete)
                XCTAssertEqual(message.observedState == "error", failed)
                XCTAssertTrue(message.toolResult?.contains("No errors found") == true)
            }
        }
    }

    func testQwenAndQoderRecapsAreNotRepliesOrCompletionSignals() async throws {
        for agent in [AgentType.qwen, .qoder] {
            let profile = try XCTUnwrap(NativeHookProfile.profile(for: agent))
            let binding = try XCTUnwrap(profile.bindings.first { $0.event == "PostCompact" })
            let manager = SessionManager()
            let id = agent.rawValue + "-summary"
            var data: [String: Any] = ["session_id": "summary", "hook_event_name": "PostCompact",
                                       "trigger": "auto", "compact_summary": "Review the tests"]
            let recap = try DIBridge.makeMessage(agentType: agent.rawValue, hookType: binding.bridgeHook,
                                                sessionId: id, stdinData: data)
            XCTAssertEqual(recap.type, .recap)
            XCTAssertEqual(recap.statusIsAssistantReply, false)
            manager.handleMessage(recap)
            XCTAssertTrue(manager.sessions.isEmpty)
            var start = DIMessage(type: .sessionStart, sessionId: id)
            start.agentType = agent.rawValue
            manager.handleMessage(start)
            let session = try XCTUnwrap(manager.sessions.first)
            let before = try XCTUnwrap(profile.bindings.first { $0.event == "PreCompact" })
            let compact = try DIBridge.makeMessage(agentType: agent.rawValue, hookType: before.bridgeHook, sessionId: id,
                stdinData: ["session_id": "summary", "hook_event_name": "PreCompact", "trigger": "auto"])
            manager.handleMessage(compact)
            XCTAssertEqual(compact.nativeEvent, "PreCompact")
            try await Task.sleep(nanoseconds: 3_100_000_000)
            XCTAssertEqual(session.status, .compacting)
            manager.handleMessage(recap)
            XCTAssertEqual(session.recapText, "Review the tests")
            XCTAssertEqual(session.status, .active)
            XCTAssertFalse(session.statusText.contains("compacting"))
            let end = try DIBridge.makeMessage(agentType: agent.rawValue, hookType: "session_end", sessionId: id,
                                               stdinData: ["session_id": "summary", "hook_event_name": "SessionEnd"])
            XCTAssertEqual(end.observedState, "completed")
            manager.handleMessage(end)
            var late = recap
            late.recapText = "late"
            manager.handleMessage(late)
            XCTAssertEqual(session.status, .completed)
            XCTAssertNotEqual(session.recapText, "late")
            for key in ["trigger", "compact_summary", "session_id", "hook_event_name"] {
                var invalid = data
                invalid.removeValue(forKey: key)
                XCTAssertThrowsError(try DIBridge.makeMessage(agentType: agent.rawValue, hookType: binding.bridgeHook,
                                                               sessionId: id, stdinData: invalid))
            }
            data["trigger"] = "unknown"
            XCTAssertThrowsError(try DIBridge.makeMessage(agentType: agent.rawValue, hookType: binding.bridgeHook,
                                                           sessionId: id, stdinData: data))
        }
    }
}
