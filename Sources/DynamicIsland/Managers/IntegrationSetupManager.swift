import AppKit
import DIShared
import Foundation
import Observation

/// 配置存在、客户端授权和实际收到活动是三份不同的证据。
@MainActor
@Observable
final class IntegrationSetupManager {
    @MainActor
    struct Environment {
        var scan: () async -> [IntegrationSetupDiscoveryEntry]
        var isEnabled: (AgentType) -> Bool
        var configure: (IntegrationSetupDiscoveryEntry, _ singleSourceRetry: Bool) async -> Void
        var configurationDiagnostic: (IntegrationSetupDiscoveryEntry) async -> String? = { _ in nil }
        var prepareTools: () async -> Void
        var inspectCodex: (URL) async -> CodexHookTrustSnapshot
        var prepareArtifact: (AgentType) async throws -> URL? = { _ in nil }
        var museDirectory: URL?
        var waitForRecheck: () async throws -> Void = { try await Task.sleep(for: .seconds(8)) }

        static var live: Self {
            Self(scan: { await IntegrationSetupDiscovery.scan() },
                 isEnabled: { ZeroConfigManager.isAutoConfigEnabled(for: $0) },
                 configure: { entry, singleSourceRetry in
                    _ = try? await IntegrationSetupIO.run {
                        ZeroConfigManager.configure(entry.agent, editionHooks: entry.editionHooks,
                                                    userInitiated: singleSourceRetry)
                    }
                 },
                 configurationDiagnostic: { entry in
                    do {
                        return try await IntegrationSetupIO.run {
                            ZeroConfigManager.configurationDiagnostic(for: entry)
                        }
                    } catch {
                        return error.localizedDescription
                    }
                 },
                 prepareTools: {
                    _ = try? await IntegrationSetupIO.run { ZeroConfigManager.syncCommandLineTools() }
                 },
                 inspectCodex: { binary in
                    await CodexHookTrustProbe.inspect(binary: binary,
                        cwd: FileManager.default.homeDirectoryForCurrentUser,
                        expectedCommands: IntegrationSetupDiscovery.codexExpectedCommands())
                 }, prepareArtifact: { agent in
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    return try await IntegrationSetupIO.run {
                        try IntegrationSetupArtifacts.prepare(for: agent,
                            directory: home.appendingPathComponent(".xisland/integrations"),
                            bridgeURL: home.appendingPathComponent(".xisland/bin/di-bridge"))
                    }
                 }, museDirectory: FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(MuseTaskReport.directoryName, isDirectory: true))
        }

        static var isolated: Self {
            Self(scan: { [] }, isEnabled: { _ in false }, configure: { _, _ in },
                 prepareTools: {}, inspectCodex: { _ in
                    CodexHookTrustSnapshot(state: .unavailable, fingerprint: nil,
                        configuredCount: 0, trustedCount: 0, reason: nil)
                 })
        }
    }

    private enum ActivitySource: String, Codable { case hook, mcp, fileReport }

    private struct ObservationRecord: Codable {
        let fingerprint: String
        let lastSeen: Date
        let source: ActivitySource?
    }

    private struct ConfigurationFailureRecord: Codable {
        let fingerprint: String
        let message: String
    }

    private enum Key {
        static let attempts = "integrationSetup.v1.configurationAttempts"
        static let reminders = "integrationSetup.v1.reminders"
        static let introductions = "integrationSetup.v1.introductions"
        static let observations = "integrationSetup.v1.observations"
        static let configurationErrors = "integrationSetup.v1.configurationErrors"
        static let museReports = "integrationSetup.v1.museReports"
    }

    private(set) var rows: [IntegrationSetupRow] = []
    private(set) var isRefreshing = false
    var onNeedsAttention: (() -> Void)?
    var onMuseReport: ((MuseTaskReport) -> Void)?
    var onMuseStopped: (() -> Void)?
    @ObservationIgnored private var museMonitor: MuseReportMonitor?
    @ObservationIgnored private var museGeneration = 0
    private let environment: Environment
    private let defaults: UserDefaults
    private var entries: [AgentType: IntegrationSetupDiscoveryEntry] = [:]
    private var evidence: [AgentType: IntegrationSetupEvidence] = [:]
    private var observations: [String: ObservationRecord]
    private var mcpHandshakes: [AgentType: (date: Date, fingerprint: String)] = [:]
    private var attempts: [String: String]
    private var configurationErrors: [String: ConfigurationFailureRecord]
    private var reminders: [String: String]
    private var introductions: [String: String]
    private var receivedThisRun: Set<AgentType> = []
    private var preparedTools = false
    private var refreshPending = false
    private var preparationPending = false
    private var retryPreparationPending = false
    private var presentationPending = false
    private var preparedArtifacts: [AgentType: URL] = [:]
    private var artifactFailures: [AgentType: String] = [:]
    private var artifactFingerprints: [AgentType: String] = [:]
    private var codexProbeFingerprint: String?
    private var pendingCodexActivity: (fingerprint: String, date: Date, source: ActivitySource)?
    private var checkingCodexRow: IntegrationSetupRow?
    private(set) var isPresented = false
    private var isShuttingDown = false
    private var resumesCancelledLicenseScan = false
    @ObservationIgnored private var monitoringTask: Task<Void, Never>?
    @ObservationIgnored private var monitoringGeneration = 0
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var operationGeneration: Int?
    @ObservationIgnored private var cancelOperation: (@Sendable () -> Void)?

    init(defaults: UserDefaults = AppPreferences.defaults, environment: Environment? = nil) {
        self.defaults = defaults
        self.environment = environment ?? (AppPreferences.isIsolated ? .isolated : .live)
        self.attempts = defaults.dictionary(forKey: Key.attempts) as? [String: String] ?? [:]
        self.configurationErrors = defaults.data(forKey: Key.configurationErrors)
            .flatMap { try? JSONDecoder().decode([String: ConfigurationFailureRecord].self, from: $0) }
            ?? [:]
        self.reminders = defaults.dictionary(forKey: Key.reminders) as? [String: String] ?? [:]
        self.introductions = defaults.dictionary(forKey: Key.introductions) as? [String: String] ?? [:]
        self.observations = defaults.data(forKey: Key.observations)
            .flatMap { try? JSONDecoder().decode([String: ObservationRecord].self, from: $0) } ?? [:]
    }

    deinit {
        monitoringTask?.cancel()
        cancelOperation?()
    }

    var attentionCount: Int {
        rows.filter { [.needsConfiguration, .needsAuthorization, .needsSetup, .checkFailed].contains($0.phase) }.count
    }

    var hasUnpresentedReminder: Bool {
        rows.contains { row in
            let fingerprint = evidence[row.agent]?.configurationFingerprint
            if IntegrationSetupReminderPolicy.shouldPrompt(agent: row.agent, phase: row.phase,
                    fingerprint: fingerprint, lastPrompted: reminders) { return true }
            // 自动配置成功也只展示一次下一步，不能让用户误以为已经接通。
            return row.phase == .waitingForActivity && fingerprint != nil
                && introductions[row.id] != fingerprint
        }
    }

    func refresh(prepareAutomatically: Bool = false) async {
        await refresh(prepareAutomatically: prepareAutomatically, retryFailed: false)
    }

    /// 后台回查可等下一轮，避免中断用户正在执行的配置或文件准备。
    func refreshIfIdle(prepareAutomatically: Bool = false) async {
        guard !isRefreshing else { return }
        await refresh(prepareAutomatically: prepareAutomatically)
    }

    /// 用户主动批量准备时允许重试失败项，仍不启用已关闭来源或重写完整配置。
    func prepareAll() async {
        await refresh(prepareAutomatically: true, retryFailed: true)
    }

    private func refresh(prepareAutomatically: Bool, retryFailed: Bool) async {
        guard !Task.isCancelled, !isShuttingDown else { return }
        refreshGeneration += 1
        if isRefreshing {
            cancelOperation?()
            refreshPending = true
            preparationPending = preparationPending || prepareAutomatically
            retryPreparationPending = retryPreparationPending || retryFailed
            if !environment.isEnabled(.codex) {
                codexProbeFingerprint = nil
                pendingCodexActivity = nil
            }
            return
        }
        isRefreshing = true
        defer {
            // 授权恢复可能排在已取消的启动扫描后；用新任务承接，不能继承旧任务的取消状态。
            let resumePending = refreshPending && !isShuttingDown && resumesCancelledLicenseScan
            let resumePreparation = preparationPending
            let resumeRetry = retryPreparationPending
            isRefreshing = false
            preparationPending = false
            retryPreparationPending = false
            resumesCancelledLicenseScan = false
            if resumePending {
                refreshPending = false
                Task { [weak self] in
                    await self?.refresh(prepareAutomatically: resumePreparation, retryFailed: resumeRetry)
                }
            }
        }
        var prepare = prepareAutomatically
        var retry = retryFailed
        var completedGeneration = refreshGeneration
        repeat {
            refreshPending = false
            // 普通回查继承未完成的准备意图；显式取消仍由 cancelPendingWork 清空。
            preparationPending = prepare
            retryPreparationPending = retry
            completedGeneration = refreshGeneration
            await runOperation { [self] in
                await performRefresh(prepareAutomatically: prepare, retryFailed: retry, generation: completedGeneration)
            }
            prepare = preparationPending
            retry = retryPreparationPending
        } while refreshPending && !Task.isCancelled && !isShuttingDown
        isRefreshing = false
        guard isCurrent(completedGeneration) else { return }
        if presentationPending {
            presentationPending = false
            markPresented()
        }
        if hasUnpresentedReminder { onNeedsAttention?() }
    }

    private func performRefresh(prepareAutomatically: Bool, retryFailed: Bool, generation: Int) async {
        guard isCurrent(generation) else { return }
        defer { checkingCodexRow = nil }
        var discovered = await environment.scan()
        guard isCurrent(generation) else { return }
        for entry in discovered where IntegrationSetupArtifacts.supportsPreparation(for: entry.agent) {
            if artifactFingerprints[entry.agent] != entry.fingerprint {
                preparedArtifacts.removeValue(forKey: entry.agent)
                artifactFailures.removeValue(forKey: entry.agent)
            }
            artifactFingerprints[entry.agent] = entry.fingerprint
        }
        for entry in discovered {
            let key = entry.agent.rawValue
            if configurationErrors[key]?.fingerprint != entry.fingerprint
                || !entry.installed || !entry.canAutoConfigure
                || !environment.isEnabled(entry.agent) {
                configurationErrors.removeValue(forKey: key)
            }
        }
        saveConfigurationErrors()
        if prepareAutomatically {
            let eligible = discovered.filter { $0.installed && $0.canAutoConfigure && environment.isEnabled($0.agent) }
            if !eligible.isEmpty && !preparedTools {
                await environment.prepareTools()
                guard isCurrent(generation) else { return }
                preparedTools = true
            }
            var changed = false
            for entry in eligible where !entry.configured && (retryFailed || attempts[entry.agent.rawValue] != entry.fingerprint) {
                guard isCurrent(generation) else { return }
                guard environment.isEnabled(entry.agent) else { continue }
                // 批量重试只解除失败抑制，不能覆盖用户在其他来源精简的事件。
                await environment.configure(entry, false)
                guard isCurrent(generation) else { return }
                changed = true
                guard environment.isEnabled(entry.agent) else { continue }
                let diagnostic = await environment.configurationDiagnostic(entry)
                guard isCurrent(generation) else { return }
                guard environment.isEnabled(entry.agent) else { continue }
                if let diagnostic {
                    configurationErrors[entry.agent.rawValue] = ConfigurationFailureRecord(
                        fingerprint: entry.fingerprint, message: diagnostic
                    )
                } else {
                    configurationErrors.removeValue(forKey: entry.agent.rawValue)
                }
                saveConfigurationErrors()
                // 只记录完成的尝试；取消不能留下一个阻止下次恢复的失败标记。
                attempts[entry.agent.rawValue] = entry.fingerprint
                defaults.set(attempts, forKey: Key.attempts)
            }
            if changed { discovered = await environment.scan() }
            guard isCurrent(generation) else { return }
            for entry in discovered where entry.installed && environment.isEnabled(entry.agent)
                && IntegrationSetupArtifacts.supportsPreparation(for: entry.agent)
                && preparedArtifacts[entry.agent] == nil && (retryFailed || artifactFailures[entry.agent] == nil) {
                guard isCurrent(generation) else { return }
                _ = await prepareArtifact(for: entry.agent, generation: generation)
            }
        }
        guard isCurrent(generation) else { return }

        // 只保留失败尝试；成功后客户端若重写配置，仍应允许自动补回。
        let recovered = discovered.filter { $0.configured && attempts[$0.agent.rawValue] != nil }
        if !recovered.isEmpty {
            for entry in recovered { attempts.removeValue(forKey: entry.agent.rawValue) }
            defaults.set(attempts, forKey: Key.attempts)
        }
        for entry in discovered where entry.configured {
            configurationErrors.removeValue(forKey: entry.agent.rawValue)
        }
        saveConfigurationErrors()
        if let codex = discovered.first(where: { $0.agent == .codex }), codex.installed, codex.configured,
           environment.isEnabled(.codex), let previous = evidence[.codex]?.configurationFingerprint,
           previous == codex.fingerprint || previous.hasPrefix(codex.fingerprint + ":") {
            checkingCodexRow = rows.first { $0.agent == .codex }
        }
        entries = Dictionary(uniqueKeysWithValues: discovered.map { ($0.agent, $0) })
        if entries[.muse]?.installed != true || !environment.isEnabled(.muse) {
            stopMuseReports()
        } else if museMonitor == nil, defaults.bool(forKey: Key.museReports) {
            _ = await enableMuseReports(create: false, generation: generation)
            guard isCurrent(generation) else { return }
        }
        for entry in discovered {
            let previous = evidence[entry.agent]
            // 当前开启周期必须实际收到一次报告，不能继承上次监听时的状态。
            let rawObserved = entry.agent == .muse && !receivedThisRun.contains(.muse)
                ? nil : observations[entry.agent.rawValue]
            let observed = entry.mcpRequired && rawObserved?.source != .mcp ? nil : rawObserved
            evidence[entry.agent] = IntegrationSetupEvidence(
                installed: entry.installed || receivedThisRun.contains(entry.agent),
                enabled: environment.isEnabled(entry.agent), configured: entry.configured,
                configurationFingerprint: entry.fingerprint,
                observedFingerprint: observed?.fingerprint)
            // 检测进行中保留上一次已知阻断，不能短暂闪成“已接通”。
            if entry.agent == .codex, entry.configured {
                evidence[entry.agent]?.authorization = previous?.authorization ?? .unknown
                evidence[entry.agent]?.checkFailed = true
            }
        }
        rebuildRows()

        if let codex = entries[.codex], evidence[.codex]?.installed == true,
           evidence[.codex]?.enabled == true, codex.configured {
            codexProbeFingerprint = codex.fingerprint
            pendingCodexActivity = nil
            defer { codexProbeFingerprint = nil; pendingCodexActivity = nil }
            let snapshot: CodexHookTrustSnapshot
            if let binary = codex.codexBinary {
                snapshot = await environment.inspectCodex(binary)
            } else {
                snapshot = CodexHookTrustSnapshot(state: .unavailable, fingerprint: nil,
                    configuredCount: 0, trustedCount: 0, reason: nil)
            }
            guard isCurrent(generation) else { return }
            // 查询期间客户端设置可能改变；只读复核后才能把这次活动绑定到授权结果。
            let current = await environment.scan().first { $0.agent == .codex }
            guard isCurrent(generation) else { return }
            let enabled = environment.isEnabled(.codex)
            let pending = pendingCodexActivity
            codexProbeFingerprint = nil
            pendingCodexActivity = nil
            checkingCodexRow = nil
            if snapshot.state == .required {
                // 撤销授权后不能用撤销前的活动，在再次授权时直接恢复绿色。
                observations.removeValue(forKey: AgentType.codex.rawValue)
                saveObservations()
            }
            if let current, current.installed, current.configured, current.fingerprint == codex.fingerprint, enabled {
                entries[.codex] = current
                let fingerprint = codex.fingerprint + ":" + (snapshot.fingerprint ?? "unchecked")
                evidence[.codex]?.configurationFingerprint = fingerprint
                evidence[.codex]?.checkFailed = snapshot.state == .unavailable
                evidence[.codex]?.authorization = snapshot.state == .granted ? .granted
                    : snapshot.state == .required ? .required : .unknown
                evidence[.codex]?.authorizationFingerprint = snapshot.state == .granted ? fingerprint : nil
                evidence[.codex]?.observedFingerprint = observations[AgentType.codex.rawValue]?.fingerprint
                if snapshot.state == .granted, let pending, pending.fingerprint == current.fingerprint {
                    recordIntegrationEvidence(from: .codex, at: pending.date, source: pending.source)
                }
            } else {
                entries[.codex] = current
                evidence[.codex] = IntegrationSetupEvidence(installed: current?.installed ?? false, enabled: enabled,
                    configured: current?.configured ?? false, configurationFingerprint: current?.fingerprint,
                    checkFailed: current?.configured == true && enabled)
            }
        }
        // A client can initialize MCP immediately after launch, before the first
        // configuration scan has populated evidence. Bind the retained handshake
        // only after the current configuration and Codex authorization are known.
        for (agent, receipt) in Array(mcpHandshakes) {
            if recordIntegrationEvidence(from: agent, at: receipt.date, source: .mcp,
                                         fingerprint: receipt.fingerprint) {
                mcpHandshakes.removeValue(forKey: agent)
            }
        }
        rebuildRows()
        for row in rows where row.phase == .connected || row.phase == .waitingForActivity {
            // 曾恢复正常的来源再次需要授权时，即使 hash 没变也应重新提醒。
            reminders.removeValue(forKey: row.id)
        }
        defaults.set(reminders, forKey: Key.reminders)
    }

    func configure(_ agent: AgentType) async {
        guard !Task.isCancelled, !isShuttingDown, !isRefreshing else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        isRefreshing = true
        await runOperation { [self] in
            let discovered = await environment.scan()
            guard isCurrent(generation), let entry = discovered.first(where: { $0.agent == agent }),
                  entry.installed, entry.canAutoConfigure, !entry.configured, environment.isEnabled(agent) else { return }
            await environment.prepareTools()
            guard isCurrent(generation), environment.isEnabled(agent) else { return }
            preparedTools = true
            await environment.configure(entry, true)
            guard isCurrent(generation), environment.isEnabled(agent) else { return }
            let diagnostic = await environment.configurationDiagnostic(entry)
            guard isCurrent(generation), environment.isEnabled(agent) else { return }
            if let diagnostic {
                configurationErrors[agent.rawValue] = ConfigurationFailureRecord(
                    fingerprint: entry.fingerprint, message: diagnostic
                )
            } else {
                configurationErrors.removeValue(forKey: agent.rawValue)
            }
            saveConfigurationErrors()
        }
        isRefreshing = false
        guard isCurrent(generation) || refreshPending else { return }
        if refreshPending {
            await refresh(prepareAutomatically: preparationPending, retryFailed: retryPreparationPending)
            return
        }
        await refresh()
    }

    func beginMonitoring() {
        guard !isShuttingDown else { return }
        isPresented = true
        guard monitoringTask == nil else { return }
        monitoringGeneration += 1
        let generation = monitoringGeneration
        monitoringTask = Task { [weak self] in
            while !Task.isCancelled, self?.isPresented == true {
                await self?.refreshIfIdle()
                guard self?.isPresented == true, !Task.isCancelled,
                      let wait = self?.environment.waitForRecheck else { break }
                do { try await wait() }
                catch { break }
            }
            if self?.monitoringGeneration == generation { self?.monitoringTask = nil }
        }
    }

    func endMonitoring() {
        isPresented = false
        cancelPendingWork()
    }

    func shutdown() {
        isShuttingDown = true
        stopMuseReports()
        resumesCancelledLicenseScan = false
        isPresented = false
        cancelPendingWork()
    }

    /// 授权恢复后允许重新检查接入，不重放暂停前已经取消的操作。
    func resumeAfterLicenseActivation() {
        resumesCancelledLicenseScan = isShuttingDown && isRefreshing
        isShuttingDown = false
    }

    private func cancelPendingWork() {
        refreshGeneration += 1
        monitoringGeneration += 1
        monitoringTask?.cancel()
        monitoringTask = nil
        cancelOperation?()
        refreshPending = false
        preparationPending = false
        retryPreparationPending = false
        presentationPending = false
        codexProbeFingerprint = nil
        pendingCodexActivity = nil
        checkingCodexRow = nil
    }

    func recordActivity(from agent: AgentType, at date: Date = Date()) {
        guard agent != .muse || museMonitor != nil else { return }
        _ = recordIntegrationEvidence(from: agent, at: date, source: agent == .muse ? .fileReport : .hook)
    }

    static func expectedMCPFingerprint(for agent: AgentType) -> String {
        let bridge = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".xisland/bin/di-bridge").path
        return ApprovalGraphMCPIdentity.fingerprint(command: bridge, agent: agent.rawValue)
    }

    func recordMCPHandshake(from agent: AgentType, fingerprint: String, at date: Date = Date()) {
        guard agent != .muse else { return }
        guard fingerprint == Self.expectedMCPFingerprint(for: agent) else { return }
        mcpHandshakes[agent] = (date, fingerprint)
        if recordIntegrationEvidence(from: agent, at: date, source: .mcp, fingerprint: fingerprint) {
            mcpHandshakes.removeValue(forKey: agent)
        }
    }

    @discardableResult
    private func recordIntegrationEvidence(from agent: AgentType, at date: Date,
                                           source: ActivitySource,
                                           fingerprint expectedFingerprint: String? = nil) -> Bool {
        guard !isShuttingDown, agent.isSupported, agent != .glm, var state = evidence[agent], state.enabled, environment.isEnabled(agent) else { return false }
        if entries[agent]?.mcpRequired == true {
            guard source == .mcp else { return false }
            guard expectedFingerprint == Self.expectedMCPFingerprint(for: agent) else { return false }
        }
        if agent == .codex, let fingerprint = codexProbeFingerprint {
            guard state.configured, state.configurationFingerprint == fingerprint else { return false }
            pendingCodexActivity = (fingerprint, date, source)
            return false
        }
        guard !state.checkFailed, state.authorization != .required, state.authorization != .failed,
              let fingerprint = state.configurationFingerprint else { return false }
        if agent == .codex {
            guard state.configured, state.authorization == .granted,
                  state.authorizationFingerprint == fingerprint else { return false }
        }
        if let previous = observations[agent.rawValue], previous.fingerprint == fingerprint,
           state.observedFingerprint == fingerprint, date.timeIntervalSince(previous.lastSeen) < 10 {
            return true
        }
        receivedThisRun.insert(agent)
        state.installed = true
        state.observedFingerprint = fingerprint
        evidence[agent] = state
        observations[agent.rawValue] = ObservationRecord(fingerprint: fingerprint, lastSeen: date,
                                                          source: source)
        reminders.removeValue(forKey: agent.rawValue)
        introductions[agent.rawValue] = fingerprint
        saveObservations()
        defaults.set(reminders, forKey: Key.reminders)
        defaults.set(introductions, forKey: Key.introductions)
        rebuildRows()
        return true
    }

    func markPresented() {
        // 窗口可在检查期间关闭；应记住本轮最终结果，不能持久化临时的未检查指纹。
        if isRefreshing && operationGeneration == refreshGeneration { presentationPending = true; return }
        for row in rows where row.phase != .notInstalled && row.phase != .disabled {
            let fingerprint = evidence[row.agent]?.configurationFingerprint
            if row.phase == .connected || row.phase == .waitingForActivity {
                reminders.removeValue(forKey: row.id)
            } else {
                reminders[row.id] = IntegrationSetupReminderPolicy.reminderToken(phase: row.phase, fingerprint: fingerprint)
            }
            if let fingerprint { introductions[row.id] = fingerprint }
        }
        defaults.set(reminders, forKey: Key.reminders)
        defaults.set(introductions, forKey: Key.introductions)
    }

    func appURL(for agent: AgentType) -> URL? { entries[agent]?.appURL }

    func prepareFiles(for agent: AgentType) async -> URL? {
        guard !Task.isCancelled, !isShuttingDown, !isRefreshing, let entry = entries[agent], entry.installed, environment.isEnabled(agent),
              agent == .muse || IntegrationSetupArtifacts.supportsPreparation(for: agent) else { return nil }
        refreshGeneration += 1
        let generation = refreshGeneration
        isRefreshing = true
        let result = await runOperation { [self] in
            if agent == .muse { return await enableMuseReports(create: true, generation: generation) }
            return await prepareArtifact(for: agent, generation: generation)
        }
        isRefreshing = false
        guard isCurrent(generation) else {
            if refreshPending {
                await refresh(prepareAutomatically: preparationPending, retryFailed: retryPreparationPending)
            }
            return nil
        }
        rebuildRows()
        return result
    }

    // 仅手动开启时创建目录。启动和批量准备不替用户授权或新建上报入口。
    private func enableMuseReports(create: Bool, generation: Int) async -> URL? {
        guard let directory = environment.museDirectory, onMuseReport != nil else { return nil }
        guard museMonitor == nil else { return directory }
        let activation = museGeneration
        do {
            let receive: @MainActor @Sendable (MuseReportMonitor.Event) -> Void = { [weak self] event in
                guard let self, self.museGeneration == activation, !self.isShuttingDown, self.environment.isEnabled(.muse),
                      self.museMonitor != nil else { return }
                switch event {
                case .reports(let items):
                    for item in items { self.onMuseReport?(item) }
                case .unavailable:
                    self.stopMuseReports()
                    self.artifactFailures[.muse] = self.museDirectoryError
                    self.rebuildRows()
                }
            }
            let monitor = try await IntegrationSetupIO.run {
                try MuseReportMonitor(directory: directory, create: create, receive: receive)
            }
            guard isCurrent(generation), museGeneration == activation, environment.isEnabled(.muse) else {
                monitor.stop()
                return nil
            }
            museMonitor = monitor
            defaults.set(true, forKey: Key.museReports)
            artifactFailures.removeValue(forKey: .muse)
            return directory
        } catch {
            guard isCurrent(generation), museGeneration == activation, !(error is CancellationError) else { return nil }
            artifactFailures[.muse] = museDirectoryError
            return nil
        }
    }

    private var museDirectoryError: String {
        text("上报目录不可用。请检查 ~/XIsland-Muse 是否被移动、被其他文件占用或已满，再点开启。",
             "Check whether ~/XIsland-Muse was moved, is occupied or full, then enable reports again.")
    }

    func setMuseEnabled(_ enabled: Bool) {
        ZeroConfigManager.setMuseEnabled(enabled, defaults: defaults)
        evidence[.muse]?.enabled = enabled
        if !enabled {
            defaults.removeObject(forKey: Key.museReports)
            artifactFailures.removeValue(forKey: .muse)
            stopMuseReports()
        }
        rebuildRows()
    }

    private func stopMuseReports() {
        museGeneration += 1
        let wasMonitoring = museMonitor != nil
        museMonitor?.stop()
        museMonitor = nil
        if wasMonitoring && !isShuttingDown { onMuseStopped?() }
        if !environment.isEnabled(.muse) { defaults.removeObject(forKey: Key.museReports) }
        evidence[.muse]?.observedFingerprint = nil
        if observations.removeValue(forKey: AgentType.muse.rawValue) != nil { saveObservations() }
        receivedThisRun.remove(.muse)
    }

    private func prepareArtifact(for agent: AgentType, generation: Int) async -> URL? {
        guard isCurrent(generation) else { return nil }
        if !preparedTools {
            await environment.prepareTools()
            guard isCurrent(generation) else { return nil }
            preparedTools = true
        }
        guard environment.isEnabled(agent) else { return nil }
        do {
            let url = try await environment.prepareArtifact(agent)
            guard isCurrent(generation), environment.isEnabled(agent) else { return nil }
            preparedArtifacts[agent] = url
            artifactFailures.removeValue(forKey: agent)
            return url
        } catch {
            guard isCurrent(generation), environment.isEnabled(agent), !(error is CancellationError) else { return nil }
            if error as? IntegrationSetupArtifacts.PreparationError == .bridgeUnavailable {
                preparedTools = false
                artifactFailures[agent] = text("X Island 桥接程序缺失或不可执行。请在完整安装 X Island 后重试。",
                                               "The X Island bridge is missing or not executable. Check the app installation, then try again.")
            } else {
                artifactFailures[agent] = text("接入文件未能准备，已有文件会保留。请检查 X Island 接入文件目录的权限或修改内容后重试。",
                                               "Setup files could not be prepared. Existing files were kept. Check the X Island setup folder's permissions or modified files, then retry.")
            }
            return nil
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled && !isShuttingDown && generation == refreshGeneration
    }

    private func runOperation<Result: Sendable>(_ operation: @escaping @MainActor () async -> Result) async -> Result {
        let work = Task { @MainActor in await operation() }
        cancelOperation = { work.cancel() }
        operationGeneration = refreshGeneration
        defer { cancelOperation = nil; operationGeneration = nil }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private func rebuildRows() {
        rows = IntegrationSetupDescriptor.all.map { baseDescriptor in
            // 回查期间保留同一配置的最近结果，避免每八秒把一行挪到“检查失败”分组。
            if baseDescriptor.agent == .codex, let checkingCodexRow { return checkingCodexRow }
            var descriptor = baseDescriptor
            let entry = entries[descriptor.agent]
            if let entry {
                if descriptor.canAutoConfigure && !entry.canAutoConfigure { descriptor.requiresManualSetup = true }
                descriptor.canAutoConfigure = entry.canAutoConfigure
            }
            let state = evidence[descriptor.agent] ?? IntegrationSetupEvidence()
            var phase = IntegrationSetupState.phase(descriptor: descriptor, evidence: state)
            if descriptor.agent == .muse && phase == .connected && museMonitor == nil { phase = .needsSetup }
            var detail = entry?.detail ?? descriptor.authorizationGuidance
            let failure: ConfigurationFailureRecord?
            if let entry, entry.installed, entry.canAutoConfigure, state.enabled,
               let stored = configurationErrors[descriptor.agent.rawValue],
               stored.fingerprint == entry.fingerprint {
                failure = stored
            } else {
                failure = nil
            }
            if failure != nil { phase = .checkFailed }
            if phase == .checkFailed {
                detail = text("暂时无法确认客户端授权。请确认软件已安装且支持 hooks，完成原客户端设置后重新检查。",
                              "Client authorization could not be checked. Confirm the app supports hooks, complete its setup, then check again.")
            } else if phase == .connected, entry?.editionHooks?.hasBothEditions == true {
                detail = text("已收到活动。两个版本共用此状态，请在各自的客户端新建任务验证。",
                              "Activity received. Both editions share this status. Start a task in each to verify both.")
            } else if phase == .connected {
                detail = text("已收到此配置下的真实活动。不同客户端版本的具体能力请参阅接入说明。",
                              "Activity received with this configuration. See the guide for capabilities in your client version.")
            }
            if let failure {
                detail = text("自动配置失败：\(failure.message)",
                              "Automatic configuration failed: \(failure.message)")
            }
            if let artifactFailure = artifactFailures[descriptor.agent] {
                detail = artifactFailure
            } else if descriptor.agent == .muse, museMonitor != nil {
                detail = text("仅显示 Muse 按说明写入的任务报告。请在 Muse 中处理审批或回答问题。",
                              "Only tasks explicitly reported through files appear here. Answer questions and review approvals in Muse.")
            } else if preparedArtifacts[descriptor.agent] != nil && phase != .connected {
                detail = text("接入文件已准备，点击「查看接入文件」取用；仍需按步骤在客户端启用。",
                              "Setup files are ready. Choose Show setup files, then follow the steps to enable them in the client.")
                    + " " + descriptor.authorizationGuidance
            }
            return IntegrationSetupRow(agent: descriptor.agent, phase: phase, detail: detail,
                canConfigure: entry?.canAutoConfigure ?? descriptor.canAutoConfigure,
                lastSeen: phase == .connected ? observations[descriptor.agent.rawValue]?.lastSeen : nil,
                filesReady: descriptor.agent == .muse ? museMonitor != nil
                    : preparedArtifacts[descriptor.agent] != nil && artifactFailures[descriptor.agent] == nil)
        }
    }

    private func saveObservations() {
        if let data = try? JSONEncoder().encode(observations) { defaults.set(data, forKey: Key.observations) }
    }

    private func saveConfigurationErrors() {
        let data = try? JSONEncoder().encode(configurationErrors)
        defaults.set(data, forKey: Key.configurationErrors)
    }

    private func text(_ zh: String, _ en: String) -> String { L10n.effectiveLanguage.hasPrefix("zh") ? zh : en }
}
