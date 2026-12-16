import AppKit
import DIShared
import XCTest
@testable import DIBridge
@testable import XIsland

@MainActor
final class QuickReplyTests: XCTestCase {
    private func session(_ manager: SessionManager, agent: AgentType = .codex, id: String = UUID().uuidString.lowercased(),
                         event: String = "Stop") throws -> AgentSession {
        let sid = "\(agent.rawValue)-\(id)"
        var start = DIMessage(type: .sessionStart, sessionId: sid)
        start.agentType = agent.rawValue
        start.workingDir = "/tmp/fixture"
        start.prompt = "验证发到同一会话"
        start.nativeEvent = "UserPromptSubmit"
        if agent == .codex { start.nativeTurnId = UUID().uuidString }
        manager.handleMessage(start)
        let payload = ["hook_event_name": event, "cwd": "/tmp/fixture", "session_id": id,
                       "turn_id": start.nativeTurnId ?? "unused", "last_assistant_message": "任务结束"]
        var message = try DIBridge.makeMessage(agentType: agent.rawValue, hookType: event,
            sessionId: sid, stdinData: payload)
        message.agentType = agent.rawValue
        message.quickReply = DIBridge.resumableTarget(message, payload: payload)
        ClientHookScope.stamp(&message)
        manager.handleMessage(try DIProtocol.decode(DIProtocol.encode(message)))
        let result = try XCTUnwrap(manager.sessionForNavigation(sid))
        XCTAssertNotNil(result.quickReplyTarget)
        return result
    }

    func testNativeStopEnablesReplyWithoutMakingUpCompletion() throws {
        for agent in [AgentType.codex, .claudeCode] {
            let manager = SessionManager()
            let original = try session(manager, agent: agent)
            XCTAssertEqual(original.status, .completionUnconfirmed)
            XCTAssertFalse(original.completionNeedsReview)
            XCTAssertEqual(original.quickReplyTarget?.sessionID, original.id)
            XCTAssertTrue(original.canComposeReply)
            let restored = AgentSession(id: original.id, agentType: agent)
            XCTAssertNil(restored.quickReplyTarget)
            XCTAssertFalse(try XCTUnwrap(original.quickReplyTarget).matches(restored))
        }
    }

    func testCodexEndWithoutTurnMustPreserveVerifiedStopOrFallBack() throws {
        let manager = SessionManager()
        let chat = try session(manager)
        let first = try XCTUnwrap(chat.quickReplyTarget)
        var end = DIMessage(type: .sessionEnd, sessionId: chat.id)
        end.workingDir = chat.workingDirectory
        end.agentType = "codex"
        end.nativeEvent = "SessionEnd"
        end.observedState = "completed"
        end.quickReply = DIQuickReply(.resumable, nativeID: first.nativeID)
        manager.handleMessage(end)
        XCTAssertEqual(chat.quickReplyTarget, first)
        let other = AgentSession(id: chat.id, agentType: .codex, workingDirectory: chat.workingDirectory)
        XCTAssertNil(QuickReplyTarget(end, session: other))
    }

    func testClaudeIdleNotificationDoesNotInvalidateOriginalStop() throws {
        let manager = SessionManager()
        let chat = try session(manager, agent: .claudeCode)
        let first = try XCTUnwrap(chat.quickReplyTarget)
        var idle = try DIBridge.makeMessage(agentType: "claude_code", hookType: "Notification", sessionId: chat.id,
            stdinData: ["hook_event_name": "Notification", "session_id": first.nativeID,
                        "cwd": chat.workingDirectory, "notification_type": "idle_prompt"])
        idle.agentType = "claude_code"
        manager.handleMessage(idle)
        XCTAssertEqual(chat.status, .idle)
        XCTAssertEqual(chat.quickReplyTarget, first)
    }

    func testManualRemovalCancelsOpenDraft() throws {
        let manager = SessionManager()
        let chat = try session(manager, event: "SessionEnd")
        manager.quickReply.present(chat)
        manager.quickReply.draft = "临时"
        manager.dismissSession(chat)
        XCTAssertNil(manager.sessionForNavigation(chat.id))
        XCTAssertNil(manager.quickReply.selected)
        XCTAssertFalse(manager.quickReply.protectsPanel)
        manager.quickReply.present(chat)
        XCTAssertEqual(manager.quickReply.draft, "")
    }

    func testTerminalReceiptsArePersistedWithoutSubsequentHooks() throws {
        for success in [true, false] {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xi-reply-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let persistence = SessionPersistenceManager()
            XCTAssertTrue(persistence.setupContainer(storeURL: folder.appendingPathComponent("fixture.store")))
            let manager = SessionManager()
            manager.persistenceManager = persistence
            let chat = try session(manager, event: "SessionEnd")
            let target = try XCTUnwrap(chat.quickReplyTarget)
            chat.lastActivityTime = .distantPast
            manager.quickReplyAccepted(target)
            manager.quickReplyFinished(target, success: success)
            let restored = try XCTUnwrap(persistence.restoreSession(sessionId: chat.id))
            XCTAssertEqual(restored.status, success ? .idle : .completionUnconfirmed)
            XCTAssertGreaterThan(restored.lastActivityTime, Date().addingTimeInterval(-60))
            XCTAssertNil(restored.quickReplyTarget)
        }
    }

    func testStableStopHasSeparatePassiveReminderAndRespectForSettings() async throws {
        let defaults = AppPreferences.defaults
        let keys = [TaskAttentionSettings.enabledKey, TaskAttentionSettings.onCompletionKey, TaskAttentionSettings.quickReplyKey]
        let old = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, old) { defaults.set(value, forKey: key) } }
        keys.forEach { defaults.set(true, forKey: $0) }
        let manager = SessionManager()
        var events: [TaskAttentionEvent] = []
        manager.onTaskAttention = { events.append($0) }
        let stable = try session(manager)
        let resumed = try session(manager)
        let finished = try session(manager, agent: .claudeCode)
        var end = DIMessage(type: .sessionEnd, sessionId: finished.id)
        end.agentType = "claude_code"
        end.workingDir = finished.workingDirectory
        end.quickReply = DIQuickReply(.resumable, nativeID: try XCTUnwrap(finished.quickReplyTarget).nativeID)
        end.observedState = "completed"
        manager.handleMessage(end)
        var next = DIMessage(type: .sessionStart, sessionId: resumed.id)
        next.agentType = "codex"
        next.nativeEvent = "UserPromptSubmit"
        next.nativeTurnId = UUID().uuidString
        manager.handleMessage(next)
        try await Task.sleep(for: .milliseconds(1150))
        XCTAssertEqual(events.map(\.kind), [.completion, .replyAvailable])
        XCTAssertEqual(events.first?.sessionID, finished.id)
        let event = try XCTUnwrap(events.last)
        XCTAssertEqual(event.sessionID, stable.id)
        XCTAssertTrue(manager.isCurrentTaskAttention(event))
        XCTAssertFalse(stable.completionNeedsReview)
        defaults.set(false, forKey: TaskAttentionSettings.quickReplyKey)
        XCTAssertFalse(manager.isCurrentTaskAttention(event))
        XCTAssertTrue(TaskAttentionSettings.shouldPresent(for: .completion))
        defaults.set(true, forKey: TaskAttentionSettings.quickReplyKey)
        manager.quickReply.present(stable)
        XCTAssertFalse(manager.isCurrentTaskAttention(event))
    }

    func testAttentionNeverReplacesDraftAndClosingRestoresOnlyItsOwnText() throws {
        let manager = SessionManager()
        let a = try session(manager, event: "SessionEnd")
        let b = try session(manager, event: "SessionEnd")
        let editor = manager.quickReply
        editor.present(a, automatic: true)
        XCTAssertTrue(a.completionNeedsReview)
        XCTAssertNil(editor.focusRequest)
        XCTAssertFalse(editor.protectsPanel)
        editor.pin()
        editor.present(b, automatic: true)
        XCTAssertTrue(editor.selected === a)
        editor.draft = "A\n下一步"
        editor.dismiss()
        XCTAssertFalse(editor.protectsPanel)
        editor.present(b)
        XCTAssertEqual(editor.draft, "")
        editor.draft = "B"
        editor.present(a)
        XCTAssertEqual(editor.draft, "A\n下一步")
        editor.present(b)
        XCTAssertEqual(editor.draft, "B")
        editor.present(a, automatic: true)
        XCTAssertTrue(editor.selected === b)
        XCTAssertTrue(a.completionNeedsReview && b.completionNeedsReview)
    }

    func testTenChatsDeliverOnlyToChosenIDWithSingleReceipt() async throws {
        let manager = SessionManager()
        let chats = try (0..<10).map { _ in try session(manager, event: "SessionEnd") }
        let editor = manager.quickReply
        editor.present(chats[4])
        editor.draft = "继续"
        manager.selectedSessionId = chats[0].id
        var count = 0
        let collapse = await editor.submit(in: manager) { target, text, current in
            count += 1
            XCTAssertEqual(target.sessionID, chats[4].id)
            XCTAssertEqual(text, "继续")
            XCTAssertTrue(current())
            editor.present(chats[5], automatic: true)
            editor.present(chats[5])
            XCTAssertTrue(editor.selected === chats[4])
            let duplicate = await editor.submit(in: manager) { _, _, _ in XCTFail(); return .accepted }
            XCTAssertFalse(duplicate)
            return .accepted
        }
        XCTAssertTrue(collapse)
        XCTAssertEqual(count, 1)
        XCTAssertNil(editor.selected)
        XCTAssertEqual(chats[4].status, .active)
        XCTAssertNil(chats[4].quickReplyTarget)
        XCTAssertEqual(chats.filter(\.completionNeedsReview).count, 9)
        XCTAssertFalse(chats[4].completionNeedsReview)
    }

    func testMismatchedDirectoryDisabledAgentSubagentOrPendingPermissionCannotSend() async throws {
        let manager = SessionManager()
        let original = try session(manager)
        let editor = manager.quickReply
        editor.present(original)
        editor.draft = "check"
        let never: QuickReplyController.Sender = { _, _, _ in XCTFail("不得进入发送器"); return .accepted }
        original.workingDirectory += "-changed"
        _ = await editor.submit(in: manager, using: never)
        original.workingDirectory = "/tmp/fixture"
        original.parentSessionId = "parent"
        _ = await editor.submit(in: manager, using: never)
        original.parentSessionId = nil
        original.pendingPermission = PendingPermission(requestingAgent: .codex, tool: "Read",
            description: "read", diff: nil, filePath: nil, respond: { _ in })
        _ = await editor.submit(in: manager, using: never)
        original.pendingPermission = nil
        let key = "autoConfigure.codex"
        let previous = AppPreferences.defaults.object(forKey: key)
        defer { AppPreferences.defaults.set(previous, forKey: key) }
        AppPreferences.defaults.set(false, forKey: key)
        _ = await editor.submit(in: manager, using: never)
        XCTAssertEqual(editor.draft, "check")
        XCTAssertEqual(editor.action(in: manager), .copy)
    }

    func testUncertainReceiptRetainsTextAndRequiresExplicitReview() async throws {
        let manager = SessionManager()
        let original = try session(manager, agent: .claudeCode)
        let editor = manager.quickReply
        editor.present(original)
        editor.draft = "多行\n包含 ' \"$()\""
        let result = await editor.submit(in: manager) { _, _, _ in .uncertain }
        XCTAssertFalse(result)
        XCTAssertTrue(editor.needsReview)
        editor.dismiss()
        editor.present(original)
        XCTAssertTrue(editor.needsReview)
        _ = await editor.submit(in: manager) { _, _, _ in XCTFail("不得自动重发"); return .accepted }
        XCTAssertEqual(editor.draft, "多行\n包含 ' \"$()\"")
        editor.acknowledgeUncertainDelivery()
        _ = await editor.submit(in: manager) { _, _, _ in .unavailable }
        XCTAssertEqual(editor.feedback, .unavailable)
        XCTAssertFalse(editor.draft.isEmpty)
        XCTAssertNil(original.acceptedReplyID)
    }

    func testNewTurnBeforeConfirmationPreservesItsStateAndRejectsExpiredTarget() async throws {
        let manager = SessionManager()
        let session = try session(manager)
        let editor = manager.quickReply
        editor.present(session)
        editor.draft = "旧轮"
        _ = await editor.submit(in: manager) { _, _, current in
            var new = DIMessage(type: .sessionStart, sessionId: session.id)
            new.agentType = "codex"
            new.nativeEvent = "UserPromptSubmit"
            new.nativeTurnId = UUID().uuidString
            new.prompt = "新轮"
            manager.handleMessage(new)
            XCTAssertFalse(current())
            return .changed
        }
        XCTAssertEqual(editor.draft, "旧轮")
        XCTAssertEqual(session.prompt, "新轮")
        XCTAssertNil(session.quickReplyTarget)
        XCTAssertNil(session.acceptedReplyID)
        XCTAssertEqual(editor.action(in: manager), .copy)
    }

    func testLateAckDoesNotReviewNextCompletionOrCloseNewEditor() async throws {
        let manager = SessionManager()
        let chat = try session(manager, event: "SessionEnd")
        let editor = manager.quickReply
        editor.present(chat)
        editor.draft = "继续"
        let closed = await editor.submit(in: manager) { _, _, _ in
            editor.dismiss()
            var new = DIMessage(type: .sessionStart, sessionId: chat.id)
            new.agentType = "codex"
            new.prompt = "新的内容"
            manager.handleMessage(new)
            var end = DIMessage(type: .sessionEnd, sessionId: chat.id)
            end.agentType = "codex"
            end.observedState = "completed"
            manager.handleMessage(end)
            return .accepted
        }
        XCTAssertFalse(closed)
        XCTAssertTrue(chat.completionNeedsReview)
        XCTAssertEqual(chat.status, .completed)
    }

    func testExplicitFallbackRequiresConversationPlanAndNeverReliesOnProject() {
        for (agent, id, terminal, expected) in [
            (AgentType.codex, "codex-\(UUID())", "Codex", QuickReplyAction.copyAndOpen),
            (.codex, "codex-unknown", "Codex", .copy),
            (.cursor, "cursor-unique", "Cursor", .copyAndOpen),
            (.workBuddy, "workbuddy-Y2hhdA==", "WorkBuddy", .copyAndOpen),
            (.doubaoWork, "doubao_work-123", "DoubaoWork", .copy),
            (.trae, "trae-123", "TRAE", .copy),
            (.openCode, "opencode-ses_0123", "Terminal", .copy)
        ] {
            let manager = SessionManager()
            let chat = AgentSession(id: id, agentType: agent, terminal: terminal, workingDirectory: "/tmp/fixture")
            chat.status = .completed
            manager.sessions = [chat]
            manager.quickReply.present(chat)
            XCTAssertEqual(manager.quickReply.action(in: manager), expected, id)
        }
    }

    func testAllRegisteredClientsCanComposeButHistoryNeverGetsDirectSend() {
        for agent in AgentType.allCases where agent.isSupported && agent != .glm {
            let manager = SessionManager()
            let chat = AgentSession(id: agent.rawValue + "-" + UUID().uuidString, agentType: agent)
            chat.status = .completed
            manager.sessions = [chat]
            manager.quickReply.present(chat)
            XCTAssertTrue(manager.quickReply.selected === chat)
            XCTAssertNotEqual(manager.quickReply.action(in: manager), .send)
        }
    }

    func testInboundFallbackMirrorAndOverridesNeverCreateAResumableTarget() throws {
        let id = UUID().uuidString
        let payload = ["session_id": id, "hook_event_name": "Stop", "cwd": "/tmp/fixture"]
        var stop = DIMessage(type: .statusUpdate, sessionId: "codex-" + id)
        stop.agentType = "codex"
        stop.nativeEvent = "Stop"
        stop.nativeTurnId = "known"
        stop.observedState = "completionUnconfirmed"
        stop.workingDir = "/tmp/fixture"
        let native = try XCTUnwrap(DIBridge.resumableTarget(stop, payload: payload))
        stop.quickReply = native
        let chat = AgentSession(id: stop.sessionId, agentType: .codex, workingDirectory: "/tmp/fixture")
        XCTAssertNotNil(QuickReplyTarget(stop, session: chat))
        XCTAssertNil(QuickReplyTarget(stop, session: AgentSession(id: chat.id, agentType: .claudeCode, workingDirectory: "/tmp/fixture")))
        stop.clientScopeID = "other-profile"
        XCTAssertNil(QuickReplyTarget(stop, session: chat))
        stop.clientScopeID = nil
        stop.nativeMessageReplay = true
        XCTAssertNil(QuickReplyTarget(stop, session: chat))
        for key in ["session_id", "cwd", "hook_event_name", "agent_id", "parent_session_id"] {
            var bad = payload
            bad[key] = "unrelated"
            XCTAssertNil(DIBridge.resumableTarget(stop, payload: bad), key)
        }
        stop.sessionId = "codex-fallback"
        XCTAssertNil(DIBridge.resumableTarget(stop, payload: payload))
    }

    func testCodexResumeOnlySuppressesItsOwnEmptySessionStart() {
        let id = UUID().uuidString.lowercased()
        var payload = ["hook_event_name": "SessionStart", "session_id": id]
        XCTAssertTrue(DIBridge.isReplyResume(session: "codex-" + id, expected: id, payload: payload))
        XCTAssertFalse(DIBridge.isReplyResume(session: "codex-other", expected: id, payload: payload))
        XCTAssertFalse(DIBridge.isReplyResume(session: "codex-" + id, expected: UUID().uuidString, payload: payload))
        payload["prompt"] = "实际下一轮"
        XCTAssertFalse(DIBridge.isReplyResume(session: "codex-" + id, expected: id, payload: payload))
        payload["prompt"] = ""
        payload["hook_event_name"] = "UserPromptSubmit"
        XCTAssertFalse(DIBridge.isReplyResume(session: "codex-" + id, expected: id, payload: payload))
    }

    func testRejectBlankOverlongAndControlTextAndPreserveDraftAfterExpiry() async throws {
        let manager = SessionManager()
        let chat = try session(manager, event: "SessionEnd")
        let editor = manager.quickReply
        editor.present(chat)
        for value in [" \n ", "a\0b", String(repeating: "界", count: 6000)] {
            editor.draft = value
            _ = await editor.submit(in: manager) { _, _, _ in XCTFail(); return .accepted }
            XCTAssertEqual(editor.draft, value)
        }
        chat.completedAt = Date.distantPast
        manager.cleanupLingeredSessions()
        XCTAssertTrue(manager.sessionForNavigation(chat.id) === chat)
        manager.suspendForLicense()
        XCTAssertNil(editor.selected)
        XCTAssertNil(chat.quickReplyTarget)
    }
}
