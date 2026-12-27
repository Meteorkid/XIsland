import XCTest
import DIShared
@testable import DIBridge
@testable import XIsland

final class GrokTerminalHookTests: XCTestCase {
    private func payload(_ name: String) -> [String: Any] {
        ["hookEventName": name, "sessionId": "grok-a", "workspaceRoot": "/tmp/work",
         "toolName": "Read", "toolInput": ["path": "a.txt"], "toolCallId": "tool-a"]
    }

    func testProfileRoundTripIgnoresOtherHooksAndKeepsDecisionsNative() throws {
        let profile = try XCTUnwrap(NativeHookProfile.profile(for: .grokTerminal))
        let original = ["hooks": ["PreToolUse": [["hooks": [["type": "command", "command": "echo other"]]]]]]
        let bridge = "/tmp/a b/di-bridge"
        let output = try profile.merging(into: original, bridgePath: bridge)
        XCTAssertTrue(profile.isConfigured(in: output, bridgePath: bridge))
        XCTAssertEqual(try profile.merging(into: output, bridgePath: bridge) as NSDictionary, output as NSDictionary)
        XCTAssertEqual(try profile.removing(from: output) as NSDictionary, original as NSDictionary)
        XCTAssertEqual(profile.bindings.count, 14)
        for entry in profile.bindings {
            let msg = try DIBridge.makeMessage(agentType: "grok_terminal", hookType: entry.bridgeHook,
                sessionId: "ignored", stdinData: payload(entry.event))
            XCTAssertEqual(msg.agentType, "grok_terminal")
            XCTAssertEqual(msg.sessionId, "grok_terminal-grok-a")
            XCTAssertEqual(msg.nativeEvent, entry.event)
            XCTAssertEqual(msg.workingDir, "/tmp/work")
            XCTAssertFalse([.permissionRequest, .planReview, .question].contains(msg.type))
            XCTAssertFalse(DIBridge.needsJsonOutput(entry.bridgeHook, agentType: "grok_terminal"))
        }
    }

    func testImportedHooksOnlySkipMatchingNativeEnvironment() throws {
        let data = payload("Stop")
        let env = ["GROK_HOOK_EVENT": "Stop", "GROK_SESSION_ID": "grok-a"]
        for agent in ["cursor", "claude_code"] {
            XCTAssertTrue(GrokTerminalHookAdapter.isImportedCopy(agent: agent, payload: data, environment: env))
            XCTAssertFalse(GrokTerminalHookAdapter.isImportedCopy(agent: agent, payload: payload("SessionEnd"), environment: env))
            XCTAssertFalse(GrokTerminalHookAdapter.isImportedCopy(agent: agent, payload: data, environment: [:]))
        }
        XCTAssertFalse(GrokTerminalHookAdapter.isImportedCopy(agent: "grok_terminal", payload: data, environment: env))
        XCTAssertThrowsError(try GrokTerminalHookAdapter.normalize(hookType: "Stop", stdinData: data,
            environment: ["GROK_SESSION_ID": "other"]))
        XCTAssertThrowsError(try GrokTerminalHookAdapter.normalize(hookType: "Stop", stdinData: payload("SessionStart")))
        var tool = payload("PostToolUse")
        tool["toolUseId"] = "other"
        XCTAssertThrowsError(try GrokTerminalHookAdapter.normalize(hookType: "PostToolUse", stdinData: tool))
    }

    @MainActor
    func testPairedCompactionDoesNotUseATimerOrReopenHistory() async throws {
        let manager = SessionManager()
        func deliver(_ event: String) throws {
            manager.handleMessage(try GrokTerminalHookAdapter.normalize(hookType: event, stdinData: payload(event)))
        }
        try deliver("PostCompact")
        XCTAssertTrue(manager.sessions.isEmpty)
        try deliver("SessionStart")
        let chat = try XCTUnwrap(manager.sessionForNavigation("grok_terminal-grok-a"))
        chat.recapText = "summary"
        try deliver("PreCompact")
        XCTAssertEqual(chat.status, .compacting)
        try await Task.sleep(for: .milliseconds(3150))
        XCTAssertEqual(chat.status, .compacting)
        try deliver("PostCompact")
        XCTAssertEqual(chat.status, .active)
        XCTAssertEqual(chat.recapText, "summary")
        try deliver("PreCompact")
        try deliver("PostCompact")
        XCTAssertEqual(chat.status, .active)
        try deliver("SessionEnd")
        try deliver("PreCompact")
        try deliver("PostCompact")
        XCTAssertEqual(chat.status, .completed)
    }

    @MainActor
    func testNativeToolIdentityDoesNotCrossSessionsOrFabricateCompletion() async throws {
        let manager = SessionManager()
        for event in ["UserPromptSubmit","PreToolUse","PostToolUse","Stop"] {
            for name in ["one", "two"] {
                var p = payload(event)
                p["sessionId"] = name
                p["prompt"] = "same task"
                p["toolResult"] = "result-" + name
                manager.handleMessage(try GrokTerminalHookAdapter.normalize(hookType: event, stdinData: p))
            }
        }
        for id in ["one", "two"] {
            let s = try XCTUnwrap(manager.sessionForNavigation("grok_terminal-" + id))
            XCTAssertEqual(s.agentType, .grokTerminal)
            XCTAssertEqual(s.status, .completionUnconfirmed)
            XCTAssertFalse(s.hasPendingInteraction)
            let events = s.events.filter { $0.tool == "Read" }
            XCTAssertEqual(events.count, 1)
            XCTAssertEqual(events.first?.toolCallId, "tool-a")
            XCTAssertEqual(events.first?.result, "result-" + id)
            var end = payload("SessionEnd")
            end["sessionId"] = id
            manager.handleMessage(try GrokTerminalHookAdapter.normalize(hookType: "SessionEnd", stdinData: end))
            XCTAssertEqual(s.status, .completed, "明确的 SessionEnd 应结束会话，而非等待终端进程退出")
        }
        _ = await manager.drainPersistenceOperations()
    }
}
