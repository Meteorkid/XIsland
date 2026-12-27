import Darwin
import DIShared
import XCTest
@testable import DIBridge
@testable import XIsland

/// 仅由 Scripts/test-offline-replies.py 显式启用。两个客户端会话使用同一项目和不同标记。
@MainActor
final class OfflineReplyClientTests: XCTestCase {
    private struct Pair: Decodable {
        let first: String
        let second: String
        let turn: String?
    }

    func testOfflineNativePair() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["X_ISLAND_REPLY_PAIR_ROOT"] else {
            throw XCTSkip("需使用隔离的客户端和本机固定响应服务")
        }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let app = try XCTUnwrap(AgentType(rawValue: try XCTUnwrap(env["X_ISLAND_REPLY_AGENT"])))
        guard AppPreferences.isIsolated, DISocketConfig.socketDir == path, !SocketServer.isTestMode,
              env["HOME"] == path, env["CFFIXED_USER_HOME"] == path,
              path.hasPrefix("/private/tmp/xi-native-"), !path.dropFirst("/private/tmp/".count).contains("/"),
              [.codex, .claudeCode, .workBuddy].contains(app), let resolved = realpath(path, nil) else {
            return XCTFail("需要独立临时目录和正式进程校验")
        }
        defer { free(resolved) }
        let wrapper = root.appendingPathComponent("offline-client")
        guard String(cString: resolved) == path, isPrivate(root, type: S_IFDIR), isPrivate(wrapper, type: S_IFREG) else {
            return XCTFail("需要当前用户独占的测试目录与启动器")
        }

        let restarting = env["X_ISLAND_REPLY_RESTART"] == "1"
        let manager = SessionManager()
        let store = SessionPersistenceManager(usesBackgroundWrites: true)
        let history = root.appendingPathComponent("test-history.store")
        guard store.setupContainer(storeURL: history) else { return XCTFail("无法建立隔离存储") }
        manager.persistenceManager = store
        let registry = await Self.registry(for: [app], restored: restarting && app != .codex)
        let server = SocketServer(sessionManager: manager)
        var accepted = 0, completions: [String: Int] = [:]
        manager.onIntegrationActivity = { agent in
            XCTAssertEqual(agent, app)
            if app != .codex { registry.recordActivity(from: agent) }
            accepted += 1
        }
        manager.onTaskAttention = { event in
            if event.kind == .completion { completions[event.sessionID, default: 0] += 1 }
        }
        let decision = env["X_ISLAND_REPLY_DECISION"]
        if !restarting { try prepare(app, root: root, ask: decision != nil) }
        server.start()
        defer { server.stop() }
        try Data().write(to: root.appendingPathComponent(restarting ? "reopened" : "ready"), options: .withoutOverwriting)
        if let decision {
            guard app == .claudeCode && ["allow", "deny"].contains(decision) else { return XCTFail("无效测试指令") }
            try await decideLocalRead(manager, root: root, allow: decision == "allow")
            return
        }
        let request = root.appendingPathComponent("pair.json")
        for _ in 0..<1600 where !FileManager.default.fileExists(atPath: request.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let pair = try JSONDecoder().decode(Pair.self, from: Data(contentsOf: request))
        let folder = root.appendingPathComponent("project").path
        let id = DIQuickReply.sessionID(agent: app.rawValue, nativeID: pair.first)
        let other = DIQuickReply.sessionID(agent: app.rawValue, nativeID: pair.second)
        XCTAssertNotEqual(id, other)
        if restarting {
            for key in app == .codex ? [id] : [id, other] {
                let restored = try XCTUnwrap(store.restoreSession(sessionId: key))
                XCTAssertEqual(restored.agentType, app)
                XCTAssertNil(restored.quickReplyTarget, "重启后不能沿用上次的投递目标")
                if app != .codex { XCTAssertEqual(restored.status, .completed) }
            }
            guard app != .codex else { return }
            for _ in 0..<600 where completions.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            let fresh = try XCTUnwrap(manager.sessions.first { $0.id != id && $0.id != other })
            XCTAssertGreaterThanOrEqual(accepted, 3)
            XCTAssertEqual(fresh.status, .completed)
            XCTAssertEqual(completions, [fresh.id: 1])
            let saved = await manager.drainPersistenceOperations()
            XCTAssertTrue(saved)
            try Data(fresh.id.utf8).write(to: root.appendingPathComponent("new-session"), options: .withoutOverwriting)
            return
        }
        if app == .codex {
            // 原生信任需用户操作。仅为这条真实的离线线程重放两条事件，不写入信任。
            try replayCodexTurn(manager, pair: pair, id: id, folder: folder)
            _ = await manager.drainPersistenceOperations()
        } else {
            for _ in 0..<100 where manager.sessionForNavigation(other)?.quickReplyTarget == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(registry.rows.first { $0.agent == app }?.phase, .connected)
            XCTAssertGreaterThanOrEqual(accepted, 6)
            XCTAssertEqual(manager.sessions.count, 2)
            XCTAssertEqual(manager.sessionForNavigation(other)?.quickReplyTarget?.nativeID, pair.second)
            XCTAssertEqual(completions[id], 1)
            XCTAssertEqual(completions[other], 1)
        }
        let chat = try XCTUnwrap(manager.sessionForNavigation(id))
        let target = try XCTUnwrap(chat.quickReplyTarget)
        XCTAssertEqual(target.nativeID, pair.first)
        XCTAssertEqual(target.directory, folder)
        if app != .codex {
            let reads = chat.events.filter { $0.tool == "Read" && $0.isComplete }
            XCTAssertEqual(reads.count, 1)
            XCTAssertTrue(reads.first?.result?.contains("XI_OFFLINE_FILE") == true)
        }
        let client = QuickReplyCLI(binaries: [app: wrapper],
            environment: ["HOME": path, "CFFIXED_USER_HOME": path, "PATH": "/usr/bin:/bin", "TMPDIR": path], timeout: 26)
        let end = expectation(description: "客户端结束回执")
        let answer = await client.send("XI_TEST_FOLLOW reply only here", to: target,
                                       stillCurrent: { target.matches(chat) }) { success in
            XCTAssertTrue(success)
            end.fulfill()
        }
        XCTAssertEqual(answer, .accepted)
        if answer == .accepted { await fulfillment(of: [end], timeout: 22) }
        if app != .codex {
            for _ in 0..<100 where (completions[id] ?? 0) < 2 {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(completions[id], 2)
            XCTAssertEqual(completions[other], 1)
        }
        let saved = await manager.drainPersistenceOperations()
        XCTAssertTrue(saved)
        let evidence: [String: Any] = [
            "connectedViaNativeActivity": registry.rows.first { $0.agent == app }?.phase == .connected,
            "agent": app.rawValue, "acceptedEvents": accepted, "nativeHooks": app != .codex,
            "completionCounts": [completions[id] ?? 0, completions[other] ?? 0], "receipt": answer == .accepted,
        ]
        try JSONSerialization.data(withJSONObject: evidence).write(to: root.appendingPathComponent("delivery.json"))
    }

    /// 发现列表由隔离目录提供，配置状态不能单独让任意一行显示已接入。
    static func registry(for agents: [AgentType], restored: Bool = false) async -> IntegrationSetupManager {
        let environment = IntegrationSetupManager.Environment(scan: {
            agents.map { agent in
                .init(agent: agent, installed: true, configured: true, fingerprint: "isolated-" + agent.rawValue,
                      appURL: nil, codexBinary: nil, detail: nil, canAutoConfigure: false)
            }
        }, isEnabled: { agents.contains($0) }, configure: { _, _ in XCTFail("禁止写入客户端") },
           prepareTools: { XCTFail("禁止替换正式桥接") }, inspectCodex: { _ in
            XCTFail("禁止探测真实授权")
            return .init(state: .unavailable, fingerprint: nil, configuredCount: 0, trustedCount: 0, reason: nil)
        })
        let registry = IntegrationSetupManager(defaults: AppPreferences.defaults, environment: environment)
        await registry.refresh()
        XCTAssertEqual(registry.rows.contains { agents.contains($0.agent) && $0.phase == .connected }, restored)
        return registry
    }

    private func isPrivate(_ item: URL, type: mode_t, permissions: mode_t = 0o700) -> Bool {
        var entry = stat()
        return lstat(item.path, &entry) == 0 && entry.st_mode & S_IFMT == type && entry.st_uid == getuid()
            && entry.st_mode & 0o777 == permissions && (type != S_IFREG || entry.st_nlink == 1)
    }

    private func decideLocalRead(_ manager: SessionManager, root: URL, allow: Bool) async throws {
        for _ in 0..<400 where !manager.hasInteraction {
            try await Task.sleep(for: .milliseconds(50))
        }
        let session = try XCTUnwrap(manager.sessions.first { $0.pendingPermission != nil })
        let permission = try XCTUnwrap(session.pendingPermission)
        let file = root.appendingPathComponent("project/fixture.txt")
        guard permission.requestingAgent == .claudeCode, permission.tool == "Read", permission.filePath == file.path,
              isPrivate(file, type: S_IFREG, permissions: 0o600),
              try Data(contentsOf: file) == Data("XI_OFFLINE_FILE".utf8) else {
            return XCTFail("拒绝操作非测试文件")
        }
        if allow {
            XCTAssertTrue(manager.approvePermission(session: session, requestID: permission.id))
        } else {
            XCTAssertTrue(permission.canDenyWithReason)
            manager.denyPermission(session: session, requestID: permission.id, message: "XI_TEST_DENIED")
        }
        for _ in 0..<400 where session.status != .completed {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.status, .completed)
        XCTAssertFalse(session.hasPendingInteraction)
        XCTAssertEqual(session.events.contains { $0.result?.contains("XI_OFFLINE_FILE") == true }, allow)
        _ = await manager.drainPersistenceOperations()
        try Data().write(to: root.appendingPathComponent("decision.done"), options: .withoutOverwriting)
    }

    private func prepare(_ agent: AgentType, root: URL, ask: Bool) throws {
        let files = FileManager.default
        let bridge = root.appendingPathComponent("bin/di-bridge")
        try files.createDirectory(at: bridge.deletingLastPathComponent(), withIntermediateDirectories: false)
        let product = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("DIBridge")
        try files.copyItem(at: product, to: bridge)
        if agent == .workBuddy {
            for (name, data) in try WorkBuddyPluginConfiguration.files(bridgePath: bridge.path) {
                let output = root.appendingPathComponent("plugin").appendingPathComponent(name)
                try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: output, options: .withoutOverwriting)
            }
        } else if agent == .claudeCode {
            let profile = try XCTUnwrap(NativeHookProfile.profile(for: agent))
            let url = try XCTUnwrap(profile.configurationURL(homeDirectory: root))
            XCTAssertEqual(url.lastPathComponent, "settings.json")
            guard url.deletingLastPathComponent().standardizedFileURL == root.appendingPathComponent("claude").standardizedFileURL
            else { return XCTFail("不允许写入实际客户端配置") }
            let settings: [String: Any] = ask ? ["permissions": ["ask": ["Read"]]] : [:]
            try JSONSerialization.data(withJSONObject: profile.merging(into: settings, bridgePath: bridge.path))
                .write(to: url, options: .withoutOverwriting)
        }
    }

    private func replayCodexTurn(_ manager: SessionManager, pair: Pair, id: String, folder: String) throws {
        for hook in ["UserPromptSubmit", "Stop"] {
            let payload: [String: Any] = ["session_id": pair.first, "cwd": folder, "turn_id": try XCTUnwrap(pair.turn),
                "hook_event_name": hook, "prompt": "XI_TEST_A", "last_assistant_message": "Local fixture"]
            var event = try DIBridge.makeMessage(agentType: "codex", hookType: hook, sessionId: id, stdinData: payload)
            event.agentType = "codex"
            event.quickReply = DIBridge.resumableTarget(event, payload: payload)
            ClientHookScope.stamp(&event)
            manager.handleMessage(event)
        }
    }
}
