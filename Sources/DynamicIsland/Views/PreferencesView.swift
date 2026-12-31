import AppKit
import SwiftUI
import ServiceManagement

private enum PreferencesPane: String, CaseIterable, Identifiable {
    case general
    case permissions
    case display
    case integration
    case agents
    case sound
    case automation
    case history
    case approvalHistory
    case statistics
    case license
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: L10n.paneGeneral
        case .permissions: L10n.panePermissions
        case .display: L10n.paneDisplay
        case .integration: L10n.paneIntegration
        case .agents: L10n.paneAgents
        case .sound: L10n.sectionSound
        case .automation: ASuiteL10n.paneTitle
        case .history: L10n.sectionHistory
        case .approvalHistory: L10n.paneApprovalHistory
        case .statistics: L10n.paneStatistics
        case .license: L10n.isChinese ? "软件授权" : "License"
        case .about: L10n.sectionAbout
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape.fill"
        case .permissions: "hand.raised.fill"
        case .display: "paintbrush.fill"
        case .integration: "rectangle.connected.to.line.below"
        case .agents: "terminal.fill"
        case .sound: "speaker.wave.2.fill"
        case .automation: "bell.badge.fill"
        case .history: "clock.arrow.circlepath"
        case .approvalHistory: "checkmark.seal.fill"
        case .statistics: "chart.bar.fill"
        case .license: "key.fill"
        case .about: "info.circle.fill"
        }
    }
}

struct PreferencesView: View {
    @Environment(\.softwareLicenseController) private var softwareLicense
    @Environment(AudioEngine.self) private var audioEngine
    @Environment(SessionManager.self) private var sessionManager
    @Environment(UpdateManager.self) private var updateManager
    @Environment(SessionPersistenceManager.self) private var persistenceManager
    @State private var sshManager = SSHRemoteManager()
    @State private var showMascotGuide = false
    @State private var mascotSaveError: String?
    @State private var selection: PreferencesPane = .general
    @State private var historyBrowser = HistoryBrowserState()
    @State private var historyQuery = ""
    @State private var historyExportError: String?
    @State private var exportedHistoryURL: URL?
    @State private var exportedHistoryCount = 0
    @State private var isConfirmingHistoryClear = false
    @State private var historyTask: Task<Void, Never>?
    @State private var exportTask: Task<Void, Never>?
    @State private var isExportingHistory = false
    @State private var historyOperationError: String?
    @State private var configurationTasks: [AgentType: Task<Void, Never>] = [:]
    @AppStorage("historyRetentionDays") private var historyRetentionDays = 30
    @State private var showAddServerSheet = false
    @State private var serverLabel = ""
    @State private var serverHost = ""
    @State private var serverPort = 22
    @State private var serverUser = ""
    @State private var serverIdentityFile = ""
    @State private var serverConnectionStatus: String?

    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("showOnAllSpaces") private var showOnAllSpaces = true
    @AppStorage("hideInFullscreen") private var hideInFullscreen = false
    @AppStorage("autoHideWhenNoActiveSessions") private var autoHideWhenNoActiveSessions = false
    @AppStorage("smartSuppression") private var smartSuppression = true
    @AppStorage("taskAttentionEnabled") private var taskAttentionEnabled = true
    @AppStorage(ApprovalContextMapSettings.enabledKey) private var approvalContextMapEnabled = true
    @State private var companionHost = CompanionHostManager.shared
    @State private var companionLinkCopied = false
    @AppStorage(CompanionSettings.enabledKey) private var companionBroadcastEnabled = false
    @AppStorage(CompanionSettings.decisionsKey) private var companionRemoteDecisions = false
    @AppStorage("autoCollapseEnabled") private var autoCollapseEnabled = true
    @AppStorage("compactBadgesInExpandedView") private var compactBadgesInExpandedView = true
    @AppStorage("recapOnlyCards") private var recapOnlyCards = false
    @AppStorage(SessionActivityPreferences.windowHoursKey) private var activeWindowHours = SessionActivityPreferences.defaultWindowHours
    @AppStorage("displayTimestamp") private var displayTimestamp = true
    @AppStorage("reduceMotion") private var reduceMotion = false
    @AppStorage("hoverToExpandPanel") private var hoverToExpandPanel = false
    @AppStorage("scrollDownToExpandPanel") private var scrollDownToExpandPanel = true
    @AppStorage("animationIntensity") private var animationIntensity = IslandAnimationIntensity.defaultValue.rawValue
    @AppStorage("jellyIntensity") private var jellyIntensity = IslandJellyIntensity.defaultValue.rawValue
    @AppStorage("showCollapsedAgentIcon") private var showCollapsedAgentIcon = true
    @AppStorage("collapsedRecentTaskLimit") private var collapsedRecentTaskLimit = CollapsedTaskSelection.defaultLimit
    @AppStorage("showCollapsedSessionCount") private var showCollapsedSessionCount = true
    @AppStorage("showCollapsedQuota") private var showCollapsedQuota = true
    @AppStorage("showActivityTicker") private var showActivityTicker = true
    @AppStorage("tickerContentMode") private var tickerContentMode = CollapsedTickerContentMode.defaultValue.rawValue
    @AppStorage("hapticIntensity") private var hapticIntensity = IslandHapticIntensity.defaultValue.rawValue
    @AppStorage("symbolEffectsEnabled") private var symbolEffectsEnabled = true
    @AppStorage("quietHoursEnabled") private var quietHoursEnabled = false
    @AppStorage("quietHoursStart") private var quietHoursStart = "22:00"
    @AppStorage("quietHoursEnd") private var quietHoursEnd = "07:00"
    @AppStorage(
        IslandIntegrationSettings.Key.swipeSwitchEnabled,
        store: IslandIntegrationSettings.sharedDefaults
    ) private var swipeSwitchEnabled = true
    @AppStorage(
        IslandIntegrationSettings.Key.swipeSensitivity,
        store: IslandIntegrationSettings.sharedDefaults
    ) private var swipeSensitivity = IslandSwitchSensitivity.medium.rawValue
    @AppStorage(
        IslandIntegrationSettings.Key.startupDisplayMode,
        store: IslandIntegrationSettings.sharedDefaults
    ) private var startupDisplayMode = IslandStartupDisplayMode.lastUsed.rawValue
    @State private var newRulePattern = ""
    @State private var newRuleField: MatchField = .agentType
    @AppStorage(QuotaTracker.anthropicEnabledKey) private var anthropicEnabled = false
    @AppStorage(QuotaTracker.openAIEnabledKey) private var openAIEnabled = false
    @AppStorage(QuotaTracker.kimiEnabledKey) private var kimiEnabled = false
    @AppStorage(QuotaTracker.deepseekEnabledKey) private var deepseekEnabled = false
    @AppStorage(QuotaTracker.glmEnabledKey) private var glmEnabled = false
    @State private var anthropicAPIKey = ""
    @State private var openAIAPIKey = ""
    @State private var kimiAPIKey = ""
    @State private var deepseekAPIKey = ""
    @State private var glmAPIKey = ""

    init(initialPane: String = "general", historyBrowser: HistoryBrowserState? = nil) {
        _selection = State(initialValue: PreferencesPane(rawValue: initialPane) ?? .general)
        _historyBrowser = State(initialValue: historyBrowser ?? HistoryBrowserState())
        _historyQuery = State(initialValue: historyBrowser?.query ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ScrollView {
                paneContent
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 760, height: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityIdentifier(TestAccessibility.preferencesRoot)
        .onDisappear {
            for task in configurationTasks.values { task.cancel() }
            configurationTasks.removeAll()
        }
        .onAppear {
            applyPendingPaneSelectionIfNeeded()
            if !licensedFeaturesAvailable, ![.license, .history, .approvalHistory, .about, .automation].contains(selection) { selection = .license }
        }
        .onChange(of: licensedFeaturesAvailable) { _, allowed in
            if !allowed {
                for task in configurationTasks.values { task.cancel() }
                configurationTasks.removeAll()
                selection = .license
            }
        }
        .onChange(of: approvalContextMapEnabled) { _, enabled in
            if enabled {
                AppDelegate.shared?.requestApprovalGraphMCPConfiguration()
            } else {
                Task { await ZeroConfigManager.setApprovalGraphMCPEnabled(false) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandShowAboutPane)) { _ in
            applyPendingPaneSelectionIfNeeded(fallbackToAbout: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandShowLicensePane)) { _ in
            applyPendingPaneSelectionIfNeeded()
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 2) {
            ForEach(PreferencesPane.allCases) { pane in
                Button {
                    selection = pane
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: pane.icon)
                                .font(.system(size: 16, weight: .medium))

                            if pane == .about, updateManager.installActionTitle != nil {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 7, height: 7)
                                    .offset(x: 6, y: -4)
                            }
                        }
                        Text(pane.title)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    // Plain buttons only hit-test non-transparent subviews by default; include label + padding.
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .foregroundStyle(selection == pane ? .primary : .secondary)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selection == pane ? Color.accentColor.opacity(0.12) : .clear)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!licensedFeaturesAvailable && ![.license, .history, .approvalHistory, .about, .automation, .permissions].contains(pane))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Pane content

    private var licensedFeaturesAvailable: Bool {
        softwareLicense?.allowsAccess ?? AppPreferences.allowsLicenseFixture
    }

    @ViewBuilder
    private var paneContent: some View {
        switch selection {
        case .general: generalPane
        case .permissions: permissionsPane
        case .display: displayPane
        case .integration: integrationPane
        case .agents: agentsPane
        case .sound: soundPane
        case .automation: ASuiteSettingsView()
        case .history: historyPane
        case .approvalHistory: ApprovalHistoryPane()
        case .statistics: StatisticsView()
        case .license: SoftwareLicenseView()
        case .about: aboutPane
        }
    }

    // MARK: - Permissions

    private var permissionsPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            section(L10n.panePermissions) {
                card {
                    PermissionsSection()
                }
            }
        }
    }

    // MARK: - General

    /// 将秒数格式化为人类可读的时间字符串（假设输入为整数或 0.5 的倍数）
    private func formatDuration(_ seconds: Double) -> String {
        if seconds < 60 { return String(format: "%.1fs", seconds) }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        if secs == 0 { return "\(mins)min" }
        return "\(mins)min \(secs)s"
    }

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            section(L10n.sectionSystem) {
                card {
                    row(L10n.language) {
                        Picker("", selection: Binding(
                            get: { L10n.effectiveLanguage },
                            set: { AppPreferences.defaults.set($0, forKey: "appLanguage") }
                        )) {
                            ForEach(L10n.availableLanguages, id: \.code) { lang in
                                Text(lang.name).tag(lang.code)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 120)
                    }
                    dividerLine
                    settingRow(L10n.launchAtLogin, id: "launchAtLogin", description: L10n.launchAtLoginDesc) {
                        Toggle("", isOn: $launchAtLogin)
                            .labelsHidden()
                            .onChange(of: launchAtLogin) { _, v in toggleLaunchAtLogin(v) }
                    }
                    dividerLine
                    settingRow(L10n.showOnAllSpaces, id: "showOnAllSpaces", description: L10n.showOnAllSpacesDesc) {
                        Toggle("", isOn: $showOnAllSpaces).labelsHidden()
                    }
                }
            }

            section(L10n.sectionMacPrivacy) {
                card {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.permissionsMovedTitle)
                                .font(.system(size: 12, weight: .medium))
                            Text(L10n.permissionsMovedDetail)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button(L10n.permissionsGo) { selection = .permissions }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.cyan)
                    }
                }
            }

            section(L10n.sectionBehavior) {
                card {
                    settingRow(L10n.taskAttention, id: "taskAttentionEnabled", description: L10n.taskAttentionDescription) {
                        Toggle("", isOn: $taskAttentionEnabled).labelsHidden()
                    }
                    dividerLine
                    QuickReplySettingsView { sessionManager.quickReply.relay.revokeCursorOffers() }
                    dividerLine
                    settingRow(L10n.approvalContextMap, id: ApprovalContextMapSettings.enabledKey,
                               description: L10n.approvalContextMapDescription) {
                        Toggle("", isOn: $approvalContextMapEnabled)
                            .labelsHidden()
                            .accessibilityLabel(L10n.approvalContextMap)
                            .accessibilityIdentifier("preferences.approvalContextMapEnabled")
                    }
                    dividerLine
                    settingRow(L10n.approvalGraphMCPConfiguration, id: "approvalGraphMCPConfiguration",
                               description: L10n.approvalGraphMCPConfigurationDescription) {
                        Button(L10n.approvalGraphMCPConfigure) {
                            AppDelegate.shared?.requestApprovalGraphMCPConfiguration(force: true)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!approvalContextMapEnabled)
                        .accessibilityIdentifier("preferences.approvalGraphMCPConfigure")
                    }
                    dividerLine
                    settingRow(L10n.bypassMode, id: "bypassMode", description: L10n.bypassDesc) {
                        Toggle("", isOn: Binding(
                            get: { sessionManager.bypassMode },
                            set: { sessionManager.bypassMode = $0 }
                        )).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.autoCollapse, id: "autoCollapse", description: L10n.autoCollapseDesc) {
                        Toggle("", isOn: $autoCollapseEnabled)
                            .labelsHidden()
                            .accessibilityLabel(L10n.autoCollapse)
                            .accessibilityIdentifier("preferences.autoCollapseEnabled")
                    }
                    dividerLine
                    settingRow(L10n.pointerExitCollapseDelay, id: "pointerExitCollapseDelay", description: L10n.pointerExitCollapseDelayDesc) {
                        AppStorageSlider(key: "pointerExitCollapseDelay", range: 0...600, format: "%.2fs")
                            .disabled(!autoCollapseEnabled)
                            .accessibilityIdentifier("preferences.pointerExitCollapseDelay")
                    }
                    Text(L10n.pointerExitCollapseDelayHint)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                    dividerLine
                    settingRow(L10n.hideInFullscreen, id: "hideInFullscreen", description: L10n.hideInFullscreenDesc) {
                        Toggle("", isOn: $hideInFullscreen).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.autoHideIdle, id: "autoHideIdle", description: L10n.autoHideIdleDesc) {
                        Toggle("", isOn: $autoHideWhenNoActiveSessions).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.smartSuppression, id: "smartSuppression", description: L10n.smartSuppressionDesc) {
                        Toggle("", isOn: $smartSuppression).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.completedDisplay, id: "completedDisplay", description: L10n.completedDisplayDesc) {
                        AppStorageSlider(key: "completedLingerDuration", range: 0...600, format: "%.2fs")
                    }
                }
            }
        }
    }

    private var addServerSheet: some View {
        VStack(spacing: 16) {
            Text("Add Remote Server")
                .font(.system(size: 16, weight: .semibold))

            VStack(spacing: 8) {
                HStack {
                    Text("Label:").frame(width: 80, alignment: .trailing)
                    TextField("e.g. dev-server", text: $serverLabel)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 250)
                }
                HStack {
                    Text("Host:").frame(width: 80, alignment: .trailing)
                    TextField("e.g. 192.168.1.10", text: $serverHost)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 250)
                }
                HStack {
                    Text("Port:").frame(width: 80, alignment: .trailing)
                    TextField("22", value: $serverPort, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)
                    Spacer()
                }
                HStack {
                    Text("User:").frame(width: 80, alignment: .trailing)
                    TextField("e.g. root", text: $serverUser)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 250)
                }
                HStack {
                    Text("Identity File:").frame(width: 80, alignment: .trailing)
                    TextField("optional path to private key", text: $serverIdentityFile)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 250)
                }
            }

            HStack(spacing: 12) {
                Button("Cancel") {
                    showAddServerSheet = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

                Button("Add Server") {
                    sshManager.addServer(
                        label: serverLabel,
                        host: serverHost,
                        port: serverPort,
                        user: serverUser,
                        identityFile: serverIdentityFile.isEmpty ? nil : serverIdentityFile
                    )
                    serverLabel = ""
                    serverHost = ""
                    serverPort = 22
                    serverUser = ""
                    serverIdentityFile = ""
                    showAddServerSheet = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.blue)
                .disabled(serverLabel.isEmpty || serverHost.isEmpty || serverUser.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420, height: 300)
    }

    // MARK: - Display

    @AppStorage("mascotIconStyle") private var mascotIconStyle: MascotIconStyle = .mascot
    @AppStorage("llmRecapEnabled") private var llmRecapEnabled = false
    @AppStorage("llmRecapConsentVersion") private var llmRecapConsentVersion = 0
    @AppStorage("summaryProvider") private var summaryProvider = "zhipu"
    @AppStorage("ollamaKeepAlive") private var ollamaKeepAlive = "30s"
    @State private var summaryKeyInput = ""
    @State private var summaryKeyStatus: String?
    @State private var isSummaryConsentPresented = false
    @StateObject private var ollama = OllamaManager()

    private var summaryModelBinding: Binding<String> {
        Binding(
            get: { SummaryModelStore.model(for: summaryProvider) },
            set: { SummaryModelStore.set($0, for: summaryProvider) }
        )
    }

    private var recapEnabledBinding: Binding<Bool> {
        Binding(
            get: { llmRecapEnabled && llmRecapConsentVersion >= SummaryConsent.consentVersion },
            set: { enabled in
                if enabled {
                    if llmRecapConsentVersion >= SummaryConsent.consentVersion {
                        llmRecapEnabled = true
                        sessionManager.startRecapBackfillScheduler()
                    } else {
                        isSummaryConsentPresented = true
                    }
                } else {
                    llmRecapEnabled = false
                    sessionManager.stopRecapBackfillScheduler()
                }
            }
        )
    }

    private func saveSummaryKey() {
        let trimmed = summaryKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if APIKeyStore.save(trimmed, account: summaryProvider) {
            summaryKeyInput = ""
            summaryKeyStatus = L10n.summaryKeySaved
        } else {
            summaryKeyStatus = L10n.summaryKeySaveFailed
        }
    }

    private var modelRowDescription: String {
        summaryProvider == "ollama" ? L10n.ollamaModelDesc : L10n.summaryModelDesc
    }

    private var ollamaStatusText: String {
        switch ollama.status {
        case .missing: return L10n.ollamaMissing
        case .noModel: return L10n.ollamaNoModel
        case .ready(let name): return L10n.ollamaReady(name)
        case .pulling: return L10n.ollamaPulling
        }
    }

    private var ollamaStatusColor: Color {
        switch ollama.status {
        case .missing: return .orange
        case .noModel: return .yellow
        case .ready: return .green
        case .pulling: return .cyan
        }
    }

    private func chooseMascotImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = L10n.mascotChooseImage
        guard panel.runModal() == .OK, let url = panel.url,
              let image = NSImage(contentsOf: url) else { return }
        do {
            try CustomMascotStore.save(image)
            mascotSaveError = nil
        } catch {
            mascotSaveError = "\(L10n.mascotSaveFailed): \(error.localizedDescription)"
        }
    }

    private var displayPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            section(L10n.appearanceSection) {
                card {
                    ThemePickerView()
                    dividerLine
                    settingRow(L10n.mascotIconStyle, id: "mascotIconStyle", description: L10n.mascotIconStyleDesc) {
                        Picker("", selection: $mascotIconStyle) {
                            Text(L10n.mascotStyleMascot).tag(MascotIconStyle.mascot)
                            Text(L10n.mascotStyleAppLogo).tag(MascotIconStyle.appLogo)
                            Text(L10n.mascotStyleCustom).tag(MascotIconStyle.custom)
                        }
                        .labelsHidden()
                        .frame(width: 150)
                    }
                    if mascotIconStyle == .custom {
                        dividerLine
                        HStack(spacing: 12) {
                            Button(L10n.mascotChooseImage) { chooseMascotImage() }
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.cyan)
                            Spacer(minLength: 8)
                            Button(L10n.mascotClearImage) {
                                CustomMascotStore.clear()
                                mascotSaveError = nil
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        }
                        if let mascotSaveError {
                            Text(mascotSaveError)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                    }
                }
            }

            section(L10n.sectionSummary) {
                card {
                    settingRow(L10n.llmRecapTitle, id: "llmRecap", description: L10n.llmRecapDesc) {
                        Toggle("", isOn: recapEnabledBinding).labelsHidden()
                            .confirmationDialog(
                                L10n.summaryConsentTitle,
                                isPresented: $isSummaryConsentPresented,
                                titleVisibility: .visible
                            ) {
                                Button(L10n.summaryConsentConfirm) {
                                    SummaryConsent.accept()
                                    llmRecapConsentVersion = SummaryConsent.consentVersion
                                    llmRecapEnabled = true
                                    sessionManager.startRecapBackfillScheduler()
                                }
                                Button(L10n.isChinese ? "取消" : "Cancel", role: .cancel) { }
                            } message: {
                                Text(L10n.summaryConsentMessage)
                            }
                    }
                    dividerLine
                    settingRow(L10n.summaryProvider, id: "summaryProvider",
                               description: SummaryProviderPreset.preset(summaryProvider).note ?? L10n.summaryProviderDesc) {
                        Picker("", selection: $summaryProvider) {
                            ForEach(SummaryProviderPreset.all) { preset in
                                Text(preset.title).tag(preset.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }
                    if summaryProvider != "ollama" {
                        dividerLine
                        settingRow(L10n.summaryAPIKey, id: "summaryAPIKey", description: L10n.summaryAPIKeyDesc) {
                            HStack(spacing: 6) {
                                SecureField("sk-…", text: $summaryKeyInput)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 170)
                                Button(L10n.save) { saveSummaryKey() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.cyan)
                            }
                            if let summaryKeyStatus {
                                Text(summaryKeyStatus)
                                    .font(.system(size: 10))
                                    .foregroundStyle(summaryKeyStatus == L10n.summaryKeySaved ? .green : .orange)
                            }
                        }
                    }
                    dividerLine
                    settingRow(L10n.summaryModel, id: "summaryModel", description: modelRowDescription) {
                        if summaryProvider == "ollama" {
                            HStack(spacing: 6) {
                                Picker("", selection: summaryModelBinding) {
                                    Text(L10n.ollamaFirstModel).tag("")
                                    ForEach(ollama.installedModels, id: \.self) { name in
                                        Text(name).tag(name)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 150)
                                Menu {
                                    ForEach(OllamaManager.recommended) { item in
                                        Button("\(item.id) · \(item.size) — \(item.note)") {
                                            ollama.pull(model: item.id)
                                        }
                                    }
                                } label: {
                                    Image(systemName: "arrow.down.circle")
                                        .font(.system(size: 12))
                                }
                                .menuStyle(.borderlessButton)
                                .frame(width: 22)
                                .help(L10n.ollamaPullHelp)
                            }
                        } else {
                            TextField("gpt-4o-mini", text: summaryModelBinding)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 170)
                        }
                    }
                    if summaryProvider == "ollama" {
                        dividerLine
                        settingRow(L10n.ollamaKeepAlive, id: "ollamaKeepAlive", description: L10n.ollamaKeepAliveDesc) {
                            Picker("", selection: $ollamaKeepAlive) {
                                Text("30s").tag("30s")
                                Text("2m").tag("2m")
                                Text("5m").tag("5m")
                                Text(L10n.ollamaKeepForever).tag("-1")
                            }
                            .labelsHidden()
                            .frame(width: 110)
                        }
                        dividerLine
                        HStack(spacing: 8) {
                            Circle()
                                .fill(ollamaStatusColor)
                                .frame(width: 6, height: 6)
                            Text(ollamaStatusText)
                                .font(.system(size: 11))
                                .foregroundStyle(IslandStyle.secondaryText)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            switch ollama.status {
                            case .missing:
                                Button(L10n.ollamaGet) { ollama.openDownloadPage() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.cyan)
                            case .noModel:
                                Button(L10n.ollamaPull) { ollama.pull() }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.cyan)
                            case .pulling:
                                Text(ollama.progress)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 150, alignment: .trailing)
                            case .ready:
                                EmptyView()
                            }
                        }
                        .task { await ollama.refresh() }
                    }
                }
            }

            section(L10n.sectionDisplay) {
                card {
                    settingRow(L10n.islandWidth, id: "islandWidth", description: L10n.islandWidthDesc) {
                        AppStorageSlider(key: "islandWidth", range: 40...600, format: "%.2fpt")
                    }
                    dividerLine
                    settingRow(L10n.islandHeight, id: "islandHeight", description: L10n.islandHeightDesc) {
                        AppStorageSlider(key: "islandHeight", range: 8...120, format: "%.2fpt")
                    }
                    dividerLine
                    settingRow(L10n.panelWidth, id: "panelWidth", description: L10n.panelWidthDesc) {
                        AppStorageSlider(key: "panelWidth", range: 320...600, format: "%.2fpt")
                    }
                    dividerLine
                    settingRow(L10n.panelMaxHeight, id: "panelMaxHeight", description: L10n.panelMaxHeightDesc) {
                        AppStorageSlider(key: "panelMaxHeight", range: 320...700, format: "%.2fpt")
                    }
                    dividerLine
                    settingRow(L10n.compactBadges, id: "compactBadges", description: L10n.compactBadgesDesc) {
                        Toggle("", isOn: $compactBadgesInExpandedView).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.recapOnlyCards, id: "recapOnlyCards", description: L10n.recapOnlyCardsDesc) {
                        Toggle("", isOn: $recapOnlyCards).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.activeWindow, id: "activeWindow", description: L10n.activeWindowDesc) {
                        Picker("", selection: $activeWindowHours) {
                            Text("6h").tag(6)
                            Text("12h").tag(12)
                            Text("24h").tag(24)
                            Text("72h").tag(72)
                            Text(L10n.allSessions).tag(0)
                        }
                        .labelsHidden()
                        .frame(width: 96)
                    }
                    dividerLine
                    settingRow(L10n.showTimestamps, id: "showTimestamps", description: L10n.showTimestampsDesc) {
                        Toggle("", isOn: $displayTimestamp).labelsHidden()
                    }
                }
            }

            section(L10n.sectionInteraction) {
                card {
                    settingRow(L10n.hoverToExpandPanel, id: "hoverToExpand", description: L10n.hoverToExpandPanelDesc) {
                        Toggle("", isOn: $hoverToExpandPanel).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.scrollDownToExpand, id: "scrollDownToExpand", description: L10n.scrollDownToExpandDesc) {
                        Toggle("", isOn: $scrollDownToExpandPanel).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.reduceMotion, id: "reduceMotion", description: L10n.reduceMotionDesc) {
                        Toggle("", isOn: $reduceMotion).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.animationIntensity, id: "animationIntensity", description: L10n.animationIntensityDesc) {
                        Picker("", selection: $animationIntensity) {
                            ForEach(IslandAnimationIntensity.allCases, id: \.rawValue) { intensity in
                                Text(intensity.localizedTitle).tag(intensity.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 180)
                        .disabled(reduceMotion)
                    }
                }
            }

            section(L10n.sectionCollapsedModules) {
                card {
                    settingRow(L10n.showCollapsedAgentIcon, id: "showCollapsedAgentIcon", description: L10n.showCollapsedAgentIconDesc) {
                        Toggle("", isOn: $showCollapsedAgentIcon).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.mascotGuideTitle, id: "mascotGuide", description: L10n.mascotGuideSummary) {
                        Button(L10n.mascotGuideTitle) { showMascotGuide = true }
                            .accessibilityIdentifier("preferences.mascot-guide-button")
                            .sheet(isPresented: $showMascotGuide) { MascotGuideView() }
                    }
                    dividerLine
                    settingRow(L10n.collapsedRecentTaskLimit, id: "collapsedRecentTaskLimit",
                               description: L10n.collapsedRecentTaskLimitDesc(CollapsedTaskSelection.normalizedLimit(collapsedRecentTaskLimit))) {
                        Picker("", selection: Binding(
                            get: { CollapsedTaskSelection.normalizedLimit(collapsedRecentTaskLimit) },
                            set: { collapsedRecentTaskLimit = CollapsedTaskSelection.normalizedLimit($0) }
                        )) {
                            ForEach(CollapsedTaskSelection.limitRange, id: \.self) { limit in
                                Text("\(limit)").tag(limit)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 180)
                        .disabled(!showCollapsedAgentIcon)
                        .accessibilityIdentifier("preferences.collapsed-recent-task-limit")
                        .accessibilityLabel(L10n.collapsedRecentTaskLimit)
                    }
                    dividerLine
                    settingRow(L10n.showCollapsedSessionCount, id: "showCollapsedSessionCount", description: L10n.showCollapsedSessionCountDesc) {
                        Toggle("", isOn: $showCollapsedSessionCount).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.showCollapsedQuota, id: "showCollapsedQuota", description: L10n.showCollapsedQuotaDesc) {
                        Toggle("", isOn: $showCollapsedQuota).labelsHidden()
                    }
                }
            }

            section(L10n.sectionActivityTicker) {
                card {
                    settingRow(L10n.showActivityTicker, id: "showActivityTicker", description: L10n.showActivityTickerDesc) {
                        Toggle("", isOn: $showActivityTicker).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.tickerContentMode, id: "tickerContentMode", description: L10n.tickerContentModeDesc) {
                        Picker("", selection: $tickerContentMode) {
                            ForEach(CollapsedTickerContentMode.allCases, id: \.rawValue) { mode in
                                Text(mode.localizedTitle).tag(mode.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                    }
                    dividerLine
                    settingRow(L10n.activityTickerSpeed, id: "tickerSpeed", description: L10n.activityTickerSpeedDesc) {
                        AppStorageSlider(key: "tickerSpeed", range: 10...60, format: "%.2fpt/s")
                    }
                }
            }

            section(L10n.sectionMicroMotion) {
                card {
                    settingRow(L10n.symbolEffectsEnabled, id: "symbolEffectsEnabled", description: L10n.symbolEffectsEnabledDesc) {
                        Toggle("", isOn: $symbolEffectsEnabled).labelsHidden()
                    }
                }
            }

            section(L10n.sectionHaptics) {
                card {
                    settingRow(L10n.hapticIntensity, id: "hapticIntensity", description: hapticIntensityDescription) {
                        Picker("", selection: $hapticIntensity) {
                            ForEach(IslandHapticIntensity.allCases, id: \.rawValue) { level in
                                Text(level.localizedTitle).tag(level.rawValue)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 160)
                    }
                }
            }
        }
    }

    /// 触觉强度说明：同时给出当前档位的具体覆盖面，因为「强度」在本实现里
    /// 控制的是**事件覆盖范围**而非振动幅度（公开 API 无幅度控制能力）。
    private var hapticIntensityDescription: String {
        IslandHapticIntensity.resolve(rawValue: hapticIntensity).localizedDescription
    }

    // MARK: - Integration

    private var integrationPane: some View {
        let counterpart = AppSwitcher.shared.otherIsland ?? .xnook
        let status = AppSwitcher.shared.peerStatus(for: counterpart)

        return VStack(alignment: .leading, spacing: 20) {
            section(L10n.sectionIslandSwitching) {
                card {
                    settingRow(L10n.enableSwipeSwitch, id: "enableSwipeSwitch", description: L10n.enableSwipeSwitchDesc) {
                        Toggle("", isOn: $swipeSwitchEnabled).labelsHidden()
                    }
                    dividerLine
                    settingRow(L10n.switchSensitivity, id: "switchSensitivity", description: L10n.switchSensitivityDesc) {
                        Picker("", selection: $swipeSensitivity) {
                            Text(L10n.sensitivityLow).tag(IslandSwitchSensitivity.low.rawValue)
                            Text(L10n.sensitivityMedium).tag(IslandSwitchSensitivity.medium.rawValue)
                            Text(L10n.sensitivityHigh).tag(IslandSwitchSensitivity.high.rawValue)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 180)
                    }
                    dividerLine
                    settingRow(L10n.startupDisplay, id: "startupDisplay", description: L10n.startupDisplayDesc) {
                        Picker("", selection: $startupDisplayMode) {
                            Text(L10n.startupLastUsed).tag(IslandStartupDisplayMode.lastUsed.rawValue)
                            Text("X Nook").tag(IslandStartupDisplayMode.xnook.rawValue)
                            Text("X Island").tag(IslandStartupDisplayMode.xisland.rawValue)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                    }
                }
            }

            section(L10n.sectionCompanionIsland) {
                card {
                    row(counterpart.displayName, subtitle: counterpartStatusSummary(status)) {
                        StatusPill(
                            title: status.isRunning ? L10n.statusRunning : L10n.statusStopped,
                            color: status.isRunning ? .green : .secondary
                        )
                    }
                    dividerLine
                    settingRow(L10n.counterpartInstalled, id: "counterpartInstalled", description: L10n.counterpartInstalledDesc) {
                        StatusPill(
                            title: status.isInstalled ? L10n.statusInstalled : L10n.statusMissing,
                            color: status.isInstalled ? .green : .secondary
                        )
                    }
                    dividerLine
                    settingRow(L10n.counterpartProtocol, id: "counterpartProtocol", description: L10n.counterpartProtocolDesc) {
                        StatusPill(
                            title: status.isProtocolConfigured ? L10n.statusReady : L10n.statusMisconfigured,
                            color: status.isProtocolConfigured ? .green : .orange
                        )
                    }
                    dividerLine
                    settingRow(L10n.testSwitch, id: "testSwitch", description: L10n.testSwitchDesc) {
                        Button(L10n.testSwitchButton) {
                            AppSwitcher.shared.switchToIslandWithPreview(named: counterpart.rawValue, direction: .left)
                        }
                        .controlSize(.small)
                        .disabled(!status.isInstalled || !status.isProtocolConfigured)
                    }
                }
            }
        }
    }

    // MARK: - Agents

    private var agentsPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            agentIntegrationEntry
            section(L10n.sectionCLIHooks) {
                card {
                    ForEach(Array(AgentType.allCases.filter(\.isSupported).enumerated()), id: \.element.id) { index, agent in
                        hookRow(agent)
                        if index < AgentType.allCases.filter(\.isSupported).count - 1 {
                            dividerLine
                        }
                    }
                }

                Button(integrationCopy("管理接入与授权", "Manage connections and authorization")) {
                    AppDelegate.shared?.showIntegrationSetup()
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.blue)
                .accessibilityIdentifier("preferences.integration-setup.manage")

                Text(integrationCopy("配置完成不代表已连接。首次授权或信任请在对应客户端确认。",
                                     "A prepared configuration does not confirm a connection. Complete any first-time authorization or trust in the original app."))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            section(L10n.sectionIDEIntegration) {
                card {
                    ideRow(name: "VS Code", bundleId: "com.microsoft.VSCode")
                    dividerLine
                    ideRow(name: "Cursor", bundleId: "com.todesktop.230313mzl4w4u92")
                    dividerLine
                    ideRow(name: "Windsurf", bundleId: "com.codeium.windsurf")
                    dividerLine
                    ideRow(name: "Trae", bundleId: "com.trae.app")
                    dividerLine
                    ideRow(name: "Trae CN", bundleId: "cn.trae.app")
                    dividerLine
                    ideRow(name: "TRAE SOLO CN", bundleId: "cn.trae.solo.app")
                }

                Text("Extensions enable direct terminal-tab jumping from the island.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }

            section(L10n.sectionUsageTracking) {
                card {
                    providerRow("Anthropic", enabled: $anthropicEnabled, key: $anthropicAPIKey,
                                provider: "anthropic", placeholder: "sk-ant-...")
                    dividerLine
                    providerRow("OpenAI", enabled: $openAIEnabled, key: $openAIAPIKey,
                                provider: "openai", placeholder: "sk-...")
                    dividerLine
                    providerRow("Kimi (Moonshot)", enabled: $kimiEnabled, key: $kimiAPIKey,
                                provider: "kimi", placeholder: "sk-...")
                    dividerLine
                    providerRow("DeepSeek", enabled: $deepseekEnabled, key: $deepseekAPIKey,
                                provider: "deepseek", placeholder: "sk-...")
                    dividerLine
                    providerRow("GLM (Zhipu)", enabled: $glmEnabled, key: $glmAPIKey,
                                provider: "glm", placeholder: "...")
                }
            }

            section(L10n.sectionRemoteServers) {
                card {
                    if sshManager.servers.isEmpty {
                        Text(L10n.noRemoteServers)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(sshManager.servers) { server in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(server.connected ? Color.green : Color.gray.opacity(0.4))
                                            .frame(width: 6, height: 6)
                                        Text(server.label)
                                            .font(.system(size: 13, weight: .medium))
                                        Text("\(server.user)@\(server.host):\(server.port)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                    Spacer()
                                    HStack(spacing: 8) {
                                        Button("Test") {
                                            Task {
                                                serverConnectionStatus = try? await sshManager.verifyConnection(for: server)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.blue)
                                        Button("Remove") {
                                            sshManager.removeServer(server)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.red.opacity(0.7))
                                    }
                                }
                                if let status = serverConnectionStatus, !status.isEmpty {
                                    Text(status)
                                        .font(.system(size: 10))
                                        .foregroundStyle(status == "OK" ? .green : .red.opacity(0.7))
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    dividerLine
                    Button("Add Remote Server...") {
                        showAddServerSheet = true
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.blue)
                }
            }
        }
        .onAppear {
            anthropicAPIKey = QuotaTracker.loadAPIKey(for: "anthropic") ?? ""
            openAIAPIKey = QuotaTracker.loadAPIKey(for: "openai") ?? ""
            kimiAPIKey = QuotaTracker.loadAPIKey(for: "kimi") ?? ""
            deepseekAPIKey = QuotaTracker.loadAPIKey(for: "deepseek") ?? ""
            glmAPIKey = QuotaTracker.loadAPIKey(for: "glm") ?? ""
        }
        .task {
            await AppDelegate.shared?.integrationSetupManager.refreshIfIdle()
        }
        .sheet(isPresented: $showAddServerSheet) {
            addServerSheet
        }
    }

    // MARK: - Sound

    private var soundPane: some View {
        @Bindable var engine = audioEngine
        return VStack(alignment: .leading, spacing: 20) {
            section(L10n.sectionPlayback) {
                card {
                    row(L10n.soundEnabled) {
                        Toggle("", isOn: Binding(
                            get: { !engine.isMuted },
                            set: { engine.isMuted = !$0 }
                        )).labelsHidden()
                    }
                    dividerLine
                    row(L10n.volume) {
                        Slider(value: Binding(
                            get: { Double(engine.volume) },
                            set: { engine.volume = Float($0) }
                        ), in: 0...1)
                        .frame(width: 140)
                    }
                }
            }

            section(L10n.quietHours) {
                card {
                    row(L10n.enableQuietHours) {
                        Toggle("", isOn: $quietHoursEnabled).labelsHidden()
                    }
                    if quietHoursEnabled {
                        dividerLine
                        row(L10n.fromTime) {
                            timePicker(selection: $quietHoursStart)
                        }
                        dividerLine
                        row(L10n.toTime) {
                            timePicker(selection: $quietHoursEnd)
                        }
                        row(L10n.statusLabel, subtitle: quietHoursStatusText) {
                            Circle()
                                .fill(engine.isQuietHoursActive ? Color.orange : Color.green.opacity(0.5))
                                .frame(width: 8, height: 8)
                        }
                    }
                }
            }

            section(L10n.muteRules) {
                card {
                    let rules = audioEngine.muteRules
                    if rules.isEmpty {
                        Text(L10n.noRules)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(rules) { rule in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("/\(rule.pattern)/")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(rule.matchField.displayName)
                                        .font(.system(size: 9))
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { newValue in
                                        var updated = audioEngine.muteRules
                                        if let idx = updated.firstIndex(where: { $0.id == rule.id }) {
                                            updated[idx].isEnabled = newValue
                                            audioEngine.muteRules = updated
                                        }
                                    }
                                )).labelsHidden()
                                Button {
                                    var updated = audioEngine.muteRules
                                    updated.removeAll { $0.id == rule.id }
                                    audioEngine.muteRules = updated
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.red.opacity(0.5))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    dividerLine
                    HStack(spacing: 8) {
                        TextField(L10n.regexPattern, text: $newRulePattern)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                            .frame(width: 140)
                        Picker("", selection: $newRuleField) {
                            ForEach(MatchField.allCases, id: \.rawValue) { field in
                                Text(field.displayName).tag(field)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 120)
                        Spacer()
                        Button(L10n.addRule) {
                            guard !newRulePattern.isEmpty else { return }
                            var updated = audioEngine.muteRules
                            updated.append(MuteRule(pattern: newRulePattern, matchField: newRuleField))
                            audioEngine.muteRules = updated
                            newRulePattern = ""
                        }
                        .controlSize(.small)
                        .disabled(newRulePattern.isEmpty)
                    }
                }
            }

            section(L10n.sectionEvents) {
                card {
                    ForEach(Array(SoundEvent.allCases.enumerated()), id: \.element.id) { index, event in
                        soundEventRow(event)
                        if index < SoundEvent.allCases.count - 1 {
                            dividerLine
                        }
                    }
                }
            }

            section(L10n.sectionSoundPack) {
                card {
                    if let packName = audioEngine.soundPackName {
                        row("Current") {
                            HStack(spacing: 8) {
                                Text(packName)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Button("Remove") { audioEngine.clearSoundPack() }
                                    .controlSize(.small)
                            }
                        }
                        dividerLine
                    }

                    row(audioEngine.hasCustomSoundPack ? "Change Pack" : "Load Pack") {
                        Button(audioEngine.hasCustomSoundPack ? "Choose..." : "Load...") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.allowsMultipleSelection = false
                            panel.message = "Select a folder with sound files (session_start.wav, error.aiff, etc.)"
                            if panel.runModal() == .OK, let url = panel.url {
                                audioEngine.loadSoundPack(from: url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - History

    private var historySessions: [HistorySessionRow] { historyBrowser.sessions }

    private var historyPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            if persistenceManager.lastSaveError != nil || !sessionManager.unsavedSessionIDs.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label(L10n.historySaveFailed, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                    Button(L10n.retryHistorySave) { sessionManager.retryPendingHistorySaves() }
                        .disabled(persistenceManager.modelContainer == nil || sessionManager.unsavedSessionIDs.isEmpty)
                }
            }
            section(L10n.historyRetentionDays) {
                card {
                    row(L10n.historyRetentionDays) {
                        Picker("", selection: $historyRetentionDays) {
                            Text("7 days").tag(7)
                            Text("14 days").tag(14)
                            Text("30 days").tag(30)
                            Text("90 days").tag(90)
                            Text(L10n.neverOption).tag(Int.max)
                        }
                        .pickerStyle(.menu)
                        .frame(width: 100)
                    }
                }
            }

            section(L10n.sectionHistory) {
                HStack {
                    TextField(L10n.searchSessions, text: $historyQuery)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { startHistoryTask { await historyBrowser.searchAsync(historyQuery, in: persistenceManager) } }
                        .accessibilityIdentifier("preferences.history.search")
                    Button(L10n.searchHistory) { startHistoryTask { await historyBrowser.searchAsync(historyQuery, in: persistenceManager) } }
                    if !historyQuery.isEmpty {
                        Button(L10n.clearHistorySearch) {
                            historyQuery = ""
                            startHistoryTask { await historyBrowser.searchAsync("", in: persistenceManager) }
                        }
                    }
                }
                if historyBrowser.error == nil, historyBrowser.hasLoaded {
                    historyPageNavigation
                }
                card {
                    historyExportControls
                    dividerLine
                    if let error = historyBrowser.error {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(L10n.historyReadFailed, systemImage: "exclamationmark.triangle")
                            Text(error).font(.system(size: 11)).textSelection(.enabled)
                            Button(L10n.retryHistoryRead) { startHistoryTask { await historyBrowser.reloadAsync(from: persistenceManager) } }
                        }
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("preferences.history.read-error")
                    } else if !historyBrowser.hasLoaded || historyBrowser.isLoading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if historySessions.isEmpty {
                        Text(historyBrowser.query.isEmpty ? L10n.noHistory : L10n.noHistoryMatches)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .center)
                    } else {
                        ForEach(historySessions, id: \.sessionId) { session in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.displayTitle)
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                    HStack(spacing: 8) {
                                        Text(session.agentType.shortName)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                        if session.completionNeedsReview {
                                            Label(L10n.completedNeedsReview, systemImage: "sparkle")
                                                .font(.system(size: 11)).foregroundStyle(.orange)
                                        }
                                        Text(session.formattedDuration)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                        if session.observationEndedAt != nil {
                                            Text(L10n.observationInterrupted)
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                        }
                                        if let completed = session.completedAt ?? session.observationEndedAt {
                                            Text(completed.formatted(date: .abbreviated, time: .shortened))
                                                .font(.system(size: 11))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                }
                                Spacer()
                                if session.completionNeedsReview {
                                    Button(L10n.markCompletionReviewed) {
                                        if let visible = sessionManager.sessions.first(where: { $0.id == session.sessionId }),
                                           visible.completedAt == session.completedAt {
                                            sessionManager.markCompletionReviewed(sessionID: session.sessionId)
                                        }
                                        startHistoryTask {
                                            do {
                                                try await persistenceManager.markHistoryCompletionReviewedAsync(
                                                    sessionID: session.sessionId, completedAt: session.completedAt)
                                                historyOperationError = nil
                                                await historyBrowser.reloadAsync(from: persistenceManager)
                                            } catch { if !Task.isCancelled { historyOperationError = error.localizedDescription } }
                                        }
                                    }
                                    .font(.system(size: 10))
                                }
                                Button {
                                    startHistoryTask {
                                        do {
                                            try await persistenceManager.deleteHistoryAsync(sessionID: session.sessionId)
                                            try sessionManager.removeApprovalGraph(sessionID: session.sessionId)
                                            historyOperationError = nil
                                            await historyBrowser.reloadAsync(from: persistenceManager)
                                        } catch { if !Task.isCancelled { historyOperationError = error.localizedDescription } }
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.red.opacity(0.5))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                        }
                    }

                }
            }
        }
        .task {
            await applyHistoryRetention()
        }
        .onChange(of: historyRetentionDays) { _, _ in
            startHistoryTask { await applyHistoryRetention() }
        }
        .onChange(of: persistenceManager.revision) { _, _ in
            startHistoryTask { await historyBrowser.reloadAsync(from: persistenceManager) }
        }
        .confirmationDialog(L10n.clearHistory, isPresented: $isConfirmingHistoryClear, titleVisibility: .visible) {
            Button(L10n.clearHistory, role: .destructive) {
                startHistoryTask {
                    do {
                        try await persistenceManager.cleanupAsync(olderThanDays: 0)
                        historyOperationError = nil
                        await historyBrowser.reloadAsync(from: persistenceManager)
                    } catch { if !Task.isCancelled { historyOperationError = error.localizedDescription } }
                }
            }
            Button(L10n.isChinese ? "取消" : "Cancel", role: .cancel) { }
        } message: {
            Text(L10n.historyClearScope)
        }
        .onDisappear {
            historyTask?.cancel(); exportTask?.cancel(); historyBrowser.cancel()
        }
    }

    private func startHistoryTask(_ operation: @escaping @MainActor () async -> Void) {
        historyTask?.cancel()
        historyTask = Task { await operation() }
    }

    private func applyHistoryRetention() async {
        await HistoryRetentionMaintenance(manager: persistenceManager, defaults: AppPreferences.defaults).runInBackground()
        guard !Task.isCancelled else { return }
        await historyBrowser.reloadAsync(from: persistenceManager)
    }

    private var historyExportControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                Button(L10n.exportAllHistory) { batchExportHistory() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.blue)
                    .accessibilityIdentifier("preferences.history.export-all")
                    .disabled(isExportingHistory)
                if isExportingHistory {
                    ProgressView().controlSize(.small)
                    Button(L10n.isChinese ? "取消导出" : "Cancel export") { exportTask?.cancel() }
                }
                Button(L10n.clearHistory) {
                    isConfirmingHistoryClear = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.red)
                .disabled(historyBrowser.error != nil || historyBrowser.totalCount == 0)
            }
            Text(L10n.historyExportScope).font(.system(size: 11)).foregroundStyle(.secondary)
            if let error = historyOperationError { Text(error).foregroundStyle(.orange).font(.system(size: 11)) }
            if let error = historyExportError {
                Label(L10n.historyExportFailed, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(error).font(.system(size: 11)).textSelection(.enabled)
            } else if let url = exportedHistoryURL {
                HStack {
                    Text(L10n.historyExportSucceeded(exportedHistoryCount)).font(.system(size: 11))
                    Button(L10n.showHistoryExport) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }
    }

    private var historyPageNavigation: some View {
        HStack {
            Button(L10n.historyPreviousPage) { startHistoryTask { await historyBrowser.previousPageAsync(in: persistenceManager) } }
                .disabled(!historyBrowser.canGoBack || historyBrowser.isLoading)
                .accessibilityIdentifier("preferences.history.previous")
            Spacer()
            Text(L10n.historyPageSummary(historyBrowser.pageIndex + 1, historyBrowser.pageCount, historyBrowser.totalCount))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            Button(L10n.historyNextPage) { startHistoryTask { await historyBrowser.nextPageAsync(in: persistenceManager) } }
                .disabled(!historyBrowser.canGoForward || historyBrowser.isLoading)
                .accessibilityIdentifier("preferences.history.next")
        }
    }

    // MARK: - About

    private var aboutPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            section(L10n.sectionApplication) {
                card {
                    row(L10n.aboutVersion) {
                        Text(appVersionText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    dividerLine
                    row(L10n.aboutSocket) {
                        Text("~/.xisland/di.sock")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    dividerLine
                    row(L10n.aboutBridge) {
                        Text("~/.xisland/bin/di-bridge")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            section(L10n.sectionUpdates) {
                card {
                    row(L10n.aboutCurrentVersion) {
                        Text(updateManager.currentVersion)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    dividerLine
                    row(L10n.aboutLatestRelease) {
                        Text(updateLatestReleaseText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    dividerLine
                    row(L10n.aboutLastChecked) {
                        Text(updateLastCheckedText)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    dividerLine
                    row(L10n.aboutStatus, subtitle: updateStatusDetailText) {
                        Text(updateManager.statusTitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(updateStatusColor)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier(TestAccessibility.updateStatusLabel)
                    }
                    dividerLine
                    row(L10n.aboutAutoCheck) {
                        Toggle("", isOn: Binding(
                            get: { updateManager.autoCheckForUpdates },
                            set: { newValue in
                                updateManager.autoCheckForUpdates = newValue
                                if newValue {
                                    updateManager.startAutoCheck()
                                } else {
                                    updateManager.stopAutoCheck()
                                }
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    dividerLine
                    row(L10n.isChinese ? "自动下载更新" : "Download updates automatically",
                        subtitle: L10n.isChinese ? "默认开。后台下载并完成签名与 SHA-256 校验。" : "On by default. Downloads and verifies updates in the background.") {
                        Toggle("", isOn: Binding(
                            get: { updateManager.autoDownloadUpdates },
                            set: { updateManager.autoDownloadUpdates = $0 }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    dividerLine
                    row(L10n.isChinese ? "自动安装更新" : "Install updates automatically",
                        subtitle: L10n.isChinese ? "默认关。仅在无待办任务、无编辑草稿且未连接手机时自动安装。" : "Off by default. Installs only when idle with no active tasks, drafts, or phone sessions.") {
                        Toggle("", isOn: Binding(
                            get: { updateManager.autoInstallUpdates },
                            set: { updateManager.autoInstallUpdates = $0 }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    dividerLine
                    row(L10n.aboutActions) {
                        HStack(spacing: 8) {
                            Button(updateManager.checkActionTitle) {
                                Task { @MainActor in
                                    await updateManager.checkForUpdatesAndMaybePrepare()
                                }
                            }
                            .controlSize(.small)
                            .disabled(isCheckingForUpdates || isInstallingUpdate)
                            .accessibilityIdentifier(TestAccessibility.updateCheckButton)

                            if let action = updateManager.installActionTitle {
                                Button(action) {
                                    Task { @MainActor in await updateManager.installUpdate() }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                                .accessibilityIdentifier(TestAccessibility.updateInstallButton)
                            }
                        }
                    }
                }
            }

            section(L10n.sectionMaintenance) {
                card {
                    row("Reconfigure Hooks") {
                        Button("Run Now") { Task { await ZeroConfigManager.configureAllAgents() } }
                            .controlSize(.small)
                    }
                    dividerLine
                    row("Repair Hooks") {
                        Button("Check & Fix") {
                            Task {
                                await ZeroConfigManager.repairHooksIfNeeded()
                                await AppDelegate.shared?.integrationSetupManager.prepareAll()
                            }
                        }
                            .controlSize(.small)
                    }
                }
            }

            section(L10n.sectionSessions) {
                card {
                    row("Active") {
                        Text("\(sessionManager.activeSessions.count)")
                            .foregroundStyle(.secondary)
                    }
                    dividerLine
                    row("Total tracked") {
                        Text("\(sessionManager.sessions.count)")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            section(integrationCopy("手机查看端（扫码连接）", "Phone Companion (QR Pairing)")) {
                companionPairingCard
            }

            section("iPhone / Apple Watch") {
                card {
                    row("Broadcast to companion",
                        subtitle: "把会话标题与项目名发送到同一 Wi-Fi 下的 iPhone。默认关闭。") {
                        Toggle("", isOn: $companionBroadcastEnabled)
                            .labelsHidden()
                            .onChange(of: companionBroadcastEnabled) { _, _ in
                                CompanionSettings.apply()
                            }
                    }
                    dividerLine
                    row("Allow remote approvals",
                        subtitle: "允许在 iPhone 或手表上批准、拒绝与回答。关闭时只能查看。") {
                        Toggle("", isOn: $companionRemoteDecisions)
                            .labelsHidden()
                            .disabled(!companionBroadcastEnabled)
                            .onChange(of: companionRemoteDecisions) { _, _ in
                                CompanionSettings.apply()
                            }
                    }
                }
            }
        }
    }

    // MARK: - Phone QR pairing

    private var companionPairingCard: some View {
        card {
            row(integrationCopy("扫码配对", "QR pairing"),
                subtitle: integrationCopy("默认关闭。开启后在局域网启动本地信令与画面服务，手机扫码即可查看画面并按下方权限审批或输入。",
                                          "Off by default. Starts local signaling and stream host on your LAN; scan from your phone to connect.")) {
                HStack(spacing: 8) {
                    companionStatePill
                    Button(companionToggleLabel) {
                        if companionHost.state == .ready {
                            companionHost.stop()
                        } else if case .starting = companionHost.state {
                            companionHost.stop()
                        } else {
                            companionHost.start()
                        }
                    }
                    .controlSize(.small)
                }
            }
            if case .starting(let message) = companionHost.state {
                dividerLine
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            if case .failed(let message) = companionHost.state {
                dividerLine
                VStack(alignment: .leading, spacing: 8) {
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                    if companionHost.needsRootSelection {
                        Button(integrationCopy("选择 companion-48h 目录…", "Choose companion-48h folder…")) {
                            chooseCompanionRootDirectory()
                        }
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            if companionHost.state == .ready, let qrImage = companionHost.qrImage {
                dividerLine
                HStack(alignment: .top, spacing: 14) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 156, height: 156)
                        .padding(8)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(integrationCopy("用手机相机或 X Island 手机端扫描此二维码",
                                             "Scan with your phone camera or X Island mobile app"))
                            .font(.system(size: 12.5, weight: .semibold))
                        if let ip = companionHost.lanIP, let hPort = companionHost.hostPort {
                            Text("http://\(ip):\(hPort)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        Text(companionExpiryLabel)
                            .font(.system(size: 11))
                            .foregroundStyle(companionHost.remainingSeconds <= 60 ? .orange : .secondary)
                        Text(integrationCopy("配对码仅驻留内存、单次有效；请与 Mac 连接同一 Wi-Fi。",
                                             "Token stays in memory only and works once. Keep phone and Mac on the same Wi-Fi."))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Button(integrationCopy("刷新二维码", "Refresh QR")) {
                                companionHost.refreshPairing()
                            }
                            .controlSize(.small)
                            Button(companionLinkCopied
                                   ? integrationCopy("已复制", "Copied")
                                   : integrationCopy("复制链接", "Copy Link")) {
                                if companionHost.copyPairingLink() {
                                    companionLinkCopied = true
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                                        companionLinkCopied = false
                                    }
                                }
                            }
                            .controlSize(.small)
                            Button(integrationCopy("浏览器预览", "Preview")) {
                                companionHost.openPairingInBrowser()
                            }
                            .controlSize(.small)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            if companionHost.availableInterfaces.count > 1 {
                dividerLine
                row(integrationCopy("连接地址", "Network interface"),
                    subtitle: integrationCopy("已自动过滤虚拟网桥与代理 TUN，优先选择物理网卡。",
                                              "Filters virtual bridges and proxy TUNs; prefers physical NICs.")) {
                    Picker("", selection: Binding(
                        get: { companionHost.selectedInterfaceName },
                        set: { companionHost.selectInterface($0) }
                    )) {
                        ForEach(companionHost.availableInterfaces) { iface in
                            Text(iface.label).tag(iface.name)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }
            }
            if !companionHost.pairedDevices.isEmpty {
                dividerLine
                VStack(alignment: .leading, spacing: 8) {
                    Text(integrationCopy("已配对设备", "Paired devices"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(companionHost.pairedDevices) { device in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.displayName)
                                    .font(.system(size: 12, weight: .medium))
                                Text("\(device.scopeSummary)\(device.fingerprintShort.isEmpty ? "" : " · \(device.fingerprintShort.prefix(8))")")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            StatusPill(
                                title: device.isActive
                                    ? integrationCopy("已连接", "Active")
                                    : integrationCopy(device.status == "revoked" ? "已撤销" : "已过期",
                                                      device.status == "revoked" ? "Revoked" : "Expired"),
                                color: device.isActive ? .green : .secondary
                            )
                            if device.isActive {
                                Button(integrationCopy("撤销", "Revoke")) {
                                    companionHost.revokeDevice(pairingId: device.id)
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            dividerLine
            row(integrationCopy("允许手机审批", "Allow phone approvals"),
                subtitle: integrationCopy("开启后手机可批准或拒绝待审请求（切换后自动刷新二维码）。",
                                          "Allows approve/deny from phone (refreshes QR when toggled).")) {
                Toggle("", isOn: Binding(
                    get: { companionHost.allowApprove },
                    set: { companionHost.allowApprove = $0 }
                ))
                .labelsHidden()
            }
            dividerLine
            row(integrationCopy("允许手机输入文字", "Allow phone text input"),
                subtitle: integrationCopy("开启后手机可向当前 Mac 焦点发送文字（切换后自动刷新二维码）。",
                                          "Allows sending text to the active Mac focus (refreshes QR when toggled).")) {
                Toggle("", isOn: Binding(
                    get: { companionHost.allowInput },
                    set: { companionHost.allowInput = $0 }
                ))
                .labelsHidden()
            }
            dividerLine
            row(integrationCopy("系统权限", "System permissions"),
                subtitle: integrationCopy("查看画面需屏幕录制；输入文字需辅助功能。",
                                          "Screen Recording for viewing; Accessibility for text input.")) {
                HStack(spacing: 6) {
                    StatusPill(
                        title: integrationCopy(companionHost.screenRecordingGranted ? "录屏已开" : "录屏未开",
                                               companionHost.screenRecordingGranted ? "Screen OK" : "No Screen"),
                        color: companionHost.screenRecordingGranted ? .green : .orange
                    )
                    StatusPill(
                        title: integrationCopy(companionHost.accessibilityGranted ? "辅助已开" : "辅助未开",
                                               companionHost.accessibilityGranted ? "Input OK" : "No Input"),
                        color: companionHost.accessibilityGranted ? .green : .orange
                    )
                    Button(integrationCopy("打开设置", "Settings")) {
                        if !companionHost.screenRecordingGranted {
                            companionHost.openScreenRecordingSettings()
                        } else {
                            companionHost.openAccessibilitySettings()
                        }
                    }
                    .controlSize(.small)
                    Button(integrationCopy("刷新", "Refresh")) {
                        companionHost.refreshPermissions()
                    }
                    .controlSize(.small)
                }
            }
        }
        .onAppear { companionHost.refreshPermissions() }
    }

    private var companionToggleLabel: String {
        switch companionHost.state {
        case .stopped, .failed: return integrationCopy("开启并生成二维码", "Start & Show QR")
        case .starting: return integrationCopy("取消", "Cancel")
        case .ready: return integrationCopy("停止", "Stop")
        }
    }

    private var companionStatePill: some View {
        switch companionHost.state {
        case .stopped:
            return StatusPill(title: integrationCopy("已关闭", "Off"), color: .secondary)
        case .starting:
            return StatusPill(title: integrationCopy("启动中", "Starting"), color: .blue)
        case .ready:
            let connected = companionHost.connectedDeviceCount
            if connected > 0 {
                return StatusPill(title: integrationCopy("已连接 \(connected) 台", "\(connected) Connected"), color: .green)
            }
            if companionHost.currentPairingStatus == "redeemed" {
                return StatusPill(title: integrationCopy("已扫码", "Redeemed"), color: .green)
            }
            return StatusPill(title: integrationCopy("等待扫码", "Ready"), color: .green)
        case .failed:
            return StatusPill(title: integrationCopy("失败", "Error"), color: .red)
        }
    }

    private var companionExpiryLabel: String {
        if companionHost.currentPairingStatus == "redeemed" {
            return integrationCopy("当前配对码已被使用；如需再连接新手机请刷新二维码。",
                                   "Pairing code used — refresh QR to pair another phone.")
        }
        let secs = companionHost.remainingSeconds
        if secs <= 0 { return integrationCopy("二维码已过期，请点击刷新", "QR code expired — refresh") }
        let mins = secs / 60
        let rem = secs % 60
        return integrationCopy(
            String(format: "剩余有效期 %02d:%02d", mins, rem),
            String(format: "Expires in %02d:%02d", mins, rem)
        )
    }

    private func chooseCompanionRootDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = integrationCopy("选择", "Choose")
        if panel.runModal() == .OK, let url = panel.url {
            companionHost.setCompanionRoot(url)
        }
    }

    // MARK: - Agent rows

    private var agentIntegrationEntry: some View {
        let manager = AppDelegate.shared?.integrationSetupManager
        return section(integrationCopy("软件接入与授权", "App connections and authorization")) {
            card {
                row(integrationCopy("完成软件接入", "Connect your apps"),
                    subtitle: integrationCopy("支持的配置会自动准备；勾选仅启用接入，首次信任仍需在对应软件确认。",
                                              "Supported setup is prepared automatically. Enabling a connection does not grant trust; confirm it in the app.")) {
                    VStack(alignment: .trailing, spacing: 8) {
                        if let manager {
                            if manager.isRefreshing {
                                ProgressView().controlSize(.small)
                            } else if manager.attentionCount > 0 {
                                StatusPill(title: integrationCopy("\(manager.attentionCount) 项待处理", "\(manager.attentionCount) need attention"),
                                           color: .orange)
                                    .accessibilityIdentifier("preferences.integration-setup.attention-count")
                            }
                        }
                        Button(integrationCopy("查看与处理", "Review connections")) {
                            AppDelegate.shared?.showIntegrationSetup()
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("preferences.integration-setup.open")
                    }
                }
            }
        }
    }

    private func hookRow(_ agent: AgentType) -> some View {
        let status = ZeroConfigManager.externalHookStatus(for: agent) ?? .inactive
        let setup = AppDelegate.shared?.integrationSetupManager.rows.first { $0.agent == agent }
        let routeLabel: String? = switch status {
        case .active, .inactive: nil
        case .externalExtension: L10n.hookViaExtension
        case .unverified: L10n.hookPending
        case .externalWorkBuddy: L10n.hookViaWorkBuddy
        case .externalAmazonQ: L10n.hookViaAmazonQ
        case .externalCody: L10n.hookViaCody
        case .externalObserver: L10n.hookViaObserver
        case .externalAgent: L10n.hookViaACP
        case .modelSource: L10n.hookViaModelClient
        case .externalKiro: L10n.hookViaKiro
        }
        let cachedLabel = setup?.channels?.status(language: L10n.effectiveLanguage)
            ?? Self.integrationStatusLabel(setup?.phase, language: L10n.effectiveLanguage)
        let label = agent == .muse && setup?.phase == .connected
            ? (L10n.effectiveLanguage.hasPrefix("zh") ? "已收到文件上报" : "Report received")
            : (agent == .glm ? routeLabel ?? cachedLabel : cachedLabel)
        let color: Color = switch setup?.phase {
        case .connected: setup?.fullyConnected == true ? .green : .secondary.opacity(0.4)
        case .needsAuthorization, .checkFailed: .orange
        default: .secondary.opacity(0.4)
        }
        return VStack(alignment: .leading, spacing: 0) {
            row(setup?.displayName ?? agent.displayName, subtitle: agent == .muse
                ? (L10n.effectiveLanguage.hasPrefix("zh") ? "本机文件上报" : "Local file reports") : routeLabel) {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(color)
                            .frame(width: 6, height: 6)
                        Text(label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("preferences.integration-status.\(agent.rawValue)")
                    .help(status == .externalKiro ? L10n.hookKiroHint : status == .modelSource ? L10n.hookModelClientHint : status == .externalWorkBuddy ? L10n.hookWorkBuddyHint : status == .externalAmazonQ ? L10n.hookAmazonQHint : status == .externalCody ? L10n.hookCodyHint : status == .externalObserver ? L10n.hookObserverHint : status == .externalAgent ? L10n.hookACPHint : status == .unverified ? L10n.hookPendingHint : status == .externalExtension ? L10n.hookExtensionHint : L10n.hookConfigurationHint)

                    if status == .modelSource || status == .externalKiro {
                        Link(L10n.setupGuide, destination: URL(string: "https://github.com/Meteorkid/XIsland/blob/main/docs/compatibility/\(status == .modelSource ? "glm" : "kiro")-setup.md")!)
                            .font(.system(size: 11))
                    } else if status != .unverified {
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { ZeroConfigManager.isAutoConfigEnabled(for: agent) },
                                set: { enabled in
                                    configurationTasks[agent]?.cancel()
                                    if agent == .muse {
                                        AppDelegate.shared?.integrationSetupManager.setMuseEnabled(enabled)
                                        return
                                    }
                                    configurationTasks[agent] = Task {
                                        await ZeroConfigManager.setAutoConfigEnabled(enabled, for: agent) {
                                            sessionManager.cancelInteractionsForDisabledSource(agent)
                                        }
                                        guard !Task.isCancelled else { return }
                                        await AppDelegate.shared?.integrationSetupManager.refresh()
                                    }
                                }
                            )
                        )
                        .labelsHidden()
                        .disabled(AppPreferences.isIsolated)
                        .accessibilityIdentifier("preferences.integration-enabled.\(agent.rawValue)")
                    }
                }
            }
            if agent == .codex, setup?.phase == .needsAuthorization {
                CodexAuthorizationNotice { AppDelegate.shared?.showIntegrationSetup(focusing: .codex) }
                    .padding(.bottom, 10)
            }
        }
    }

    static func integrationStatusLabel(_ phase: IntegrationSetupPhase?, language: String) -> String {
        func text(_ chinese: String, _ english: String) -> String { language.hasPrefix("zh") ? chinese : english }
        guard let phase else { return text("尚未检查", "Not checked") }
        switch phase {
        case .notInstalled: return text("未检测到", "Not detected")
        case .disabled: return text("已关闭", "Disabled")
        case .needsConfiguration: return text("待配置", "Needs configuration")
        case .needsAuthorization: return text("待授权", "Needs authorization")
        case .needsSetup: return text("待完成设置", "Needs setup")
        case .waitingForActivity: return text("配置待验证", "Configuration unverified")
        case .connected: return text("已接通", "Connected")
        case .checkFailed: return text("检查失败", "Check failed")
        }
    }

    private func integrationCopy(_ chinese: String, _ english: String) -> String {
        L10n.effectiveLanguage == "zh" ? chinese : english
    }

    private func ideRow(name: String, bundleId: String) -> some View {
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) != nil
        return row(name) {
            HStack(spacing: 6) {
                Image(systemName: installed ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(installed ? .green : .secondary)
                Text(installed ? L10n.ideInstalled : L10n.ideNotFound)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Sound event row

    private func soundEventRow(_ event: SoundEvent) -> some View {
        HStack(spacing: 10) {
            Image(systemName: event.iconSymbol)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(event.displayName)
                        .font(.system(size: 13, weight: .medium))
                    if audioEngine.hasCustomSound(for: event) {
                        Image(systemName: "waveform")
                            .font(.system(size: 8))
                            .foregroundStyle(.blue)
                    }
                }
                Text(event.rawValue)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Button {
                previewSound(event)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .background(.quaternary.opacity(0.3), in: Circle())

            Toggle(
                "",
                isOn: Binding(
                    get: { audioEngine.isEnabled(event) },
                    set: { audioEngine.setEnabled(event, $0) }
                )
            )
            .labelsHidden()
        }
        .padding(.vertical, 2)
    }

    private func previewSound(_ event: SoundEvent) {
        let wasMuted = audioEngine.isMuted
        audioEngine.isMuted = false
        let wasEnabled = audioEngine.isEnabled(event)
        audioEngine.setEnabled(event, true)
        audioEngine.play(event)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            audioEngine.isMuted = wasMuted
            audioEngine.setEnabled(event, wasEnabled)
        }
    }

    // MARK: - Reusable layout helpers

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(.quaternary.opacity(0.5), lineWidth: 0.5)
        )
    }

    private func row<Trailing: View>(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: subtitle == nil ? .center : .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            trailing()
        }
        .padding(.vertical, 8)
    }

    /// 带可展开注释的设置行：点击 ℹ️ 图标展开/收起说明文字
    @State private var expandedDescriptions: Set<String> = []

    private func settingRow<Trailing: View>(
        _ title: String,
        id: String,
        description: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let isExpanded = expandedDescriptions.contains(id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                if isExpanded {
                                    expandedDescriptions.remove(id)
                                } else {
                                    expandedDescriptions.insert(id)
                                }
                            }
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 16)
                trailing()
            }
            if isExpanded {
                Text(description)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 8)
    }

    private func counterpartStatusSummary(_ status: IslandPeerStatus) -> String {
        [
            status.isInstalled ? L10n.statusInstalled : L10n.statusMissing,
            status.isRunning ? L10n.statusRunning : L10n.statusStopped,
            status.isProtocolConfigured ? L10n.statusReady : L10n.statusMisconfigured,
        ].joined(separator: " · ")
    }

    private var dividerLine: some View {
        Divider().overlay(.quaternary.opacity(0.4))
    }

    private func macPrivacyButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.bordered)
    }

    private func providerRow(_ name: String, enabled: Binding<Bool>, key: Binding<String>,
                             provider: String, placeholder: String) -> some View {
        Group {
            row(name) {
                Toggle("", isOn: enabled).labelsHidden()
            }
            if enabled.wrappedValue {
                dividerLine
                row("\(name) API Key", subtitle: "Stored in Keychain") {
                    SecureField(placeholder, text: key)
                        .frame(width: 200)
                        .onChange(of: key.wrappedValue) { _, newValue in
                            _ = QuotaTracker.saveAPIKey(newValue, for: provider)
                        }
                }
            }
        }
    }

    // MARK: - Batch Export

    private func batchExportHistory() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "xisland_history_\(DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .none)).json"
        panel.title = L10n.exportAllHistory
        panel.message = L10n.historyExportScope
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportTask?.cancel()
        isExportingHistory = true
        historyExportError = nil
        exportTask = Task {
            defer { isExportingHistory = false }
            do {
                let count = try await persistenceManager.exportHistoryAsync(to: url)
                guard !Task.isCancelled else { return }
                exportedHistoryCount = count; exportedHistoryURL = url
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled else { return }
                exportedHistoryURL = nil; historyExportError = error.localizedDescription
            }
        }
    }

    // MARK: - Helpers

    private var appVersionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    private var isCheckingForUpdates: Bool {
        if case .checking = updateManager.state {
            return true
        }
        return false
    }

    private var isInstallingUpdate: Bool {
        if case .installing = updateManager.state {
            return true
        }
        return false
    }

    private var updateLatestReleaseText: String {
        updateManager.latestRelease?.normalizedVersion ?? (L10n.isChinese ? "暂无版本信息" : "Not checked yet")
    }

    private var updateLastCheckedText: String {
        guard let lastCheckedAt = updateManager.lastCheckedAt else {
            return "Never"
        }

        return lastCheckedAt.formatted(date: .abbreviated, time: .shortened)
    }

    private var updateStatusDetailText: String? {
        switch updateManager.state {
        case .failed(let message):
            return message
        case .readyToInstall:
            return L10n.isChinese
                ? "已下载并通过签名校验。点上方按钮即可重启安装（保留配置、历史与授权）。"
                : "Downloaded and verified. Click above to restart and install while keeping settings, history, and license."
        case .installing:
            return L10n.isChinese ? "验证通过并保存历史后，X Island 会自动重启。" : "X Island will restart after verification and saving history."
        default:
            return nil
        }
    }

    private var updateStatusColor: Color {
        switch updateManager.state {
        case .failed:
            return .red
        case .updateAvailable, .readyToInstall:
            return .orange
        case .installing:
            return .blue
        default:
            return .secondary
        }
    }

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt
    }()

    private func timePicker(selection: Binding<String>) -> some View {
        let fmt = Self.timeFormatter
        let date = Binding<Date>(
            get: { fmt.date(from: selection.wrappedValue) ?? Date() },
            set: { selection.wrappedValue = fmt.string(from: $0) }
        )
        return DatePicker("", selection: date, displayedComponents: .hourAndMinute)
            .labelsHidden()
            .frame(width: 120)
    }

    private var quietHoursStatusText: String {
        guard quietHoursEnabled else { return L10n.disabled }
        return audioEngine.isQuietHoursActive ? L10n.quietHoursActive : L10n.quietHoursInactive
    }

    private func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            print("[Preferences] Launch at login error: \(error)")
        }
    }
    private func applyPendingPaneSelectionIfNeeded(fallbackToAbout: Bool = false) {
        let defaults = AppPreferences.defaults
        let pending = defaults.string(forKey: PreferencesRouting.pendingPaneSelectionKey)
        if pending == PreferencesRouting.licensePaneValue {
            selection = .license
            defaults.removeObject(forKey: PreferencesRouting.pendingPaneSelectionKey)
            return
        }
        if pending == PreferencesRouting.aboutPaneValue {
            selection = .about
            defaults.removeObject(forKey: PreferencesRouting.pendingPaneSelectionKey)
            return
        }

        if fallbackToAbout {
            selection = .about
        }
    }
}

private struct StatusPill: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(color.opacity(0.12))
            )
    }
}
