import Foundation
import XCTest
import DIShared
@testable import DIBridge
@testable import XIsland

final class HermesHookTests: XCTestCase {
    private func message(_ event: String, _ fields: [String: Any] = [:]) throws -> DIMessage {
        var input: [String: Any] = ["event": event, "session_id": "test", "turn_id": "turn-1"]
        input.merge(fields) { _, new in new }
        return try DIBridge.makeMessage(agentType: "hermes", hookType: event, sessionId: "ignored",
                                        stdinData: input, adapter: "hermes_plugin")
    }

    func testObserverRejectsUnrelatedEventsAndAmbiguousIdentities() throws {
        XCTAssertThrowsError(try message("PermissionRequest"))
        XCTAssertThrowsError(try message("pre_tool_call"))
        XCTAssertThrowsError(try message("on_tool_start", ["tool_name": "read"]))
        XCTAssertThrowsError(try message("pre_llm_call", ["session_id": " "]))
        XCTAssertThrowsError(try message("on_session_end", ["event": "pre_llm_call"]))
        XCTAssertThrowsError(try message("on_session_end", ["completed": 1, "interrupted": false]))
        XCTAssertThrowsError(try DIBridge.makeMessage(agentType: "hermes", hookType: "Stop", sessionId: "test", stdinData: [:]))
        XCTAssertThrowsError(try HermesPluginConfiguration.files(bridgePath: "di-bridge"))
        XCTAssertThrowsError(try HermesPluginConfiguration.files(bridgePath: "/tmp/bridge\ninvalid"))
        XCTAssertEqual(AgentType.from("Hermes Agent"), .hermes)
    }

    @MainActor
    func testEarlierTurnCannotFinishOrInterruptNewWork() throws {
        let manager = SessionManager()
        manager.handleMessage(try message("pre_llm_call", ["prompt": "first"]))
        manager.handleMessage(try message("pre_llm_call", ["prompt": "second", "turn_id": "turn-2"]))
        let session = try XCTUnwrap(manager.sessions.first)
        manager.handleMessage(try message("on_session_end", ["completed": true, "interrupted": false]))
        XCTAssertEqual(session.status, .active)
        XCTAssertFalse(session.completionNeedsReview)
        manager.handleMessage(try message("on_session_end", ["completed": false, "interrupted": true]))
        XCTAssertEqual(session.status, .active)
        manager.handleMessage(try message("pre_llm_call", ["prompt": "late first"]))
        XCTAssertEqual(session.status, .active)
        XCTAssertEqual(session.prompt, "second")
        XCTAssertFalse(session.completionNeedsReview)
        manager.handleMessage(try message("on_session_end", ["turn_id": "turn-2", "completed": true, "interrupted": false]))
        XCTAssertEqual(session.status, .completed)
    }

    @MainActor
    func testOnlyConfirmedCompletionCanMarkSessionForReview() throws {
        XCTAssertTrue(AppPreferences.isIsolated)
        for (flags, expected) in [
            (["completed": true, "interrupted": false, "failed": false], SessionStatus.completed),
            (["completed": true, "interrupted": true], .idle),
            (["completed": true, "interrupted": false, "failed": true], .error),
            (["completed": false, "interrupted": false], .completionUnconfirmed),
            (["completed": true], .completionUnconfirmed),
            ([:], .completionUnconfirmed)
        ] {
            let manager = SessionManager()
            manager.handleMessage(try message("pre_llm_call", ["prompt": "fixture"]))
            let session = try XCTUnwrap(manager.sessions.first)
            manager.handleMessage(try message("on_session_end", flags))
            XCTAssertEqual(session.status, expected, "\(flags)")
            XCTAssertEqual(session.completionNeedsReview, expected == .completed)
        }
    }

    /// 真实执行生成的 Python 和本次编译的 DIBridge，仅回调参数、Hermes 注册器及接收 socket 为夹具。
    @MainActor
    func testPreparedPluginThroughBridgeToIsolatedSession() throws {
        XCTAssertTrue(AppPreferences.isIsolated)
        // 导出器拒绝符号链接。Foundation 可能把 /private/var 缩写成 /var。
        let temporary = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("hermes-\(UUID())")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let bridge = temporary.appendingPathComponent("测试 'bridge' \"路径\"")
        let output = temporary.appendingPathComponent("plugins")
        XCTAssertThrowsError(try IntegrationSetupArtifacts.prepare(for: .hermes, directory: output, bridgeURL: bridge))
        let binary = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("DIBridge")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { throw XCTSkip("需先构建 DIBridge") }
        try FileManager.default.copyItem(at: binary, to: bridge)
        let artifact = try IntegrationSetupArtifacts.prepare(for: .hermes, directory: output, bridgeURL: bridge)
        XCTAssertEqual(try IntegrationSetupArtifacts.prepare(for: .hermes, directory: output, bridgeURL: bridge), artifact)
        let source = artifact.appendingPathComponent("xisland/__init__.py")
        let manifest = try String(contentsOf: artifact.appendingPathComponent("xisland/plugin.yaml"), encoding: .utf8)
        let script = #"""
        import json, os, runpy, socket, sys, tempfile, threading
        from unittest.mock import patch
        import subprocess
        callbacks = {}
        class Context:
            def register_hook(self, name, fn):
                assert name not in callbacks
                callbacks[name] = fn
        module = runpy.run_path(sys.argv[1])
        module['register'](Context())
        assert set(callbacks) == {'pre_llm_call', 'on_tool_start', 'post_tool_call', 'on_session_end'}
        with patch('subprocess.run') as run:
            callbacks['pre_llm_call'](session_id='')
            callbacks['on_tool_start'](session_id='a', tool_name='read')
            run.assert_not_called()
            started, resume, blocked = threading.Event(), threading.Event(), threading.Event()
            def delayed(*args, **kwargs):
                started.set()
                if not resume.wait(3):
                    blocked.set()
                raise FileNotFoundError()
            run.side_effect = delayed
            assert callbacks['pre_llm_call'](session_id='a', user_message='prompt') is None
            assert started.wait(3)
            resume.set()
            module['_pending'].join()
            assert not blocked.is_set(), 'observer blocked the client'
            run.side_effect = subprocess.TimeoutExpired('bridge', 5)
            assert callbacks['pre_llm_call'](session_id='a', user_message='prompt') is None
            module['_pending'].join()
            assert run.call_count == 2
        with tempfile.TemporaryDirectory(dir='/private/tmp') as folder, socket.socket(socket.AF_UNIX) as sock:
            os.environ['DI_SOCKET_PATH'] = folder + '/fixture.sock'
            sock.bind(os.environ['DI_SOCKET_PATH'])
            sock.listen()
            sock.settimeout(7)
            events = [
                ('pre_llm_call', dict(user_message='好' * 540, model='fixture')),
                ('on_tool_start', dict(tool_name='read', tool_call_id='tool-a')),
                ('on_tool_start', dict(tool_name='read', tool_call_id='tool-b')),
                ('post_tool_call', dict(tool_name='read', tool_call_id='tool-b', status='error')),
                ('post_tool_call', dict(tool_name='read', tool_call_id='tool-a', status='ok')),
                ('on_session_end', dict(completed=True, interrupted=False, failed=False))
            ]
            for event, fields in events:
                assert callbacks[event](session_id='test', turn_id='turn-1', args={'secret':'sentinel'},
                    result='sentinel', conversation_history=['sentinel'], **fields) is None
            for _ in events:
                with sock.accept()[0] as peer:
                    peer.settimeout(4)
                    frame = peer.makefile('rb').readline()
                    assert b'sentinel' not in frame
                    print(frame.decode().strip())
            # Short CLI runs may exit immediately after notifying the observer.
            child = """
        import runpy, sys
        from types import SimpleNamespace
        handlers = {}
        runpy.run_path(sys.argv[1])['register'](SimpleNamespace(register_hook=handlers.__setitem__))
        handlers['pre_llm_call'](session_id='brief', user_message='start')
        handlers['on_session_end'](session_id='brief', completed=True, interrupted=False)
        """
            subprocess.run([sys.executable, '-I', '-B', '-c', child, sys.argv[1]], check=True, timeout=10)
            for name in ['pre_llm_call', 'on_session_end']:
                with sock.accept()[0] as peer:
                    peer.settimeout(4)
                    event = json.loads(peer.makefile('rb').readline())
                    assert event['nativeEvent'] == name
        """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", "-c", script, source.path]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": temporary.path, "CFFIXED_USER_HOME": temporary.path]
        process.currentDirectoryURL = temporary
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let raw = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return XCTFail("隔离 Hermes 回调未完成") }
        let messages = try raw.split(separator: 10).map { try DIProtocol.decode(Data($0)) }
        XCTAssertEqual(messages.map(\.type), [.sessionStart, .toolStart, .toolStart, .toolComplete, .toolComplete, .sessionEnd])
        XCTAssertEqual(messages.first?.prompt?.count, 512)
        XCTAssertEqual(messages.first?.model, "fixture")
        let manager = SessionManager()
        var received: [AgentType] = []
        manager.onIntegrationActivity = { received.append($0) }
        for item in messages {
            XCTAssertEqual(item.sessionId, "hermes-test")
            XCTAssertEqual(item.nativeTurnId, "turn-1")
            XCTAssertEqual(item.agentType, "hermes")
            XCTAssertTrue(manifest.contains("- " + (item.nativeEvent ?? "missing")))
            XCTAssertNil(item.toolInput)
            manager.handleMessage(item)
        }
        let session = try XCTUnwrap(manager.sessions.first)
        XCTAssertEqual(Set(received), [.hermes])
        XCTAssertEqual(session.agentType, .hermes)
        XCTAssertEqual(session.status, .completed)
        XCTAssertEqual(session.events.count, 2)
        XCTAssertTrue(session.events.allSatisfy(\.isComplete))
        XCTAssertEqual(session.events.first { $0.toolCallId == "tool-b" }?.result, "error")
        try Data("local edit".utf8).write(to: source)
        XCTAssertThrowsError(try IntegrationSetupArtifacts.prepare(for: .hermes, directory: output, bridgeURL: bridge))
        XCTAssertEqual(try Data(contentsOf: source), Data("local edit".utf8))
    }
}
