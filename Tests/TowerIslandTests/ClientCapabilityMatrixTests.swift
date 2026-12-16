import DIShared
import XCTest
@testable import XIsland

/// 让生产清单、实际写出的事件和文档接受同一份回归检查。
final class ClientCapabilityMatrixTests: XCTestCase {
    private struct Matrix: Decodable {
        struct Entry: Decodable {
            let id: String
            let signals: [String]
            let decisions: [String]
            let complete: Bool
            let followUp: String
        }
        let clients: [Entry]
    }

    private func rows() throws -> [Matrix.Entry] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("docs/compatibility/client-capabilities.json")
        return try JSONDecoder().decode(Matrix.self, from: Data(contentsOf: url)).clients
    }

    func testExactlyOneRowForEachCurrentClientAndNoConfigurationOnlyPass() throws {
        let rows = try rows()
        let clients = AgentType.allCases.filter { $0.isSupported && $0 != .glm }
        XCTAssertEqual(rows.count, 31)
        XCTAssertEqual(Set(rows.map(\.id)), Set(clients.map(\.rawValue)))
        for agent in clients {
            let followUp = try XCTUnwrap(rows.first { $0.id == agent.rawValue }?.followUp)
            switch agent.quickReplyCapability {
            case .send: XCTAssertEqual(followUp, "session", agent.rawValue)
            case .copyAndOpen: XCTAssertEqual(followUp, "handoff", agent.rawValue)
            case .copy: XCTAssertEqual(followUp, "copy", agent.rawValue)
            }
            let descriptor = IntegrationSetupDescriptor.descriptor(for: agent, language: "zh")
            var evidence = IntegrationSetupEvidence(installed: true, configured: true,
                                                    configurationFingerprint: "new")
            for previous in [nil, "old"] as [String?] {
                evidence.observedFingerprint = previous
                XCTAssertNotEqual(IntegrationSetupState.phase(descriptor: descriptor, evidence: evidence),
                                  .connected, agent.rawValue)
            }
            evidence.observedFingerprint = "new"
            evidence.authorization = .required
            XCTAssertEqual(IntegrationSetupState.phase(descriptor: descriptor, evidence: evidence),
                           .needsAuthorization, agent.rawValue)
        }
    }

    func testDocumentedEventsMatchNativeProfilesAndDedicatedConfigurationWriters() throws {
        let dedicated: [AgentType: [String]] = [
            .muse: MuseTaskReport.State.allCases.map(\.rawValue),
            .antigravity: AntigravityHookConfiguration.events, .cursor: CursorHookConfiguration.events,
            .trae: TraeHookConfiguration.events, .copilot: VSCodeHookConfiguration.events,
            .codeBuddy: CodeBuddyHookConfiguration.events, .workBuddy: WorkBuddyPluginConfiguration.events,
            .kimi: KimiHookConfiguration.Runtime.node.events, .deepseek: DeepSeekHookConfiguration.events,
            .kiro: KiroHookConfiguration.events, .devin: DevinHookConfiguration.events,
            .cline: ClineHookConfiguration.events, .copilotCli: CopilotCliHookConfiguration.events
        ]
        for row in try rows() {
            let agent = try XCTUnwrap(AgentType(rawValue: row.id))
            let expected = dedicated[agent] ?? NativeHookProfile.profile(for: agent)?.bindings.map(\.event)
            if let expected {
                XCTAssertEqual(Set(row.signals), Set(expected), row.id)
            }
            XCTAssertEqual(Set(row.signals).count, row.signals.count, row.id)
            XCTAssertEqual(row.decisions.contains("reason"),
                           PermissionHookContract.supportsDenialMessage(row.id), row.id)
            XCTAssertEqual(row.decisions.contains("allow"),
                           [.claudeCode, .codex, .qwen, .qoder, .devin, .openCode].contains(agent), row.id)
            XCTAssertEqual(row.decisions.contains("defer"), [.codex, .cursor].contains(agent), row.id)
            XCTAssertFalse(row.complete, "仅有合同验证不应宣称完整兼容 \(row.id)")
        }
    }
}
