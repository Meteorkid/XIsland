import DIShared
import XCTest
@testable import DIBridge
@testable import XIsland

@MainActor
final class VerifiedReplyTests: XCTestCase {
    private func workBuddyTarget(home: URL, directory: String, id: String = UUID().uuidString,
                                 turn: String = "workbuddy-generation") throws -> QuickReplyTarget {
        let file = home.appendingPathComponent(".workbuddy/projects/example/\(id).jsonl")
        let p: [String: Any] = ["hook_event_name": "FinalStop", "session_id": id, "cwd": directory,
                                "final_stop_reason": "completed", "generation_id": turn, "transcript_path": file.path]
        var m = try WorkBuddyHookAdapter.normalize(hookType: "FinalStop", stdinData: p)
        m.quickReply = try XCTUnwrap(WorkBuddyHookAdapter.replyRoute(m, payload: p, home: home))
        let session = AgentSession(id: m.sessionId, agentType: .workBuddy, workingDirectory: directory)
        session.status = .completed
        return try XCTUnwrap(QuickReplyTarget(try DIProtocol.decode(DIProtocol.encode(m)), session: session))
    }

    func testWorkBuddyRequiresCompletedHeadOfTheSameConversationAndDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = dir.appendingPathComponent(".workbuddy/projects/example")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = try workBuddyTarget(home: dir, directory: "/tmp/a")
        let file = folder.appendingPathComponent(target.nativeID + ".jsonl")
        let baggage = "codebuddy.session_id=\(target.nativeID),codebuddy.conversation_request_id=workbuddy-generation"
        let row: [String: Any] = ["type":"message","role":"assistant","status":"completed","cwd":"/tmp/a",
                                  "sessionId":target.nativeID,"_meta":["baggage":baggage]]
        func write(_ dict: [String:Any]) throws {
            var bytes = try JSONSerialization.data(withJSONObject: dict)
            bytes.append(10)
            try bytes.write(to: file)
        }
        XCTAssertFalse(WorkBuddyReplyProof.matches(target, home: dir))
        try write(row)
        XCTAssertTrue(WorkBuddyReplyProof.matches(target, home: dir))
        XCTAssertFalse(WorkBuddyReplyProof.matches(try workBuddyTarget(home: dir, directory: "/tmp/a",
            id: target.nativeID, turn: "another"), home: dir))
        for (key, other) in [("sessionId",UUID().uuidString),("cwd","/tmp/b"),("role","user"),("status","active")] {
            try write(row.merging([key:other]) { _, new in new })
            XCTAssertFalse(WorkBuddyReplyProof.matches(target, home: dir))
        }
        try write(row)
        let other = folder.appendingPathComponent("other")
        try FileManager.default.moveItem(at: file, to: other)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        XCTAssertFalse(WorkBuddyReplyProof.matches(target, home: dir))
    }

    func testWorkBuddyRequiresTheNativeReplayAndMatchedInit() throws {
        let target = try workBuddyTarget(home: FileManager.default.temporaryDirectory, directory: "/tmp/project")
        let body = "reply only to this chat"
        let initFrame: [String: Any] = ["type":"system","subtype":"init","session_id":target.nativeID,"cwd":target.directory]
        let replay: [String: Any] = ["type":"user","session_id":target.nativeID,"uuid":UUID().uuidString,
            "parent_tool_use_id":NSNull(),"isReplay":true,
            "message":["role":"user","content":[["type":"text","text":body]]]]
        var ok = QuickReplyProtocol(target: target, text: body)
        XCTAssertTrue(ok.arguments.contains(target.nativeID))
        XCTAssertFalse(ok.arguments.contains(body))
        XCTAssertFalse(ok.arguments.contains("--resume-create-missing"))
        if case .submit = ok.start {} else { XCTFail("missing submission") }
        _ = ok.receive(initFrame)
        guard case .accepted = ok.receive(replay) else { return XCTFail("missing replay") }
        let result: [String: Any] = ["type": "tool_result", "tool_use_id": "read", "content": "fixture"]
        let toolFrame = replay.merging(["isReplay": false, "message": ["role": "user", "content": [result]]]) { _, new in new }
        guard case .wait = ok.receive(toolFrame) else { return XCTFail("后续工具结果不属于首次输入回显") }
        guard case .finished(true) = ok.receive(["type": "result", "session_id": target.nativeID,
                                               "subtype": "success", "is_error": false]) else {
            return XCTFail("须继续等待并处理结果帧")
        }
        for change: [String:Any] in [["session_id":"another"], ["isReplay":false], ["parent_tool_use_id":"child"],
            ["message":["role":"user","content":[["type":"text","text":"other"]]]]] {
            var state = QuickReplyProtocol(target: target, text: body)
            _ = state.receive(initFrame)
            _ = state.receive(replay.merging(change) { _, new in new })
            XCTAssertFalse(state.accepted)
        }
        var wrong = QuickReplyProtocol(target: target, text: body)
        guard case .rejected = wrong.receive(initFrame.merging(["cwd":"/tmp/another"]) { _, new in new }) else {
            return XCTFail("wrong directory")
        }
    }

}
