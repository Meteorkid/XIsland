import AppKit
import DIShared
import XCTest
@testable import DIBridge
@testable import XIsland

@MainActor
final class MuseIntegrationTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root.appendingPathComponent("XIsland-Muse", isDirectory: true)
    }

    private func entry(_ app: URL?) throws -> IntegrationSetupDiscoveryEntry {
        let env = IntegrationSetupDiscovery.Environment(
            homeDirectory: URL(fileURLWithPath: "/fixture"), path: "/fixture/bin",
            applicationURL: { $0 == "com.meta.endo" ? app : nil },
            isExecutable: { $0.lastPathComponent == "muse" }, extensionIDs: [], hasConfiguration: { _ in true })
        return try XCTUnwrap(IntegrationSetupDiscovery.scan(environment: env).first { $0.agent == .muse })
    }

    func testDetectionUsesTheDesktopBundleAndNotTheMuseCodeCommand() throws {
        let missing = try entry(nil)
        XCTAssertFalse(missing.installed)
        let url = URL(fileURLWithPath: "/Applications/Muse.app")
        let found = try entry(url)
        XCTAssertEqual(found.appURL, url)
        XCTAssertTrue(found.installed)
        XCTAssertFalse(found.configured)
        XCTAssertFalse(found.canAutoConfigure)
        XCTAssertFalse(found.mcpRequired)
        XCTAssertTrue(IntegrationSetupDiscovery.automaticAgents(in: [found], requested: nil).isEmpty)
        XCTAssertNil(NativeHookProfile.profile(for: .muse))
        XCTAssertTrue(ZeroConfigManager.usesExternalIntegration(.muse))
        XCTAssertEqual(AgentType.from("Muse"), .muse)
        XCTAssertEqual(AgentType.from("com.meta.endo"), .muse)
        XCTAssertNotEqual(AgentType.from("Muse Code"), .muse)
        XCTAssertEqual(AgentMascotFamily.forAgent(.muse), .petal)
        XCTAssertEqual(TerminalApp.forAgent(.muse)?.bundleIds, [MuseTaskReport.bundleID])
        let snap = TerminalJumpManager.SessionSnapshot(id: "muse-a12345", agentType: .muse,
            terminal: "iTerm", workingDirectory: "/unrelated", termSessionId: "tmux:1",
            windowNumber: nil, title: "A task")
        XCTAssertEqual(TerminalJumpManager.plan(for: snap), .project(.muse, nil, ""))
    }

    func testLocalLaunchServicesDiscoveryWhenInstalled() throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MuseTaskReport.bundleID),
              let bundle = Bundle(url: url) else { throw XCTSkip("未安装 Meta Muse 桌面版") }
        XCTAssertEqual(bundle.bundleIdentifier, "com.meta.endo")
        let result = try entry(url)
        XCTAssertTrue(result.installed)
        XCTAssertFalse(result.configured)
        print("Muse via LaunchServices:", bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
              "installed=\(result.installed) configured=\(result.configured)")
    }

    /// 仅在显式提供空白测试目录时监听一次。文件本身不能证明写入方，需与用户在 Muse 内的操作核对。
    func testManualMuseDesktopReport() async throws {
        guard let path = ProcessInfo.processInfo.environment["X_ISLAND_TEST_MUSE_INBOX"] else {
            throw XCTSkip("需要用户在 Muse 桌面端执行一次独立的文件上报测试")
        }
        guard AppPreferences.isIsolated, path.hasPrefix("/private/tmp/XIsland-Muse-Test."),
              !path.dropFirst("/private/tmp/XIsland-Muse-Test.".count).contains("/"),
              try FileManager.default.contentsOfDirectory(atPath: path).isEmpty else {
            return XCTFail("需指定空白临时测试目录")
        }
        let app = try XCTUnwrap(NSWorkspace.shared.urlForApplication(withBundleIdentifier: MuseTaskReport.bundleID))
        let found = try entry(app)
        let suite = "dev.xisland.tests.muse." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = URL(fileURLWithPath: path).appendingPathComponent("XIsland-Muse", isDirectory: true)
        var environment = IntegrationSetupManager.Environment.isolated
        environment.museDirectory = directory
        environment.isEnabled = { $0 == .muse }
        environment.scan = { [found] }
        let manager = IntegrationSetupManager(defaults: defaults, environment: environment)
        let sessions = SessionManager()
        defer { manager.shutdown() }
        let received = expectation(description: "Muse test report")
        manager.onMuseReport = { report in
            guard report.task == "musecheck01", report.sequence == 1,
                  report.title == "Muse 接入测试", report.state == .completed else { return }
            sessions.handleMuseReport(report)
            received.fulfill()
        }
        sessions.onIntegrationActivity = { [weak manager] in manager?.recordActivity(from: $0) }
        await manager.refresh()
        let ready = await manager.prepareFiles(for: .muse)
        XCTAssertEqual(ready, directory)
        guard ready == directory else { return }
        await fulfillment(of: [received], timeout: 600)
        XCTAssertEqual(sessions.sessions.first?.status, .completed)
        XCTAssertEqual(manager.rows.first { $0.agent == .muse }?.phase, .connected)
    }

    func testOnlyWellFormedStatusFilesCanProduceReports() throws {
        let valid = Data(#"{"title":"周报","state":"running"}"#.utf8)
        let report = try XCTUnwrap(MuseTaskReport.decode(name: "abc123.1.json", data: valid))
        XCTAssertEqual(report.sessionID, "muse-abc123")
        XCTAssertEqual(report.sequence, 1)
        XCTAssertEqual(report.state, .running)
        for name in ["../abc123.1.json", "abc123.01.json", "abc123.0.json", "abc123.1000000.json",
                     "abc123.-1.json", "abc123.json", ".abc123.1.json", "ab.1.json", "abc123.1.log",
                     "abc123.1.json.download", "ABC123.1.json", "a b c d.1.json"] {
            XCTAssertNil(MuseTaskReport.decode(name: name, data: valid), name)
        }
        for json in ["{}", "[]", #"{"title":"  ","state":"waiting"}"#,
                     #"{"title":"a\nb","state":"running"}"#, #"{"title":"test","state":"allow"}"#,
                     #"{"title":"test","state":"approval","command":"fixture"}"#,
                     #"{"title":"test","state":"completed","approved":true}"#,
                     String(repeating:" ", count: 2_049) + String(decoding: valid, as: UTF8.self)] {
            XCTAssertNil(MuseTaskReport.decode(name: "abc123.1.json", data: Data(json.utf8)))
        }
        for chinese in [true, false] {
            let instructions = MuseTaskReport.instructions(chinese: chinese)
            XCTAssertTrue(instructions.contains("XIsland-Muse"))
            XCTAssertTrue(instructions.contains("abc123def456.1.json"))
            for status in ["running", "waiting", "approval", "completed", "failed"] {
                XCTAssertTrue(instructions.contains(status))
            }
        }
    }

    func testApprovalIsOnlyAnObservationAndCannotInjectACommandOrAnswer() throws {
        let manager = SessionManager()
        let sessionID = "muse-abc123"
        var spoof = DIMessage(type: .permissionRequest, sessionId: sessionID)
        spoof.agentType = "muse"
        manager.handlePermissionRequest(spoof) { _ in XCTFail("Muse 报告绝不能带来审批决定") }
        spoof.type = .sessionStart
        manager.handleMessage(spoof)
        XCTAssertTrue(manager.sessions.isEmpty)
        XCTAssertThrowsError(try DIBridge.makeMessage(agentType: "muse", hookType: "PermissionRequest",
            sessionId: sessionID, stdinData: ["tool_name":"Bash"]))
        for (index, state) in [MuseTaskReport.State.running, .waiting, .approval, .running, .completed].enumerated() {
            manager.handleMuseReport(.init(task: "abc123", sequence: index + 1, title: "整理报告", state: state))
            let session = try XCTUnwrap(manager.sessions.first)
            XCTAssertEqual(session.id, sessionID)
            XCTAssertEqual(session.agentType, .muse)
            XCTAssertEqual(session.status, state.sessionStatus)
            XCTAssertEqual(session.prompt, "整理报告")
            XCTAssertTrue(session.agentResponse.isEmpty)
            XCTAssertTrue(session.events.isEmpty)
            XCTAssertFalse(session.hasPendingInteraction)
        }
        XCTAssertTrue(manager.sessions[0].completionNeedsReview)
        manager.handleMuseReport(.init(task: "abc123", sequence: 8, title: "迟到", state: .running))
        XCTAssertEqual(manager.sessions.first?.status, .completed)
        manager.handleMuseReport(.init(task: "abc124", sequence: 1, title: "失败", state: .failed))
        XCTAssertEqual(manager.sessions.count, 2)
        XCTAssertEqual(manager.sessions.first(where: { $0.id == "muse-abc124" })?.status, .error)
    }

    func testSetupRequiresOptInAndOnlyNewReportsConfirmActivity() async throws {
        let directory = try folder()
        let found = try entry(URL(fileURLWithPath: "/Applications/Muse.app"))
        let suite = "dev.xisland.tests.muse." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sessions = SessionManager()
        let env = IntegrationSetupManager.Environment(scan: { [found] }, isEnabled: { _ in true },
            configure: { _, _ in XCTFail("Muse 不应自动写 hooks") },
            prepareTools: { XCTFail("文件通道不应安装命令行工具") },
            inspectCodex: { _ in throwawaySnapshot() }, museDirectory: directory)
        let manager = IntegrationSetupManager(defaults: defaults, environment: env)
        defer { manager.shutdown() }
        manager.onMuseReport = { sessions.handleMuseReport($0) }
        sessions.onIntegrationActivity = { [weak manager] in manager?.recordActivity(from: $0) }
        func row() throws -> IntegrationSetupRow { try XCTUnwrap(manager.rows.first { $0.agent == .muse }) }
        await manager.refresh(prepareAutomatically: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(try row().phase, .needsSetup)
        XCTAssertEqual(try IntegrationSetupPresentation.rowAction(row(), canPrepareAll: true, canPrepareFiles: true),
                       .prepareFiles(.muse))
        manager.recordActivity(from: .muse)
        XCTAssertNotEqual(try row().phase, .connected)
        let url = await manager.prepareFiles(for: .muse)
        XCTAssertEqual(url, directory)
        XCTAssertTrue(try row().filesReady)
        manager.recordMCPHandshake(from: .muse, fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .muse))
        XCTAssertEqual(try row().phase, .needsSetup)
        XCTAssertEqual(try IntegrationSetupPresentation.rowAction(row(), canPrepareAll: true, canPrepareFiles: true),
                       .openClient(.muse))
        let first = directory.appendingPathComponent("sample01.1.json")
        try Data(#"{"title":"整理周报","state":"running"}"#.utf8).write(to: first, options: .atomic)
        try await waitUntil { sessions.sessions.first?.status == .active }
        XCTAssertEqual(try row().phase, .connected)
        let done = directory.appendingPathComponent("sample01.2.json")
        try Data(#"{"title":"整理周报","state":"completed"}"#.utf8).write(to: done, options: .atomic)
        try await waitUntil { sessions.sessions.first?.status == .completed }
        XCTAssertTrue(try XCTUnwrap(sessions.sessions.first).completionNeedsReview)
        XCTAssertEqual(sessions.sessions.count, 1)
        manager.shutdown()
        try Data(#"{"title":"不重放","state":"running"}"#.utf8)
            .write(to: directory.appendingPathComponent("skipped1.1.json"))
        manager.resumeAfterLicenseActivation()
        await manager.refresh()
        XCTAssertTrue(try row().filesReady)
        XCTAssertEqual(try row().phase, .needsSetup)
        try Data(#"{"title":"新任务","state":"waiting"}"#.utf8)
            .write(to: directory.appendingPathComponent("sample02.1.json"))
        try await waitUntil { sessions.sessions.count == 2 }
        XCTAssertFalse(sessions.sessions.contains { $0.id == "muse-skipped1" })
        XCTAssertEqual(sessions.sessions.first { $0.id == "muse-sample02" }?.status, .waitingAnswer)
        try FileManager.default.moveItem(at: directory, to: directory.deletingLastPathComponent().appendingPathComponent("moved"))
        try await waitUntil { (try? row().filesReady) == false }
        XCTAssertNotEqual(try row().phase, .connected)
        XCTAssertTrue(try row().detail.contains("XIsland-Muse"))
    }

    func testExistingFilesLinksAndDuplicateSequencesAreIgnored() async throws {
        let dir = try folder()
        let first = try MuseReportMonitor(directory: dir, create: true) { _ in }
        first.stop()
        let content = Data(#"{"title":"临时任务","state":"running"}"#.utf8)
        try content.write(to: dir.appendingPathComponent("already1.4.json"))
        var seen: [MuseTaskReport] = []
        let monitor = try MuseReportMonitor(directory: dir, create: false) { event in
            if case .reports(let reports) = event { seen += reports }
        }
        defer { monitor.stop() }
        let original = dir.deletingLastPathComponent().appendingPathComponent("outside.json")
        try content.write(to: original)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("linked12.1.json"), withDestinationURL: original)
        try FileManager.default.linkItem(at: original, to: dir.appendingPathComponent("linked13.1.json"))
        try content.write(to: dir.appendingPathComponent("already1.2.json"))
        try Data(count: 2050).write(to: dir.appendingPathComponent("largefile.1.json"))
        try Data("{}".utf8).write(to: dir.appendingPathComponent("invalid1.1.json"))
        try content.write(to: dir.appendingPathComponent("current1.2.json"))
        try await waitUntil { !seen.isEmpty }
        XCTAssertEqual(seen.map(\.task), ["current1"])
        let done = Data(#"{"title":"完成","state":"completed"}"#.utf8)
        try done.write(to: dir.appendingPathComponent("current1.1.json"))
        try done.write(to: dir.appendingPathComponent("current1.2.json"), options: .atomic)
        try done.write(to: dir.appendingPathComponent("current1.3.json"))
        try await waitUntil { seen.count >= 2 }
        try content.write(to: dir.appendingPathComponent("current1.4.json"))
        try content.write(to: dir.appendingPathComponent("another1.1.json"))
        try await waitUntil { seen.count >= 3 }
        XCTAssertEqual(seen.map(\.task), ["current1", "current1", "another1"])
        XCTAssertEqual(seen.map(\.sequence), [2,3,1])
        XCTAssertEqual(seen.map(\.state), [.running,.completed,.running])
    }

    func testDisableStopsReceivingAndCannotResumeUntilOptedInAgain() async throws {
        let directory = try folder()
        let found = try entry(URL(fileURLWithPath: "/Applications/Muse.app"))
        let suite = "dev.xisland.tests.muse." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let sessions = SessionManager()
        var env = IntegrationSetupManager.Environment.isolated
        env.museDirectory = directory
        env.scan = { [found] }
        env.isEnabled = { ZeroConfigManager.isAutoConfigEnabled(for: $0, defaults: prefs) }
        let manager = IntegrationSetupManager(defaults: prefs, environment: env)
        defer { manager.shutdown() }
        manager.onMuseReport = { sessions.handleMuseReport($0) }
        manager.onMuseStopped = { sessions.endMuseObservation() }
        sessions.onIntegrationActivity = { [weak manager] in manager?.recordActivity(from: $0) }
        await manager.refresh()
        _ = await manager.prepareFiles(for: .muse)
        let json = Data(#"{"title":"等待操作","state":"approval"}"#.utf8)
        try json.write(to: directory.appendingPathComponent("active123.1.json"))
        try await waitUntil { sessions.sessions.first?.status == .waitingPermission }
        // 切换两次之间不等待 UI 扫描，旧监听也必须立即停下。
        manager.setMuseEnabled(false)
        XCTAssertEqual(manager.rows.first { $0.agent == .muse }?.phase, .disabled)
        XCTAssertEqual(sessions.sessions.first?.status, .observationUnavailable)
        XCTAssertNotNil(sessions.sessions.first?.observationEndedAt)
        try json.write(to: directory.appendingPathComponent("blocked12.1.json"))
        manager.setMuseEnabled(true)
        XCTAssertEqual(manager.rows.first { $0.agent == .muse }?.filesReady, false)
        await manager.refresh(prepareAutomatically: true)
        let row = try XCTUnwrap(manager.rows.first { $0.agent == .muse })
        XCTAssertFalse(row.filesReady)
        XCTAssertEqual(row.phase, .needsSetup)
        _ = await manager.prepareFiles(for: .muse)
        try json.write(to: directory.appendingPathComponent("current12.1.json"))
        try await waitUntil { sessions.sessions.count == 2 }
        XCTAssertFalse(sessions.sessions.contains { $0.id == "muse-blocked12" })
        XCTAssertTrue(sessions.sessions.contains { $0.id == "muse-current12" })
    }

    func testInterruptedTaskRestoresFromDiskWhenFirstReportIsTerminal() throws {
        for state in [MuseTaskReport.State.completed, .failed] {
            let history = SessionPersistenceManager()
            let store = try folder().deletingLastPathComponent().appendingPathComponent("history.store")
            XCTAssertTrue(history.setupContainer(storeURL: store))
            let first = SessionManager()
            first.persistenceManager = history
            first.handleMuseReport(.init(task: "musejob1", sequence: 1, title: "任务", state: .running))
            first.suspendForLicense()
            XCTAssertEqual(first.sessions.first?.status, .observationUnavailable)
            XCTAssertNotNil(first.sessions.first?.observationEndedAt)
            XCTAssertEqual(try history.sessionState(sessionId: "muse-musejob1")?.status, .observationUnavailable)
            let restored = SessionManager()
            restored.persistenceManager = history
            var observed: [AgentType] = []
            restored.onIntegrationActivity = { observed.append($0) }
            restored.handleMuseReport(.init(task: "musejob1", sequence: 2, title: "任务", state: state))
            XCTAssertEqual(restored.sessions.count, 1)
            XCTAssertEqual(restored.sessions.first?.status, state.sessionStatus)
            XCTAssertNil(restored.sessions.first?.observationEndedAt)
            XCTAssertEqual(observed, [.muse])
            restored.handleAppTerminated(bundleId: MuseTaskReport.bundleID)
            XCTAssertEqual(restored.sessions.first?.status, state.sessionStatus)
            XCTAssertEqual(try history.sessionState(sessionId: "muse-musejob1")?.status, state.sessionStatus)
        }
    }

    func testWaitingMuseTaskCanFinishAfterMonitorRestarts() throws {
        let manager = SessionManager()
        var observed: [AgentType] = []
        manager.onIntegrationActivity = { observed.append($0) }
        manager.handleMuseReport(.init(task: "musejob1", sequence: 1, title: "任务", state: .waiting))
        manager.endMuseObservation()
        XCTAssertNotNil(manager.sessions.first?.observationEndedAt)
        manager.handleMuseReport(.init(task: "musejob1", sequence: 2, title: "任务", state: .completed))
        XCTAssertEqual(manager.sessions.first?.status, .completed)
        XCTAssertEqual(observed, [.muse, .muse])
        XCTAssertNil(manager.sessions.first?.observationEndedAt)
    }

    func testTerminalReportWinsBurstAndSlowWritesAreRetried() async throws {
        let dir = try folder()
        var seen = [MuseTaskReport]()
        let monitor = try MuseReportMonitor(directory: dir, create: true) { event in
            if case .reports(let batch) = event { seen += batch }
        }
        defer { monitor.stop() }
        let running = Data(#"{"title":"测试","state":"running"}"#.utf8)
        let done = Data(#"{"title":"测试","state":"completed"}"#.utf8)
        try running.write(to: dir.appendingPathComponent("burst123.3.json"))
        try done.write(to: dir.appendingPathComponent("burst123.2.json"))
        try running.write(to: dir.appendingPathComponent("burst123.1.json"))
        let slow = dir.appendingPathComponent("slowly12.1.json")
        try Data().write(to: slow)
        try await waitUntil { seen.count == 1 }
        XCTAssertEqual(seen.map(\.state), [.completed])
        try running.write(to: slow)
        try await waitUntil { seen.count == 2 }
        XCTAssertEqual(seen.map(\.task), ["burst123", "slowly12"])
    }

    func testNoSilentClaimOfUnrelatedDirectory() throws {
        let dir = try folder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let user = dir.appendingPathComponent("user")
        try Data("personal".utf8).write(to: user)
        XCTAssertThrowsError(try MuseReportMonitor(directory: dir, create: true) { _ in })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["user"])
        let second = try folder()
        try FileManager.default.createSymbolicLink(at: second, withDestinationURL: dir)
        XCTAssertThrowsError(try MuseReportMonitor(directory: second, create: true) { _ in })
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("等待文件上报超时")
    }
}

private func throwawaySnapshot() -> CodexHookTrustSnapshot {
    XCTFail("无需检查其他客户端")
    return .init(state: .unavailable, fingerprint: nil, configuredCount: 0, trustedCount: 0, reason: nil)
}
