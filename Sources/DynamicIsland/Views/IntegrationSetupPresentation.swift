import Foundation

enum IntegrationSetupAction: Equatable {
    case prepareAll
    case configure(AgentType)
    case openClient(AgentType)
    case prepareFiles(AgentType)
    case openGuide(AgentType)
    case refresh
}

struct IntegrationSetupFocusRequest: Equatable {
    let agent: AgentType
    let id = UUID()
}

struct IntegrationSetupFocusTarget: Equatable {
    let request: IntegrationSetupFocusRequest
    let phase: IntegrationSetupPhase
}

/// 展示次序和下一步动作只依据已有证据，不在界面中推断授权。
enum IntegrationSetupPresentation {
    static func focusTarget(_ request: IntegrationSetupFocusRequest?, rows: [IntegrationSetupRow],
                            handledID: UUID?) -> IntegrationSetupFocusTarget? {
        guard let request, request.id != handledID,
              let row = rows.first(where: { $0.agent == request.agent }) else { return nil }
        return IntegrationSetupFocusTarget(request: request, phase: row.phase)
    }

    static func pendingRows(_ rows: [IntegrationSetupRow]) -> [IntegrationSetupRow] {
        rows.enumerated().filter { priority($0.element) != nil }.sorted {
            let left = priority($0.element)!, right = priority($1.element)!
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
    }

    static func readyRows(_ rows: [IntegrationSetupRow]) -> [IntegrationSetupRow] {
        rows.filter { $0.phase == .waitingForActivity || $0.phase == .connected }
    }

    static func otherRows(_ rows: [IntegrationSetupRow]) -> [IntegrationSetupRow] {
        rows.filter { priority($0) == nil && $0.phase != .waitingForActivity && $0.phase != .connected }
    }

    static func primaryAction(_ rows: [IntegrationSetupRow], canPrepareAll: Bool,
                              canPrepareFiles: Bool) -> IntegrationSetupAction? {
        let pending = pendingRows(rows)
        if let configurable = pending.first(where: { $0.phase == .needsConfiguration && $0.canConfigure }) {
            return canPrepareAll ? .prepareAll : .configure(configurable.agent)
        }
        return pending.first.flatMap {
            rowAction($0, canPrepareAll: canPrepareAll, canPrepareFiles: canPrepareFiles)
        }
    }

    static func rowAction(_ row: IntegrationSetupRow, canPrepareAll: Bool,
                          canPrepareFiles: Bool) -> IntegrationSetupAction? {
        if row.agent == .glm { return .openGuide(row.agent) }
        if row.agent == .muse {
            if row.filesReady, row.phase == .needsSetup || row.phase == .connected { return .openClient(.muse) }
            if canPrepareFiles, row.phase == .needsSetup { return .prepareFiles(.muse) }
        }
        switch row.phase {
        case .needsConfiguration:
            return row.canConfigure ? .configure(row.agent) : .openGuide(row.agent)
        case .disabled: return nil
        case .needsAuthorization: return .openClient(row.agent)
        case .needsSetup:
            return canPrepareFiles && IntegrationSetupArtifacts.supportsPreparation(for: row.agent)
                ? .prepareFiles(row.agent) : .openGuide(row.agent)
        case .waitingForActivity: return .refresh
        case .checkFailed:
            return canPrepareAll && row.canConfigure ? .configure(row.agent) : .refresh
        case .notInstalled: return .openGuide(row.agent)
        case .connected: return row.fullyConnected ? nil : .refresh
        }
    }

    private static func priority(_ row: IntegrationSetupRow) -> Int? {
        guard row.agent.isSupported, row.agent != .glm else { return nil }
        // 新版 Copilot 内置扩展不需要再为旧 Local 运行时完成一次接入。
        if row.isOptionalLegacyCopilot { return nil }
        switch row.phase {
        case .needsConfiguration: return row.canConfigure ? 0 : 2
        case .needsAuthorization: return 1
        case .needsSetup: return 2
        case .checkFailed: return 3
        case .notInstalled, .disabled, .waitingForActivity, .connected: return nil
        }
    }
}
