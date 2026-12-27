import Darwin
import DIShared
import XCTest
@testable import DIBridge
@testable import XIsland

@MainActor
final class CursorReplyTests: XCTestCase {
    private let id = UUID().uuidString
    private let turn = UUID().uuidString
    private let directory = "/tmp/Cursor test"
    private let phrase = "继续检查\n两个同名聊天"

    private func enable() -> () -> Void {
        let keys = [TaskAttentionSettings.enabledKey, TaskAttentionSettings.onCompletionKey,
                    TaskAttentionSettings.quickReplyKey, TaskAttentionSettings.cursorReplyKey]
        let prefs = AppPreferences.defaults
        let previous = keys.map { prefs.object(forKey: $0) }
        for key in keys { prefs.set(true, forKey: key) }
        return { for (key, value) in zip(keys, previous) { prefs.set(value, forKey: key) } }
    }

    private func prompt(_ generation: String, conversation: String? = nil) throws -> DIMessage {
        try CursorHookAdapter.normalize(hookType: "beforeSubmitPrompt", stdinData: [
            "conversation_id": conversation ?? id, "generation_id": generation, "prompt": phrase,
            "hook_event_name": "beforeSubmitPrompt", "workspace_roots": [directory],
        ])
    }

    private func stop(_ overrides: [String: Any] = [:]) throws -> DIMessage {
        let fields: [String: Any] = ["conversation_id": id, "generation_id": turn, "status": "completed",
                                     "hook_event_name": "stop", "loop_count": 0, "workspace_roots": [directory]]
        let data = fields.merging(overrides) { _, rhs in rhs }
        var update = try CursorHookAdapter.normalize(hookType: "stop", stdinData: data)
        update.quickReply = CursorHookAdapter.replyOffer(update, payload: data)
        return update
    }

    private func channel() throws -> (SocketResponseChannel, Int32) {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw CocoaError(.fileReadUnknown) }
        return (SocketResponseChannel(fd: fds[0], idleTimeout: 3, onRelease: {}), fds[1])
    }

    private func finish(_ manager: SessionManager, channel: SocketResponseChannel) throws -> AgentSession {
        let offer = try stop()
        var update = offer
        update.quickReply = nil
        manager.handleMessage(update)
        manager.acceptReplyOffer(offer, channel: channel)
        return try XCTUnwrap(manager.sessions.first { $0.id == offer.sessionId })
    }

    func testOnlyOptedInTopLevelCompletedFirstIterationGetsAnOffer() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        XCTAssertFalse(TaskAttentionSettings.cursorReplyEnabled(defaults: defaults))
        defaults.set(true, forKey: TaskAttentionSettings.cursorReplyKey)
        XCTAssertTrue(TaskAttentionSettings.cursorReplyEnabled(defaults: defaults))
        defaults.set(false, forKey: TaskAttentionSettings.quickReplyKey)
        XCTAssertFalse(TaskAttentionSettings.cursorReplyEnabled(defaults: defaults))
        XCTAssertNotNil(try stop().quickReply)
        let variants: [[String: Any]] = [
            ["status": "error"], ["status": "aborted"], ["loop_count": 1], ["loop_count": false],
            ["loop_count": NSNull()], ["workspace_roots": [directory, "/tmp/other"]],
            ["workspace_roots": []], ["session_id": UUID().uuidString], ["generation_id": "invalid"],
            ["cwd": "/tmp/other"], ["subagent_id": "worker"], ["parent_conversation_id": "parent"],
        ]
        for value in variants { XCTAssertNil(try stop(value).quickReply, value.keys.joined()) }
    }

    func testLateStopDoesNotReopenAnEndedConversation() throws {
        let manager = SessionManager()
        manager.handleMessage(try prompt(turn))
        let end = try CursorHookAdapter.normalize(hookType: "sessionEnd", stdinData: [
            "conversation_id": id, "hook_event_name": "sessionEnd", "workspace_roots": [directory]
        ])
        manager.handleMessage(end)
        let session = try XCTUnwrap(manager.sessionForNavigation(end.sessionId))
        XCTAssertEqual(session.status, .completed)
        let completedAt = session.completedAt
        for generation in [turn, "invalid"] {
            var late = try stop(["generation_id": generation])
            late.quickReply = nil
            manager.handleMessage(late)
            XCTAssertEqual(session.status, .completed)
            XCTAssertEqual(session.completedAt, completedAt)
            XCTAssertTrue(session.completionNeedsReview)
        }
        manager.handleMessage(try prompt(UUID().uuidString))
        XCTAssertEqual(session.status, .active)
    }

    func testLateStopAfterRestartPreservesCompletedHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("history.store")
        let storage = SessionPersistenceManager(usesBackgroundWrites: true)
        XCTAssertTrue(storage.setupContainer(storeURL: file))
        let manager = SessionManager()
        manager.persistenceManager = storage
        manager.handleMessage(try prompt(turn))
        let end = try CursorHookAdapter.normalize(hookType: "sessionEnd", stdinData: [
            "conversation_id": id, "hook_event_name": "sessionEnd", "workspace_roots": [directory]
        ])
        manager.handleMessage(end)
        let saved = await manager.drainPersistenceOperations()
        XCTAssertTrue(saved)
        let completed = try XCTUnwrap(storage.restoreSession(sessionId: end.sessionId))
        XCTAssertEqual(completed.status, .completed)
        let store = SessionPersistenceManager(usesBackgroundWrites: true)
        XCTAssertTrue(store.setupContainer(storeURL: file))
        let fresh = SessionManager()
        fresh.persistenceManager = store
        var late = try stop()
        late.quickReply = nil
        fresh.handleMessage(late)
        _ = await fresh.drainPersistenceOperations()
        XCTAssertTrue(fresh.sessions.isEmpty)
        let preserved = try XCTUnwrap(store.restoreSession(sessionId: end.sessionId))
        XCTAssertEqual(preserved.completedAt, completed.completedAt)
        XCTAssertTrue(preserved.completionNeedsReview)
        fresh.handleMessage(try prompt(UUID().uuidString))
        _ = await fresh.drainPersistenceOperations()
        XCTAssertEqual(fresh.sessionForNavigation(end.sessionId)?.status, .active)
    }

    func testStaleOfferAndRepeatedStopCannotReplaceTheActiveChat() throws {
        let restore = enable()
        defer { restore() }
        let manager = SessionManager()
        manager.handleMessage(try prompt(turn))
        manager.handleMessage(try prompt(UUID().uuidString))
        let (old, fd) = try channel()
        defer { close(fd) }
        let session = try finish(manager, channel: old)
        XCTAssertNil(session.quickReplyTarget)
        XCTAssertNotEqual(session.status, .idle)

        let fresh = SessionManager()
        fresh.handleMessage(try prompt(turn))
        let (first, reader) = try channel()
        defer { close(reader) }
        let chat = try finish(fresh, channel: first)
        let original = try XCTUnwrap(chat.quickReplyTarget)
        let (second, ignored) = try channel()
        defer { close(ignored) }
        _ = try finish(fresh, channel: second)
        XCTAssertEqual(original, chat.quickReplyTarget)
        fresh.quickReply.present(chat)
        fresh.quickReply.draft = phrase
        fresh.quickReply.relay.revokeCursorOffers()
        XCTAssertNil(chat.quickReplyTarget)
        XCTAssertEqual(fresh.quickReply.draft, phrase)
        XCTAssertNotEqual(fresh.quickReply.action(in: fresh), .send)
    }

    func testLateStopCannotExtendTheReplyWindowAndDismissalReleasesTheOriginalProcess() async throws {
        let restore = enable()
        defer { restore() }
        var delayed = try stop()
        delayed.timestamp = Date().addingTimeInterval(-60)
        let stale = AgentSession(id: delayed.sessionId, agentType: .cursor, workingDirectory: directory)
        stale.status = .idle
        XCTAssertNil(QuickReplyTarget(delayed, session: stale))
        let manager = SessionManager()
        manager.handleMessage(try prompt(turn))
        let (pipe, reader) = try channel()
        defer { close(reader) }
        let chat = try finish(manager, channel: pipe)
        manager.quickReply.present(chat)
        manager.quickReply.draft = phrase
        manager.quickReply.dismiss()
        XCTAssertNil(chat.quickReplyTarget)
        let data = await Task.detached { DIBridge.readFramedMessage(reader, timeoutSeconds: 1) }.value
        XCTAssertNil(data)
        manager.quickReply.present(chat)
        XCTAssertEqual(manager.quickReply.draft, phrase)
        XCTAssertNotEqual(manager.quickReply.action(in: manager), .send)
    }

    func testReplyWaitsForSameConversationAndNewGeneration() async throws {
        let restore = enable()
        defer { restore() }
        let manager = SessionManager()
        manager.handleMessage(try prompt(turn))
        let (pipe, reader) = try channel()
        defer { close(reader) }
        let chat = try finish(manager, channel: pipe)
        let editor = manager.quickReply
        editor.present(chat)
        editor.draft = phrase
        XCTAssertEqual(editor.action(in: manager), .send)
        let reply = Task { await editor.submit(in: manager) }
        let data = await Task.detached { DIBridge.readFramedMessage(reader, timeoutSeconds: 1) }.value
        let packet = try DIProtocol.decode(XCTUnwrap(data))
        XCTAssertEqual(packet.quickReply?.kind, .submit)
        XCTAssertEqual(packet.quickReply?.nativeID, id)
        XCTAssertEqual(packet.quickReply?.text, phrase)
        XCTAssertNil(packet.approved)
        editor.relay.observeCursorPrompt(try prompt(UUID().uuidString, conversation: UUID().uuidString))
        await Task.yield()
        XCTAssertNotNil(editor.sending)
        XCTAssertEqual(editor.draft, phrase)
        let ack = try prompt(UUID().uuidString)
        manager.handleMessage(ack, verifiedCursorPrompt: true)
        let delivered = await reply.value
        XCTAssertTrue(delivered)
        XCTAssertNil(editor.selected)
        XCTAssertNil(chat.quickReplyTarget)
        XCTAssertEqual(chat.status, .active)
    }

    func testMismatchedPromptOrMissingReceiptNeverClearsDraftOrResends() async throws {
        let restore = enable()
        defer { restore() }
        for variant in ["turn", "directory", "text", "timeout"] {
            let offer = try stop()
            let chat = AgentSession(id: offer.sessionId, agentType: .cursor, workingDirectory: directory)
            chat.status = .idle
            let target = try XCTUnwrap(QuickReplyTarget(offer, session: chat))
            let relay = QuickReplyRelay(wait: .milliseconds(500))
            let (pipe, fd) = try channel()
            defer { close(fd) }
            relay.install(target, for: chat, channel: pipe)
            let send = Task { await relay.send(phrase, to: target) }
            let data = await Task.detached { DIBridge.readFramedMessage(fd, timeoutSeconds: 1) }.value
            XCTAssertNotNil(data)
            if variant != "timeout" {
                var ack = try prompt(variant == "turn" ? turn : UUID().uuidString)
                if variant == "directory" { ack.workingDir = "/tmp/other" }
                if variant == "text" { ack.prompt = "different" }
                relay.observeCursorPrompt(ack)
                relay.observeCursorPrompt(try prompt(UUID().uuidString))
            }
            let result = await send.value
            XCTAssertEqual(result, .uncertain)
            let duplicate = await relay.send(phrase, to: target)
            XCTAssertEqual(duplicate, .unavailable)
        }
    }
}
