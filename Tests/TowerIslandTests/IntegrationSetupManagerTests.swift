import Foundation
import XCTest
@testable import XIsland

@MainActor
final class IntegrationSetupManagerTests: XCTestCase {
    func testUnsupportedEditionRequiresSetupEvenWhenOldConfigurationExists() async throws {
        let fixture = Fixture(entries: [IntegrationSetupDiscoveryEntry(agent: .trae, installed: true,
            configured: true, fingerprint: "solo", appURL: nil, codexBinary: nil,
            detail: nil, canAutoConfigure: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        XCTAssertEqual(phase(.trae, in: manager), .needsSetup)
        XCTAssertFalse(row(.trae, in: manager)?.canConfigure ?? true)
    }

    func testReadOnlyRefreshDoesNotPrepareOrConfigureClients() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)

        await manager.refresh()

        XCTAssertEqual(phase(.claudeCode, in: manager), .needsConfiguration)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertEqual(fixture.prepareCalls, 0)
        XCTAssertFalse(manager.isRefreshing)
    }

    func testAutomaticPreparationOnlyConfiguresDetectedEnabledSupportedRoutes() async throws {
        let fixture = Fixture(entries: [
            entry(.claudeCode, configured: false),
            entry(.codex, installed: false, configured: false),
            entry(.cursor, configured: false),
            entry(.workBuddy, configured: false),
            entry(.geminiCli),
        ])
        fixture.disabledAgents = [.cursor]
        fixture.successfulConfigurations = [.claudeCode]
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)

        await manager.refresh(prepareAutomatically: true)

        XCTAssertEqual(fixture.configurationCalls, [.claudeCode])
        XCTAssertEqual(fixture.prepareCalls, 1)
        XCTAssertEqual(fixture.scanCalls, 2, "配置完成后应重新扫描实际结果")
        XCTAssertEqual(phase(.claudeCode, in: manager), .waitingForActivity)
        XCTAssertEqual(phase(.codex, in: manager), .notInstalled)
        XCTAssertEqual(phase(.cursor, in: manager), .disabled)
        XCTAssertEqual(phase(.workBuddy, in: manager), .needsSetup)
        XCTAssertTrue(fixture.inspectedBinaries.isEmpty)
    }

    func testAutomaticPreparationWithNoEligibleClientsDoesNotWriteAnything() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, installed: false, configured: false),
                                        entry(.zed, configured: false), entry(.cursor, configured: false)])
        fixture.disabledAgents = [.cursor]
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)

        await manager.refresh(prepareAutomatically: true)

        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertEqual(fixture.prepareCalls, 0)
    }

    func testFailedAutomaticConfigurationIsNotRepeatedForSameFingerprintAfterRestart() async throws {
        let defaults = try makeDefaults()
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false)])
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await manager.refresh(prepareAutomatically: true)
        await manager.refresh(prepareAutomatically: true)
        XCTAssertEqual(phase(.claudeCode, in: manager), .needsConfiguration)

        let restarted = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restarted.refresh(prepareAutomatically: true)

        XCTAssertEqual(fixture.configurationCalls, [.claudeCode])
        XCTAssertEqual(phase(.claudeCode, in: restarted), .needsConfiguration)
    }

    func testAutomaticConfigurationFailureIsVisiblePersistedAndRetryable() async throws {
        let defaults = try makeDefaults()
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false)])
        fixture.configurationDiagnostics[.claudeCode] = "/fixture/config: user-owned entry"
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)

        await manager.refresh(prepareAutomatically: true)

        XCTAssertEqual(phase(.claudeCode, in: manager), .checkFailed)
        XCTAssertTrue(row(.claudeCode, in: manager)?.detail.contains("user-owned entry") == true)

        let restarted = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restarted.refresh(prepareAutomatically: true)
        XCTAssertEqual(fixture.configurationCalls, [.claudeCode])
        XCTAssertEqual(phase(.claudeCode, in: restarted), .checkFailed)
        XCTAssertTrue(row(.claudeCode, in: restarted)?.detail.contains("/fixture/config") == true)

        fixture.disabledAgents = [.claudeCode]
        await restarted.refresh()
        XCTAssertEqual(phase(.claudeCode, in: restarted), .disabled)

        fixture.disabledAgents = []
        let reenabled = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await reenabled.refresh()
        XCTAssertEqual(phase(.claudeCode, in: reenabled), .needsConfiguration)

        fixture.configurationDiagnostics.removeValue(forKey: .claudeCode)
        fixture.successfulConfigurations = [.claudeCode]
        await reenabled.prepareAll()
        XCTAssertEqual(phase(.claudeCode, in: reenabled), .waitingForActivity)
        XCTAssertFalse(row(.claudeCode, in: reenabled)?.detail.contains("user-owned entry") == true)
    }

    func testExplicitConfigureCanRetryAFailedAutomaticAttempt() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh(prepareAutomatically: true)
        fixture.successfulConfigurations = [.claudeCode]

        await manager.configure(.claudeCode)

        XCTAssertEqual(fixture.configurationCalls, [.claudeCode, .claudeCode])
        XCTAssertEqual(phase(.claudeCode, in: manager), .waitingForActivity)
        XCTAssertNil(row(.claudeCode, in: manager)?.lastSeen)
    }

    func testExplicitConfigureDoesNotWriteForMissingManualOrUnknownClients() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, installed: false, configured: false),
                                        entry(.zed, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()

        await manager.configure(.claudeCode)
        await manager.configure(.zed)
        await manager.configure(.cursor)

        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertEqual(fixture.prepareCalls, 0)
    }

    func testRequiredCodexAuthorizationCannotConnectAndPresentedReminderSurvivesRestart() async throws {
        let defaults = try makeDefaults()
        let fixture = Fixture(entries: [entry(.codex)])
        fixture.codexSnapshot = trust(.required)
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        var reminders = 0
        manager.onNeedsAttention = { reminders += 1 }

        await manager.refresh()
        manager.recordActivity(from: .codex)

        XCTAssertEqual(phase(.codex, in: manager), .needsAuthorization)
        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertNil(row(.codex, in: manager)?.lastSeen)
        XCTAssertTrue(manager.hasUnpresentedReminder)
        XCTAssertEqual(reminders, 1)
        manager.markPresented()
        await manager.refresh()
        XCTAssertFalse(manager.hasUnpresentedReminder)
        XCTAssertEqual(reminders, 1)

        let restarted = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restarted.refresh()
        XCTAssertEqual(phase(.codex, in: restarted), .needsAuthorization)
        XCTAssertFalse(restarted.hasUnpresentedReminder)
    }

    func testCodexGrantStillWaitsForActivityBeforeConnecting() async throws {
        let fixture = Fixture(entries: [entry(.codex)])
        fixture.codexSnapshot = trust(.required)
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        manager.markPresented()
        fixture.codexSnapshot = trust(.granted)

        await manager.refresh()

        XCTAssertEqual(phase(.codex, in: manager), .waitingForActivity)
        XCTAssertNil(row(.codex, in: manager)?.lastSeen)
        let receivedAt = Date(timeIntervalSince1970: 1_792_180_800)
        manager.recordActivity(from: .codex, at: receivedAt)
        XCTAssertEqual(phase(.codex, in: manager), .connected)
        XCTAssertEqual(row(.codex, in: manager)?.lastSeen, receivedAt)
        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertFalse(manager.hasUnpresentedReminder)
    }

    func testRevokedCodexAuthorizationClearsOldActivityAndRemindsAgain() async throws {
        let defaults = try makeDefaults()
        let fixture = Fixture(entries: [entry(.codex)])
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await manager.refresh()
        manager.recordActivity(from: .codex)
        manager.markPresented()
        XCTAssertEqual(phase(.codex, in: manager), .connected)
        fixture.codexSnapshot = trust(.required)

        await manager.refresh()

        XCTAssertEqual(phase(.codex, in: manager), .needsAuthorization)
        XCTAssertTrue(manager.hasUnpresentedReminder)
        XCTAssertNil(row(.codex, in: manager)?.lastSeen)
        manager.markPresented()
        fixture.codexSnapshot = trust(.granted)
        let restarted = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restarted.refresh()
        XCTAssertEqual(phase(.codex, in: restarted), .waitingForActivity,
                       "重新授权不能复用撤销前的活动，即使已重启")
        XCTAssertNil(row(.codex, in: restarted)?.lastSeen)
        restarted.recordActivity(from: .codex)
        XCTAssertEqual(phase(.codex, in: restarted), .connected)
    }

    func testConnectedConfigurationAndLastActivityAreRememberedAcrossRestart() async throws {
        for agent in [AgentType.claudeCode, .codex] {
            let defaults = try makeDefaults()
            let fixture = Fixture(entries: [entry(agent)])
            let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
            await manager.refresh()
            let receivedAt = Date(timeIntervalSince1970: 1_792_180_800)
            manager.recordActivity(from: agent, at: receivedAt)

            let restarted = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
            await restarted.refresh(prepareAutomatically: true)

            XCTAssertEqual(phase(agent, in: restarted), .connected, agent.rawValue)
            XCTAssertEqual(row(agent, in: restarted)?.lastSeen, receivedAt, agent.rawValue)
            XCTAssertFalse(restarted.hasUnpresentedReminder, agent.rawValue)
            XCTAssertTrue(fixture.configurationCalls.isEmpty, agent.rawValue)
        }
    }

    func testMCPRegistrationNeedsMCPHandshakeInsteadOfHookActivity() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, mcpRequired: true)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()

        manager.recordActivity(from: .claudeCode)
        XCTAssertEqual(phase(.claudeCode, in: manager), .waitingForActivity)
        XCTAssertNil(row(.claudeCode, in: manager)?.lastSeen)

        manager.recordMCPHandshake(from: .claudeCode,
                                   fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .claudeCode))
        XCTAssertEqual(phase(.claudeCode, in: manager), .connected)
        XCTAssertNotNil(row(.claudeCode, in: manager)?.lastSeen)
    }

    func testRenamedCursorBundleKeepsOneClientIdentityAndItsActualName() async throws {
        let cursor = IntegrationSetupDiscoveryEntry(agent: .cursor, installed: true, configured: true,
            fingerprint: "cursor-config", appURL: URL(fileURLWithPath: "/Applications/Grok Build.app"),
            codexBinary: nil, detail: nil, canAutoConfigure: true)
        let fixture = Fixture(entries: [cursor])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        XCTAssertEqual(manager.rows.filter { $0.agent == .cursor }.map(\.displayName), ["Grok Build (Cursor)"])
        fixture.entries = [entry(.cursor)]
        await manager.refresh()
        XCTAssertEqual(row(.cursor, in: manager)?.displayName, AgentType.cursor.displayName)
    }

    func testMCPHandshakeAloneDoesNotClaimTaskActivity() async throws {
        let fixture = Fixture(entries: [entry(.cursor, mcpRequired: true)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        manager.recordMCPHandshake(from: .cursor,
            fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .cursor))
        let mapOnly = try XCTUnwrap(row(.cursor, in: manager))
        XCTAssertFalse(mapOnly.detail.contains("已收到此配置下的真实活动"))
        XCTAssertFalse(mapOnly.detail.contains("Activity received with this configuration"))
        XCTAssertTrue(mapOnly.detail.contains("MCP"))
        XCTAssertEqual(IntegrationSetupPresentation.rowAction(mapOnly, canPrepareAll: true,
                                                             canPrepareFiles: true), .refresh)
    }

    func testTasksAndMapAreIndependentAcrossOrderRestartAndConfigurationChange() async throws {
        let now = Date(timeIntervalSinceReferenceDate: 812_345_600)
        for tasksFirst in [true, false] {
            let defaults = try makeDefaults()
            let fixture = Fixture(entries: [entry(.cursor, mcpRequired: true)])
            let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
            await manager.refresh()
            let fingerprint = IntegrationSetupManager.expectedMCPFingerprint(for: .cursor)
            if tasksFirst {
                manager.recordActivity(from: .cursor, at: now)
            } else {
                manager.recordMCPHandshake(from: .cursor, fingerprint: fingerprint, at: now)
            }
            let partial = try XCTUnwrap(row(.cursor, in: manager))
            XCTAssertFalse(partial.fullyConnected)
            XCTAssertEqual(partial.channels?.status(language: "zh"), tasksFirst ? "地图待验证" : "任务待验证")
            XCTAssertEqual(partial.channels?.status(language: "en"), tasksFirst ? "Waiting for MCP" : "Waiting for tasks")
            // 不同通道即便在十秒节流窗口内先后到达，也不能互相吞掉。
            let later = now.addingTimeInterval(1)
            if tasksFirst {
                manager.recordMCPHandshake(from: .cursor, fingerprint: fingerprint, at: later)
            } else {
                manager.recordActivity(from: .cursor, at: later)
            }
            let both = try XCTUnwrap(row(.cursor, in: manager))
            XCTAssertTrue(both.fullyConnected)
            XCTAssertEqual(both.channels, IntegrationChannels(task: tasksFirst ? now : later,
                                                            map: tasksFirst ? later : now))
            let restart = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
            await restart.refresh()
            XCTAssertEqual(row(.cursor, in: restart)?.channels, both.channels)
            restart.recordMCPHandshake(from: .cursor, fingerprint: fingerprint, at: now.addingTimeInterval(13))
            XCTAssertEqual(row(.cursor, in: restart)?.channels?.task, both.channels?.task)
            fixture.entries = [entry(.cursor, fingerprint: "new-profile", mcpRequired: true)]
            await restart.refresh()
            let changed = try XCTUnwrap(row(.cursor, in: restart))
            XCTAssertFalse(changed.fullyConnected)
            XCTAssertNil(changed.channels?.task)
            XCTAssertNil(changed.channels?.map)
        }
    }

    func testConnectorHandshakeDoesNotReplaceRealDoubaoActivity() async throws {
        let fixture = Fixture(entries: [entry(.doubaoWork, configured: false)])
        let defaults = try makeDefaults()
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        let fingerprint = IntegrationSetupManager.expectedMCPFingerprint(for: .doubaoWork)
        await manager.refresh()
        manager.recordMCPHandshake(from: .doubaoWork, fingerprint: fingerprint)
        XCTAssertNotEqual(phase(.doubaoWork, in: manager), .connected)
        let task = Date()
        manager.recordActivity(from: .doubaoWork, at: task)
        manager.recordMCPHandshake(from: .doubaoWork, fingerprint: fingerprint, at: task.addingTimeInterval(15))
        let restart = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restart.refresh()
        XCTAssertEqual(phase(.doubaoWork, in: restart), .connected)
        XCTAssertEqual(row(.doubaoWork, in: restart)?.lastSeen, task)
    }

    func testLegacyMCPReceiptsNeverProveTaskDelivery() async throws {
        let defaults = try makeDefaults()
        let legacy = ["cursor", "doubao_work"].reduce(into: [String: [String: Any]]()) { values, key in
            values[key] = ["source": "mcp", "fingerprint": "configuration-v1", "lastSeen": 123456]
        }
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "integrationSetup.v1.observations")
        let fixture = Fixture(entries: [entry(.cursor, mcpRequired: true), entry(.doubaoWork, configured: false)])
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await manager.refresh()
        let cursor = try XCTUnwrap(row(.cursor, in: manager))
        XCTAssertFalse(cursor.fullyConnected)
        XCTAssertNil(cursor.channels?.task)
        XCTAssertNotNil(cursor.channels?.map)
        XCTAssertNotEqual(phase(.doubaoWork, in: manager), .connected)
        fixture.entries = [entry(.cursor, mcpRequired: false)]
        await manager.refresh()
        XCTAssertEqual(phase(.cursor, in: manager), .waitingForActivity)
        manager.recordMCPHandshake(from: .cursor, fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .cursor))
        XCTAssertEqual(phase(.cursor, in: manager), .waitingForActivity)
    }

    func testCodexTaskDoesNotTurnIntoHandshakeOnRefreshAndRevocationClearsBoth() async throws {
        let fixture = Fixture(entries: [entry(.codex, mcpRequired: true)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        let fingerprint = IntegrationSetupManager.expectedMCPFingerprint(for: .codex)
        await manager.refresh()
        manager.recordActivity(from: .codex)
        await manager.refresh()
        XCTAssertEqual(phase(.codex, in: manager), .waitingForActivity)
        XCTAssertNotNil(row(.codex, in: manager)?.channels?.task)
        manager.recordMCPHandshake(from: .codex, fingerprint: fingerprint)
        XCTAssertTrue(try XCTUnwrap(row(.codex, in: manager)).fullyConnected)
        fixture.codexSnapshot = trust(.required)
        await manager.refresh()
        manager.recordMCPHandshake(from: .codex, fingerprint: fingerprint)
        manager.recordActivity(from: .codex)
        XCTAssertEqual(phase(.codex, in: manager), .needsAuthorization)
        XCTAssertNil(row(.codex, in: manager)?.channels)
        fixture.codexSnapshot = trust(.granted)
        await manager.refresh()
        XCTAssertEqual(phase(.codex, in: manager), .waitingForActivity)
        XCTAssertNil(row(.codex, in: manager)?.channels?.task)
        XCTAssertNil(row(.codex, in: manager)?.channels?.map)
    }

    func testDisabledOrCancelledEarlyHandshakeDoesNotRestoreOnNextScan() async throws {
        let fixture = Fixture(entries: [entry(.cursor, mcpRequired: true)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        let fingerprint = IntegrationSetupManager.expectedMCPFingerprint(for: .cursor)
        manager.recordMCPHandshake(from: .cursor, fingerprint: fingerprint)
        manager.shutdown()
        manager.resumeAfterLicenseActivation()
        fixture.disabledAgents = [.cursor]
        manager.recordMCPHandshake(from: .cursor, fingerprint: fingerprint)
        fixture.disabledAgents = []
        await manager.refresh()
        XCTAssertEqual(phase(.cursor, in: manager), .waitingForActivity)
        XCTAssertNil(row(.cursor, in: manager)?.channels?.map)
    }

    func testBundledCopilotGuidanceDoesNotStartLocalHookInstallation() async throws {
        for configured in [false, true] {
            let copilot = IntegrationSetupDiscoveryEntry(agent: .copilot, installed: true, configured: configured,
                fingerprint: "bundled", appURL: URL(fileURLWithPath: "/fixture/VSCode.app"),
                codexBinary: nil, detail: nil, canAutoConfigure: false)
            let fixture = Fixture(entries: [copilot])
            let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
            await manager.refresh(prepareAutomatically: true)
            let setup = try XCTUnwrap(row(.copilot, in: manager))
            XCTAssertEqual(setup.phase, configured ? .waitingForActivity : .needsSetup)
            XCTAssertTrue(setup.detail.contains("Local") && setup.detail.contains("Copilot"))
            XCTAssertFalse(setup.canConfigure)
            XCTAssertTrue(fixture.configurationCalls.isEmpty)
        }
    }

    func testFirstScanPreservesBothChannelsOnlyWithUnchangedEnabledConfiguration() async throws {
        for configured in [true, false] {
            let fixture = Fixture(entries: [entry(.cursor, configured: configured, mcpRequired: true)])
            let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
            manager.recordActivity(from: .cursor)
            manager.recordMCPHandshake(from: .cursor, fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .cursor))
            await manager.refresh()
            XCTAssertEqual(row(.cursor, in: manager)?.fullyConnected, configured)
            fixture.entries = [entry(.cursor, fingerprint: "different", mcpRequired: true)]
            await manager.refresh()
            XCTAssertNil(row(.cursor, in: manager)?.channels?.task)
            XCTAssertNil(row(.cursor, in: manager)?.channels?.map)
        }
    }

    func testImmediateReenableCannotReuseMapEvidenceWithoutAnIntermediateScan() async throws {
        let defaults = try makeDefaults()
        let fixture = Fixture(entries: [entry(.cursor, mcpRequired: true), entry(.workBuddy, configured: false)])
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await manager.refresh()
        manager.recordActivity(from: .workBuddy)
        manager.recordActivity(from: .cursor)
        manager.recordMCPHandshake(from: .cursor, fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .cursor))
        XCTAssertTrue(try XCTUnwrap(row(.cursor, in: manager)).fullyConnected)
        manager.invalidateMapConnections(for: [.cursor])
        XCTAssertFalse(try XCTUnwrap(row(.cursor, in: manager)).fullyConnected)
        let restart = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restart.refresh()
        XCTAssertEqual(row(.cursor, in: restart)?.channels, IntegrationChannels())
        XCTAssertTrue(try XCTUnwrap(row(.workBuddy, in: restart)).fullyConnected)
    }

    func testTurningOffMCPThenEnablingItAgainRequiresNewEvidence() async throws {
        let dual = entry(.cursor, mcpRequired: true)
        let fixture = Fixture(entries: [dual])
        let defaults = try makeDefaults()
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await manager.refresh()
        manager.recordActivity(from: .cursor)
        manager.recordMCPHandshake(from: .cursor, fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .cursor))
        XCTAssertTrue(try XCTUnwrap(row(.cursor, in: manager)).fullyConnected)
        fixture.entries = [entry(.cursor, fingerprint: "only-hooks", mcpRequired: false)]
        await manager.refresh()
        fixture.entries = [dual]
        let restart = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restart.refresh()
        let after = try XCTUnwrap(row(.cursor, in: restart))
        XCTAssertEqual(after.phase, .waitingForActivity)
        XCTAssertNil(after.channels?.task)
        XCTAssertNil(after.channels?.map)
    }

    func testMCPHandshakeArrivingBeforeFirstScanIsNotLost() async throws {
        let fixture = Fixture(entries: [entry(.cursor, mcpRequired: true)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)

        manager.recordMCPHandshake(from: .cursor,
                                   fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .cursor))
        await manager.refresh()

        XCTAssertEqual(phase(.cursor, in: manager), .connected)
    }

    func testEnablingMCPInvalidatesEarlierHookObservation() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        manager.recordActivity(from: .claudeCode)
        XCTAssertEqual(phase(.claudeCode, in: manager), .connected)

        fixture.entries = [entry(.claudeCode, mcpRequired: true)]
        await manager.refresh()

        XCTAssertEqual(phase(.claudeCode, in: manager), .waitingForActivity)
        XCTAssertNil(row(.claudeCode, in: manager)?.lastSeen)
    }

    func testMCPHandshakeIsBoundAndConsumedOnce() async throws {
        let fixture = Fixture(entries: [entry(.cursor, mcpRequired: true)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()

        manager.recordMCPHandshake(from: .cursor, fingerprint: "wrong-definition")
        XCTAssertEqual(phase(.cursor, in: manager), .waitingForActivity)

        manager.recordMCPHandshake(
            from: .cursor,
            fingerprint: IntegrationSetupManager.expectedMCPFingerprint(for: .cursor)
        )
        XCTAssertEqual(phase(.cursor, in: manager), .connected)

        fixture.entries = [entry(.cursor, fingerprint: "configuration-v2", mcpRequired: true)]
        await manager.refresh()

        XCTAssertEqual(phase(.cursor, in: manager), .waitingForActivity)
        XCTAssertNil(row(.cursor, in: manager)?.lastSeen)
    }

    func testChangedConfigurationNeedsNewActivityAndAnotherIntroduction() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        manager.recordActivity(from: .claudeCode)
        manager.markPresented()
        fixture.entries = [entry(.claudeCode, fingerprint: "configuration-v2")]

        await manager.refresh()

        XCTAssertEqual(phase(.claudeCode, in: manager), .waitingForActivity)
        XCTAssertNil(row(.claudeCode, in: manager)?.lastSeen)
        XCTAssertTrue(manager.hasUnpresentedReminder)
        manager.markPresented()
        await manager.refresh()
        XCTAssertFalse(manager.hasUnpresentedReminder)
        manager.recordActivity(from: .claudeCode)
        XCTAssertEqual(phase(.claudeCode, in: manager), .connected)
    }

    func testChangedFailedConfigurationFingerprintAllowsOneNewAutomaticAttempt() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh(prepareAutomatically: true)
        manager.markPresented()
        fixture.entries = [entry(.claudeCode, configured: false, fingerprint: "configuration-v2")]

        await manager.refresh(prepareAutomatically: true)
        await manager.refresh(prepareAutomatically: true)

        XCTAssertEqual(fixture.configurationCalls, [.claudeCode, .claudeCode])
        XCTAssertTrue(manager.hasUnpresentedReminder)
    }

    func testChangedCodexTrustDefinitionRequiresNewAuthorizationReminder() async throws {
        let fixture = Fixture(entries: [entry(.codex)])
        fixture.codexSnapshot = trust(.required)
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        manager.markPresented()
        fixture.codexSnapshot = trust(.required, fingerprint: "hooks-v2")

        await manager.refresh()

        XCTAssertEqual(phase(.codex, in: manager), .needsAuthorization)
        XCTAssertTrue(manager.hasUnpresentedReminder)
        XCTAssertNil(row(.codex, in: manager)?.lastSeen)
    }

    func testUnavailableCodexProbeDoesNotAcceptActivity() async throws {
        let fixture = Fixture(entries: [entry(.codex)])
        fixture.codexSnapshot = trust(.unavailable, fingerprint: nil)
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        manager.recordActivity(from: .codex)

        XCTAssertEqual(phase(.codex, in: manager), .checkFailed)
        XCTAssertNil(row(.codex, in: manager)?.lastSeen)
        fixture.codexSnapshot = trust(.granted)
        await manager.refresh()
        XCTAssertEqual(phase(.codex, in: manager), .waitingForActivity)
        XCTAssertNil(row(.codex, in: manager)?.lastSeen)
    }

    func testUnconfiguredCodexCannotAcceptActivityBeforeAuthorizationIsChecked() async throws {
        let fixture = Fixture(entries: [entry(.codex, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        manager.recordActivity(from: .codex)

        XCTAssertEqual(phase(.codex, in: manager), .needsConfiguration)
        XCTAssertNil(row(.codex, in: manager)?.lastSeen)
        XCTAssertTrue(fixture.inspectedBinaries.isEmpty)
    }

    func testMissingCodexBinaryCannotBypassAuthorizationCheck() async throws {
        let fixture = Fixture(entries: [entry(.codex, hasCodexBinary: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        manager.recordActivity(from: .codex)

        XCTAssertEqual(phase(.codex, in: manager), .checkFailed)
        XCTAssertNil(row(.codex, in: manager)?.lastSeen)
        XCTAssertTrue(fixture.inspectedBinaries.isEmpty)
    }

    func testManualRouteCanConnectFromActivityWithoutAutomaticConfiguration() async throws {
        let fixture = Fixture(entries: [entry(.zed, configured: false), entry(.workBuddy, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh(prepareAutomatically: true)

        for agent in [AgentType.zed, .workBuddy] {
            XCTAssertEqual(phase(agent, in: manager), .needsSetup)
            manager.recordActivity(from: agent)
            XCTAssertEqual(phase(agent, in: manager), .connected)
            XCTAssertNotNil(row(agent, in: manager)?.lastSeen)
        }
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertEqual(fixture.prepareCalls, 1)
        XCTAssertEqual(fixture.artifactCalls, [.workBuddy])
    }

    func testDisabledUnknownAndGLMSourcesCannotRecordActivity() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode), entry(.glm)])
        fixture.disabledAgents = [.claudeCode]
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()

        for agent in [AgentType.claudeCode, .cursor, .glm, .hermes] {
            manager.recordActivity(from: agent)
            XCTAssertNil(row(agent, in: manager)?.lastSeen, agent.rawValue)
        }
        XCTAssertEqual(phase(.claudeCode, in: manager), .disabled)
        XCTAssertEqual(phase(.cursor, in: manager), .notInstalled)
        XCTAssertEqual(phase(.glm, in: manager), .needsSetup)
        XCTAssertEqual(phase(.hermes, in: manager), .notInstalled)
    }

    func testWaitingForFirstActivityIsIntroducedOnlyOnceAcrossRestart() async throws {
        let defaults = try makeDefaults()
        let fixture = Fixture(entries: [entry(.claudeCode)])
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        var reminders = 0
        manager.onNeedsAttention = { reminders += 1 }
        await manager.refresh()
        XCTAssertEqual(phase(.claudeCode, in: manager), .waitingForActivity)
        XCTAssertTrue(manager.hasUnpresentedReminder)
        XCTAssertEqual(reminders, 1)
        manager.markPresented()

        await manager.refresh()
        let restarted = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restarted.refresh()

        XCTAssertEqual(reminders, 1)
        XCTAssertFalse(manager.hasUnpresentedReminder)
        XCTAssertFalse(restarted.hasUnpresentedReminder)
        XCTAssertEqual(phase(.claudeCode, in: restarted), .waitingForActivity)
    }

    func testDismissingDuringCodexProbeRemembersTheFinalStateWithoutPromptingAgain() async throws {
        let defaults = try makeDefaults()
        let fixture = Fixture(entries: [entry(.codex)])
        let required = trust(.required)
        fixture.codexSnapshot = required
        let manager = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await manager.refresh()
        manager.markPresented()
        var reminders = 0
        manager.onNeedsAttention = { reminders += 1 }
        let probeStarted = expectation(description: "Codex 授权检查已开始")
        var pendingProbe: CheckedContinuation<CodexHookTrustSnapshot, Never>?
        defer { pendingProbe?.resume(returning: required) }
        fixture.inspectCodex = { _ in
            await withCheckedContinuation { continuation in
                pendingProbe = continuation
                probeStarted.fulfill()
            }
        }

        let refresh = Task { await manager.refresh() }
        await fulfillment(of: [probeStarted], timeout: 2)
        XCTAssertTrue(manager.isRefreshing)
        manager.markPresented() // 用户在检查结束前关闭接入窗口。
        let continuation = try XCTUnwrap(pendingProbe)
        pendingProbe = nil
        continuation.resume(returning: required)
        await refresh.value

        XCTAssertFalse(manager.isRefreshing)
        XCTAssertEqual(phase(.codex, in: manager), .needsAuthorization)
        XCTAssertFalse(manager.hasUnpresentedReminder)
        XCTAssertEqual(reminders, 0)
        fixture.inspectCodex = nil
        let restarted = IntegrationSetupManager(defaults: defaults, environment: fixture.environment)
        await restarted.refresh()
        XCTAssertFalse(restarted.hasUnpresentedReminder)
    }

    func testRefreshRequestedDuringCodexProbeAppliesChangedEnablementAfterProbeFinishes() async throws {
        let fixture = Fixture(entries: [entry(.codex), entry(.claudeCode)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        let receivedAt = Date(timeIntervalSince1970: 1_792_180_800)
        manager.recordActivity(from: .claudeCode, at: receivedAt)
        manager.markPresented()
        let probeStarted = expectation(description: "并发刷新前 Codex 检查已开始")
        let granted = trust(.granted)
        var pendingProbe: CheckedContinuation<CodexHookTrustSnapshot, Never>?
        var shouldSuspend = true
        defer { pendingProbe?.resume(returning: granted) }
        fixture.inspectCodex = { _ in
            guard shouldSuspend else { return granted }
            shouldSuspend = false
            return await withCheckedContinuation { continuation in
                pendingProbe = continuation
                probeStarted.fulfill()
            }
        }

        let refresh = Task { await manager.refresh() }
        await fulfillment(of: [probeStarted], timeout: 2)
        fixture.disabledAgents.insert(.claudeCode)
        manager.recordActivity(from: .claudeCode, at: receivedAt.addingTimeInterval(60))
        XCTAssertEqual(row(.claudeCode, in: manager)?.lastSeen, receivedAt,
                       "开关关闭后不能再按刷新前的 enabled 状态接受活动")
        await manager.refresh() // 模拟设置开关写入后请求刷新。
        let continuation = try XCTUnwrap(pendingProbe)
        pendingProbe = nil
        continuation.resume(returning: granted)
        await refresh.value

        XCTAssertFalse(manager.isRefreshing)
        XCTAssertGreaterThanOrEqual(fixture.scanCalls, 3, "应在正在进行的检查结束后补做一次扫描")
        XCTAssertEqual(phase(.claudeCode, in: manager), .disabled)
        XCTAssertNil(row(.claudeCode, in: manager)?.lastSeen)
    }

    func testAutomaticManualArtifactsArePreparedWithoutConfiguringOrConnectingClients() async throws {
        let fixture = Fixture(entries: [entry(.workBuddy, configured: false), entry(.kiro, configured: false),
                                        entry(.doubaoWork, configured: false), entry(.hermes, configured: false),
                                        entry(.zed, configured: false),
                                        entry(.claudeCode, installed: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)

        await manager.refresh(prepareAutomatically: true)
        await manager.refresh(prepareAutomatically: true)

        XCTAssertEqual(fixture.artifactCalls, [.workBuddy, .kiro, .doubaoWork, .hermes], "同一运行内已准备的文件不应重复生成")
        XCTAssertEqual(fixture.prepareCalls, 1)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        for agent in [AgentType.workBuddy, .kiro, .doubaoWork, .hermes] {
            XCTAssertEqual(phase(agent, in: manager), .needsSetup)
            XCTAssertEqual(row(agent, in: manager)?.filesReady, true)
            XCTAssertNil(row(agent, in: manager)?.lastSeen)
            let detail = try XCTUnwrap(row(agent, in: manager)?.detail)
            XCTAssertTrue(detail.contains("接入文件已准备") || detail.contains("Setup files are ready"))
        }
    }

    func testDoubaoSetupFilesRetryMissingBridgeAndWaitForRealActivity() async throws {
        let fixture = Fixture(entries: [entry(.doubaoWork, configured: false)])
        var environment = fixture.environment
        let prepareArtifact = environment.prepareArtifact
        var bridgeAvailable = false
        environment.prepareArtifact = { agent in
            guard bridgeAvailable else { throw IntegrationSetupArtifacts.PreparationError.bridgeUnavailable }
            return try await prepareArtifact(agent)
        }
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: environment)
        await manager.refresh()

        let unavailable = await manager.prepareFiles(for: .doubaoWork)
        XCTAssertNil(unavailable)
        let detail = try XCTUnwrap(row(.doubaoWork, in: manager)?.detail)
        XCTAssertTrue(detail.contains("桥接程序缺失") || detail.contains("bridge is missing"))
        bridgeAvailable = true

        let files = await manager.prepareFiles(for: .doubaoWork)
        XCTAssertEqual(files, URL(fileURLWithPath: "/fixture/integrations/doubao_work"))
        XCTAssertEqual(fixture.prepareCalls, 2)
        XCTAssertEqual(phase(.doubaoWork, in: manager), .needsSetup)
        XCTAssertNil(row(.doubaoWork, in: manager)?.lastSeen)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)

        manager.recordActivity(from: .doubaoWork)
        XCTAssertEqual(phase(.doubaoWork, in: manager), .connected)
    }

    func testArtifactPreparationFailureIsVisibleAndCanBeRetriedExplicitly() async throws {
        let fixture = Fixture(entries: [entry(.workBuddy, configured: false)])
        fixture.failedArtifacts = [.workBuddy]
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()

        let failedPreparation = await manager.prepareFiles(for: .workBuddy)
        XCTAssertNil(failedPreparation)

        let failureDetail = try XCTUnwrap(row(.workBuddy, in: manager)?.detail)
        XCTAssertTrue(failureDetail.contains("接入文件未能准备") || failureDetail.contains("Setup files could not be prepared"))
        XCTAssertEqual(phase(.workBuddy, in: manager), .needsSetup)
        await manager.refresh(prepareAutomatically: true)
        XCTAssertEqual(fixture.artifactCalls, [.workBuddy], "失败后不能在自动刷新中不断重复写入")
        fixture.failedArtifacts.remove(.workBuddy)

        let prepared = await manager.prepareFiles(for: .workBuddy)

        XCTAssertEqual(prepared, URL(fileURLWithPath: "/fixture/integrations/workbuddy"))
        XCTAssertEqual(fixture.artifactCalls, [.workBuddy, .workBuddy])
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertNotEqual(row(.workBuddy, in: manager)?.detail, failureDetail)
        XCTAssertEqual(phase(.workBuddy, in: manager), .needsSetup)
        XCTAssertNil(row(.workBuddy, in: manager)?.lastSeen)
    }

    func testMissingDisabledAndUnsupportedManualRoutesDoNotPrepareArtifacts() async throws {
        let fixture = Fixture(entries: [entry(.workBuddy, installed: false, configured: false),
                                        entry(.kiro, configured: false), entry(.zed, configured: false)])
        fixture.disabledAgents = [.kiro]
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)

        await manager.refresh(prepareAutomatically: true)
        for agent in [AgentType.workBuddy, .kiro, .zed] {
            let prepared = await manager.prepareFiles(for: agent)
            XCTAssertNil(prepared)
        }

        XCTAssertTrue(fixture.artifactCalls.isEmpty)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertEqual(fixture.prepareCalls, 0)
    }

    func testPrepareAllRetriesOnlyEnabledMissingConfigurationsAndArtifacts() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false), entry(.cursor),
            entry(.geminiCli, installed: false, configured: false), entry(.qwen, configured: false),
            entry(.workBuddy, configured: false), entry(.kiro, configured: false)])
        fixture.disabledAgents = [.qwen, .kiro]
        fixture.failedArtifacts = [.workBuddy]
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh(prepareAutomatically: true)
        fixture.successfulConfigurations = [.claudeCode]
        fixture.failedArtifacts = []

        await manager.prepareAll()
        await manager.prepareAll()

        XCTAssertEqual(fixture.configurationCalls, [.claudeCode, .claudeCode])
        XCTAssertEqual(fixture.artifactCalls, [.workBuddy, .workBuddy])
        XCTAssertEqual(phase(.claudeCode, in: manager), .waitingForActivity)
        XCTAssertEqual(phase(.qwen, in: manager), .disabled)
        XCTAssertEqual(phase(.workBuddy, in: manager), .needsSetup)
    }

    func testSingleConfigurationDoesNotEnableDisabledOrRewriteConfiguredClient() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false), entry(.cursor)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        fixture.disabledAgents.insert(.claudeCode)
        await manager.configure(.claudeCode)
        await manager.configure(.cursor)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertEqual(fixture.prepareCalls, 0)
    }

    func testPrepareAllIntentSurvivesConcurrentCodexCheck() async throws {
        let fixture = Fixture(entries: [entry(.codex), entry(.claudeCode, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh(prepareAutomatically: true)
        XCTAssertEqual(fixture.configurationCalls, [.claudeCode])
        let started = expectation(description: "Codex check suspended")
        var continuation: CheckedContinuation<CodexHookTrustSnapshot, Never>?
        let granted = trust(.granted)
        fixture.inspectCodex = { _ in
            fixture.inspectCodex = nil
            return await withCheckedContinuation { continuation = $0; started.fulfill() }
        }
        let checking = Task { await manager.refresh() }
        await fulfillment(of: [started], timeout: 2)
        fixture.successfulConfigurations.insert(.claudeCode)
        await manager.prepareAll()
        try XCTUnwrap(continuation).resume(returning: granted)
        await checking.value
        XCTAssertEqual(fixture.configurationCalls, [.claudeCode, .claudeCode])
        XCTAssertEqual(phase(.claudeCode, in: manager), .waitingForActivity)
    }

    func testArtifactDefinitionChangeInvalidatesSuccessAndFailureCaches() async throws {
        for fails in [false, true] {
            let fixture = Fixture(entries: [entry(.workBuddy, configured: false, fingerprint: "v1")])
            fixture.failedArtifacts = fails ? [.workBuddy] : []
            let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
            await manager.refresh(prepareAutomatically: true)
            fixture.entries = [entry(.workBuddy, configured: false, fingerprint: "v2")]
            fixture.failedArtifacts = []
            await manager.refresh(prepareAutomatically: true)
            XCTAssertEqual(fixture.artifactCalls, [.workBuddy, .workBuddy])
            XCTAssertEqual(phase(.workBuddy, in: manager), .needsSetup)
        }
    }

    func testVisiblePanelMonitorsTrustWithoutWritingConfigurationAndStopsWhenClosed() async throws {
        let fixture = Fixture(entries: [entry(.codex)])
        fixture.codexSnapshot = trust(.required)
        let waiting = expectation(description: "Waiting between checks")
        var wake: CheckedContinuation<Void, Error>?
        var environment = fixture.environment
        var waits = 0
        environment.waitForRecheck = {
            waits += 1
            if waits == 1 {
                try await withCheckedThrowingContinuation { wake = $0; waiting.fulfill() }
            } else { throw CancellationError() }
        }
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: environment)
        manager.beginMonitoring()
        manager.beginMonitoring()
        await fulfillment(of: [waiting], timeout: 2)
        XCTAssertEqual(fixture.inspectedBinaries.count, 1, "重复显示不能启动并行轮询")
        XCTAssertEqual(phase(.codex, in: manager), .needsAuthorization)
        fixture.codexSnapshot = trust(.granted)
        let updated = expectation(description: "Automatic authorization refresh")
        fixture.inspectCodex = { _ in updated.fulfill(); return fixture.codexSnapshot }
        try XCTUnwrap(wake).resume()
        await fulfillment(of: [updated], timeout: 2)
        await Task.yield()
        XCTAssertEqual(phase(.codex, in: manager), .waitingForActivity)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertEqual(fixture.prepareCalls, 0)
        manager.endMonitoring()
        manager.shutdown()
        XCTAssertFalse(manager.isPresented)
    }

    func testClosingPanelDoesNotStartAnotherCheckAfterDelay() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode)])
        var wake: CheckedContinuation<Void, Error>?
        let waiting = expectation(description: "Monitoring delay")
        var environment = fixture.environment
        environment.waitForRecheck = {
            try await withCheckedThrowingContinuation { wake = $0; waiting.fulfill() }
        }
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: environment)
        manager.beginMonitoring()
        await fulfillment(of: [waiting], timeout: 2)
        let scans = fixture.scanCalls
        manager.endMonitoring()
        manager.markPresented()
        try XCTUnwrap(wake).resume()
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(fixture.scanCalls, scans)
        XCTAssertFalse(manager.hasUnpresentedReminder)
        manager.shutdown()
    }

    func testCancelledPreparationDoesNotReadOrWriteClientConfiguration() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false), entry(.workBuddy, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        let prepare = Task { await manager.prepareAll() }
        prepare.cancel()
        await prepare.value
        XCTAssertEqual(fixture.scanCalls, 0)
        XCTAssertEqual(fixture.prepareCalls, 0)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertTrue(fixture.artifactCalls.isEmpty)

        let configure = Task { await manager.configure(.claudeCode) }
        configure.cancel()
        await configure.value
        XCTAssertEqual(fixture.scanCalls, 0)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
    }

    func testRecheckKeepsTheLastKnownRowUntilTheSameDefinitionReturns() async throws {
        let fixture = Fixture(entries: [entry(.codex)])
        fixture.codexSnapshot = trust(.required)
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        await manager.refresh()
        let started = expectation(description: "Recheck started")
        var pending: CheckedContinuation<CodexHookTrustSnapshot, Never>?
        fixture.inspectCodex = { _ in
            await withCheckedContinuation { pending = $0; started.fulfill() }
        }
        let recheck = Task { await manager.refresh() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(manager.isRefreshing)
        XCTAssertEqual(phase(.codex, in: manager), .needsAuthorization)
        try XCTUnwrap(pending).resume(returning: trust(.granted))
        await recheck.value
        XCTAssertEqual(phase(.codex, in: manager), .waitingForActivity)
    }

    func testShutdownPreventsAlreadyQueuedUserPreparationFromWriting() async throws {
        let fixture = Fixture(entries: [entry(.claudeCode, configured: false)])
        let manager = IntegrationSetupManager(defaults: try makeDefaults(), environment: fixture.environment)
        let pending = Task { await manager.prepareAll() }
        manager.shutdown()
        await pending.value
        manager.beginMonitoring()
        XCTAssertFalse(manager.isPresented)
        XCTAssertEqual(fixture.scanCalls, 0)
        XCTAssertTrue(fixture.configurationCalls.isEmpty)
        XCTAssertEqual(fixture.prepareCalls, 0)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "dev.xisland.tests.integration-manager.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func row(_ agent: AgentType, in manager: IntegrationSetupManager) -> IntegrationSetupRow? {
        manager.rows.first { $0.agent == agent }
    }

    private func phase(_ agent: AgentType, in manager: IntegrationSetupManager) -> IntegrationSetupPhase? {
        row(agent, in: manager)?.phase
    }

    private func entry(_ agent: AgentType, installed: Bool = true, configured: Bool = true,
                       fingerprint: String = "configuration-v1", hasCodexBinary: Bool = true,
                       mcpRequired: Bool = false) -> IntegrationSetupDiscoveryEntry {
        IntegrationSetupDiscoveryEntry(agent: agent, installed: installed, configured: configured,
            fingerprint: fingerprint, appURL: nil,
            codexBinary: agent == .codex && hasCodexBinary ? URL(fileURLWithPath: "/fixture/codex") : nil,
            detail: "Isolated integration fixture",
            canAutoConfigure: IntegrationSetupDescriptor.descriptor(for: agent, language: "en").canAutoConfigure,
            mcpRequired: mcpRequired)
    }

    private func trust(_ state: CodexHookTrustSnapshot.State, fingerprint: String? = "hooks-v1") -> CodexHookTrustSnapshot {
        CodexHookTrustSnapshot(state: state, fingerprint: fingerprint, configuredCount: 12,
                              trustedCount: state == .granted ? 12 : 0, reason: nil)
    }

    @MainActor
    private final class Fixture {
        var entries: [IntegrationSetupDiscoveryEntry]
        var disabledAgents: Set<AgentType> = []
        var successfulConfigurations: Set<AgentType> = []
        var codexSnapshot = CodexHookTrustSnapshot(state: .granted, fingerprint: "hooks-v1",
                                                  configuredCount: 12, trustedCount: 12, reason: nil)
        var configurationCalls: [AgentType] = []
        var prepareCalls = 0
        var scanCalls = 0
        var inspectedBinaries: [URL] = []
        var inspectCodex: ((URL) async -> CodexHookTrustSnapshot)?
        var artifactCalls: [AgentType] = []
        var failedArtifacts: Set<AgentType> = []
        var configurationDiagnostics: [AgentType: String] = [:]

        private enum ArtifactError: Error { case preparationFailed }

        init(entries: [IntegrationSetupDiscoveryEntry]) { self.entries = entries }

        var environment: IntegrationSetupManager.Environment {
            .init(scan: {
                self.scanCalls += 1
                return self.entries
            }, isEnabled: { !self.disabledAgents.contains($0) }, configure: { entry, _ in
                let agent = entry.agent
                self.configurationCalls.append(agent)
                guard self.successfulConfigurations.contains(agent),
                      let index = self.entries.firstIndex(where: { $0.agent == agent }) else { return }
                let previous = self.entries[index]
                self.entries[index] = IntegrationSetupDiscoveryEntry(agent: previous.agent,
                    installed: previous.installed, configured: true, fingerprint: previous.fingerprint + ":ready",
                    appURL: previous.appURL, codexBinary: previous.codexBinary,
                    detail: previous.detail, canAutoConfigure: previous.canAutoConfigure,
                    mcpRequired: previous.mcpRequired)
            }, configurationDiagnostic: { entry in
                self.configurationDiagnostics[entry.agent]
            }, prepareTools: {
                self.prepareCalls += 1
            }, inspectCodex: {
                self.inspectedBinaries.append($0)
                if let inspectCodex = self.inspectCodex { return await inspectCodex($0) }
                return self.codexSnapshot
            }, prepareArtifact: { agent in
                self.artifactCalls.append(agent)
                if self.failedArtifacts.contains(agent) { throw ArtifactError.preparationFailed }
                return URL(fileURLWithPath: "/fixture/integrations/\(agent.rawValue)")
            })
        }
    }
}
