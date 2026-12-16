import Darwin
import DIShared
import XCTest
@testable import DIBridge
@testable import XIsland

@MainActor
final class QuickReplyTransportTests: XCTestCase {
    #if DEBUG
    func testIsolatedClientIsOptInAndRequiresPrivateProfile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("qr-" + UUID().uuidString.prefix(5))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["codex", "home", "bin"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        let cli = root.appendingPathComponent("bin/codex")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let args = ["--ui-test-quick-reply", "--ui-test-socket"]
        var env = ["X_ISLAND_TEST_MODE": "1", "X_ISLAND_TEST_ENFORCE_PEER_AUTH": "1",
                   "X_ISLAND_TEST_RUNTIME_DIR": root.path, "X_ISLAND_TEST_CODEX_BINARY": cli.path,
                   "HOME": root.path + "/home", "CFFIXED_USER_HOME": root.path + "/home",
                   "CODEX_HOME": root.path + "/codex"]
        let normal = try XCTUnwrap(QuickReplyCLI.isolatedCodex(environment: env, arguments: args))
        XCTAssertEqual(normal.executable, cli)
        var launched = env
        launched["HOME"] = "/Users/example"
        launched["PATH"] = "/bin"
        launched["UNRELATED"] = "ignored"
        let child = try XCTUnwrap(QuickReplyCLI.isolatedCodex(environment: launched, arguments: args))
        XCTAssertEqual(child.environment, normal.environment)
        XCTAssertEqual(child.environment["HOME"], root.resolvingSymlinksInPath().appendingPathComponent("home").path)
        XCTAssertEqual(child.environment["CODEX_HOME"], env["CODEX_HOME"])
        XCTAssertNil(child.environment["UNRELATED"])
        for excluded in args {
            XCTAssertNil(QuickReplyCLI.isolatedCodex(environment: env, arguments: args.filter { $0 != excluded }))
        }
        for key in env.keys where key != "HOME" {
            var missing = env
            missing[key] = nil
            XCTAssertNil(QuickReplyCLI.isolatedCodex(environment: missing, arguments: args), key)
        }
        env["CODEX_HOME"] = "/Users/example/.codex"
        XCTAssertNil(QuickReplyCLI.isolatedCodex(environment: env, arguments: args))
    }
    #endif

    private let sid = "ses_quick_1"
    private let cwd = "/tmp/project"
    private func plugin(_ event: String, nonce: UUID, sid: String? = nil) throws -> DIMessage {
        try OpenCodeHookAdapter.normalize(hookType: event, stdinData: [
            "native_event": event, "session_id": sid ?? self.sid, "cwd": cwd, "request_id": nonce.uuidString])
    }

    private func channel() throws -> (SocketResponseChannel, Int32) {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw CocoaError(.fileReadUnknown) }
        return (SocketResponseChannel(fd: fds[0], idleTimeout: 2, onRelease: {}), fds[1])
    }

    func testOpenCodeReceiptRequiresMatchingSessionDirectoryAndNonce() async throws {
        let nonce = UUID()
        let manager = SessionManager()
        let offer = try plugin("reply.offer", nonce: nonce)
        let chat = AgentSession(id: offer.sessionId, agentType: .openCode, workingDirectory: cwd)
        chat.status = .idle
        manager.sessions = [chat]
        let (channel, reader) = try channel()
        defer { close(reader) }
        manager.acceptReplyOffer(offer, channel: channel)
        let original = try XCTUnwrap(chat.quickReplyTarget)
        var duplicateIdle = DIMessage(type: .statusUpdate, sessionId: chat.id)
        duplicateIdle.agentType = "opencode"
        duplicateIdle.observedState = "idle"
        duplicateIdle.statusIsAssistantReply = false
        manager.handleMessage(duplicateIdle)
        XCTAssertEqual(chat.quickReplyTarget, original)
        let editor = manager.quickReply
        editor.present(chat)
        XCTAssertEqual(editor.action(in: manager), .send)
        editor.draft = "run tests"
        let task = Task { await editor.submit(in: manager) }
        let received = await Task.detached { DIBridge.readFramedMessage(reader, timeoutSeconds: 1) }.value
        let packet = try DIProtocol.decode(XCTUnwrap(received))
        XCTAssertEqual(packet.quickReply, DIQuickReply(.submit, nativeID: sid, requestID: nonce, text: "run tests"))
        XCTAssertEqual(packet.sessionId, chat.id)
        XCTAssertNil(packet.approved)
        XCTAssertFalse(editor.draft.isEmpty)
        editor.relay.receive(try plugin("reply.accepted", nonce: nonce, sid: "ses_wrong"))
        editor.relay.receive(try plugin("reply.accepted", nonce: UUID()))
        var wrong = try plugin("reply.accepted", nonce: nonce)
        wrong.workingDir = "/tmp/other"
        editor.relay.receive(wrong)
        await Task.yield()
        XCTAssertNotNil(editor.sending)
        XCTAssertEqual(chat.status, .idle)
        editor.relay.receive(try plugin("reply.accepted", nonce: nonce))
        let delivered = await task.value
        XCTAssertTrue(delivered)
        XCTAssertNil(editor.selected)
        XCTAssertEqual(chat.status, .active)
        XCTAssertNil(chat.quickReplyTarget)
    }

    func testOpenCodeTimeoutIsUncertainAndOfferCannotBeConsumedTwice() async throws {
        let offer = try plugin("reply.offer", nonce: UUID())
        let chat = AgentSession(id: offer.sessionId, agentType: .openCode, workingDirectory: cwd)
        chat.status = .idle
        let relay = QuickReplyRelay(wait: .milliseconds(50))
        let target = try XCTUnwrap(QuickReplyTarget(offer, session: chat))
        let (channel, fd) = try channel()
        defer { close(fd) }
        relay.install(target, for: chat, channel: channel)
        let first = await relay.send("continue", to: target)
        XCTAssertEqual(first, .uncertain)
        let second = await relay.send("continue", to: target)
        XCTAssertEqual(second, .unavailable)
    }

    func testFifthOpenCodeOfferEvictsOnlyOldest() throws {
        let manager = SessionManager()
        let messages = try (1...5).map { try plugin("reply.offer", nonce: UUID(), sid: "ses_n\($0)") }
        let chats = messages.map { AgentSession(id: $0.sessionId, agentType: .openCode, workingDirectory: cwd) }
        manager.sessions = chats
        var readers = [Int32]()
        defer { for fd in readers { close(fd) }; manager.quickReply.reset() }
        for (chat, offer) in zip(chats, messages) {
            chat.status = .idle
            let (channel, reader) = try channel()
            readers.append(reader)
            manager.acceptReplyOffer(offer, channel: channel)
        }
        XCTAssertNil(chats.first?.quickReplyTarget)
        XCTAssertTrue(chats.dropFirst().allSatisfy { $0.quickReplyTarget != nil })
    }

    func testOpenCodeRejectsInvalidIDsAndUnrelatedAdapters() throws {
        for sid in ["", "not-native", "ses_", "ses_../project", "ses_a\n", "ses_" + String(repeating: "a", count: 125)] {
            XCTAssertThrowsError(try plugin("reply.offer", nonce: UUID(), sid: sid))
        }
        let payload = ["session_id": sid, "cwd": cwd, "native_event": "reply.offer", "request_id": UUID().uuidString]
        XCTAssertThrowsError(try OpenCodeHookAdapter.normalize(hookType: "reply.offer", stdinData: payload,
                                                               agentType: "kilo_code", sessionPrefix: "kilo"))
        XCTAssertThrowsError(try plugin("reply.submit", nonce: UUID()))
        let active = AgentSession(id: "opencode-" + sid, agentType: .openCode, workingDirectory: cwd)
        XCTAssertNil(QuickReplyTarget(try plugin("reply.offer", nonce: UUID()), session: active))
    }

    private func target(_ agent: AgentType, cwd: String? = nil) throws -> QuickReplyTarget {
        let native = UUID().uuidString.lowercased()
        let session = AgentSession(id: agent.rawValue + "-" + native, agentType: agent, workingDirectory: cwd ?? self.cwd)
        var message = DIMessage(type: .statusUpdate, sessionId: session.id)
        message.nativeEvent = "Stop"
        message.observedState = "completionUnconfirmed"
        message.workingDir = session.workingDirectory
        message.agentType = agent.rawValue
        message.nativeTurnId = agent == .codex ? "previous" : nil
        message.quickReply = DIQuickReply(.resumable, nativeID: native)
        ClientHookScope.stamp(&message)
        return try XCTUnwrap(QuickReplyTarget(message, session: session))
    }

    func testCodexNeverSendsToBusyChangedOrDifferentThread() throws {
        let target = try target(.codex)
        for scenario in ["busy", "wrongID", "wrongCWD", "newTurn", "running", "missingTurns"] {
            var machine = QuickReplyProtocol(target: target, text: "follow")
            _ = machine.receive(["id": 1, "result": [:]])
            let reply: [String: Any] = ["cwd": cwd, "thread": ["id": scenario == "wrongID" ? "other" : target.nativeID,
                "cwd": scenario == "wrongCWD" ? "/tmp/other" : cwd, "status": ["type": scenario == "busy" ? "active" : "idle"],
                "ephemeral": false] as [String: Any]]
            let action = machine.receive(["id": 2, "result": reply])
            if ["busy", "wrongCWD", "wrongID"].contains(scenario) {
                guard case .rejected(.changed) = action else { return XCTFail(scenario) }
            } else {
                let turns = scenario == "missingTurns" ? [] :
                    [["id": scenario == "newTurn" ? "new" : "previous", "status": scenario == "running" ? "inProgress" : "completed"]]
                guard case .rejected(.changed) = machine.receive(["id": 3, "result": ["data": turns]]) else { return XCTFail(scenario) }
            }
        }
    }

    func testClaudeRejectsOldReplayAndWrongSession() throws {
        let target = try target(.claudeCode)
        var machine = QuickReplyProtocol(target: target, text: "continue")
        guard case .submit(let object) = machine.start else { return XCTFail() }
        _ = machine.receive(["type": "system", "subtype": "init", "session_id": target.nativeID])
        var wrong = object
        wrong["uuid"] = UUID().uuidString
        guard case .wait = machine.receive(wrong) else { return XCTFail() }
        wrong = object
        wrong["session_id"] = UUID().uuidString
        guard case .rejected(.uncertain) = machine.receive(wrong) else { return XCTFail() }
        XCTAssertFalse(machine.accepted)
    }

    func testCLIRoundTripDrainsToEndWithoutSendingTextInArguments() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("fixture")
        let script = #"""
        #!/usr/bin/env python3
        import json, sys, os
        def send(obj):
            print(json.dumps(obj),flush=True)
        def read():
            return json.loads(sys.stdin.readline())
        assert "XI_PRIVATE_REPLY" not in " ".join(sys.argv)
        assert not os.environ.get("DI_SESSION_ID")
        if sys.argv[1] == "app-server":
            assert read()["method"]=="initialize"
            send({"id":1,"result":{}})
            assert read()["method"]=="initialized"
            resume=read()
            sid=resume["params"]["threadId"]
            assert resume["method"]=="thread/resume" and resume["params"]["excludeTurns"]
            send({"id":2,"result":{"thread":{"id":sid,"cwd":os.getcwd(),"status":{"type":"idle"},"ephemeral":False},"cwd":os.getcwd()}})
            assert read()["method"]=="thread/turns/list"
            send({"id":3,"result":{"data":[{"id":"previous","status":"completed"}]}})
            msg=read()
            assert msg["method"]=="turn/start" and msg["params"]["threadId"]==sid
            assert msg["params"]["input"][0]["text"]=="XI_PRIVATE_REPLY\n中文"
            send({"id":4,"result":{"turn":{"id":"next","status":"inProgress"}}})
            send({"id":55,"method":"item/commandExecution/requestApproval","params":{}})
            assert "error" in read()
            send({"method":"turn/completed","params":{"turn":{"id":"next","status":"failed"},"threadId":"wrong"}})
            send({"method":"turn/completed","params":{"turn":{"id":"next","status":"completed"},"threadId":sid}})
        else:
            sid=sys.argv[sys.argv.index("--resume")+1]
            assert "--continue" not in sys.argv and "--replay-user-messages" in sys.argv
            msg=read()
            assert msg["session_id"]==sid and msg["message"]["content"]=="XI_PRIVATE_REPLY\n中文"
            send({"type":"system","subtype":"init","session_id":sid})
            send(msg)
            send({"type":"result","subtype":"success","session_id":sid,"is_error":False})
        """#
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let cli = QuickReplyCLI(binaries: [.codex:file, .claudeCode:file],
                                environment: ["PATH":"/opt/homebrew/bin:/usr/bin:/bin","DI_SESSION_ID":"unrelated"], timeout: 5)
        for agent in [AgentType.codex, .claudeCode] {
            let target = try target(agent, cwd: directory.resolvingSymlinksInPath().path)
            let end = expectation(description: "read to terminal event")
            let status = await cli.send("XI_PRIVATE_REPLY\n中文", to: target, stillCurrent: { true }) { success in
                XCTAssertTrue(success)
                end.fulfill()
            }
            XCTAssertEqual(status, .accepted)
            await fulfillment(of: [end], timeout: 6)
        }
    }
}
