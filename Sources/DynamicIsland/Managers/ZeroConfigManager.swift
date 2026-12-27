import Foundation
import DIShared

enum HookInstallStatus {
    case active
    case inactive
    case externalExtension
    case unverified
    case externalAgent
    case externalObserver
    case externalCody
    case externalAmazonQ
    case externalWorkBuddy
    case modelSource
    case externalKiro
}

enum ZeroConfigManager {
    private static let home = FileManager.default.homeDirectoryForCurrentUser.path
    private static let autoConfigKeyPrefix = "autoConfigure."
    @MainActor private static var approvalGraphMCPUpdateTail: Task<Void, Never>?
    @MainActor private static var approvalGraphMCPUpdateGeneration = 0

    @MainActor
    static func configureAllAgents(agents: Set<AgentType>? = nil) async {
        let discovered = await IntegrationSetupDiscovery.scan()
        let detected = IntegrationSetupDiscovery.automaticAgents(in: discovered, requested: agents)
        guard !detected.isEmpty else { return }
        _ = try? await IntegrationSetupIO.run {
            syncCommandLineTools()
            for entry in discovered where detected.contains(entry.agent) && isAutoConfigEnabled(for: entry.agent) {
                guard !Task.isCancelled else { return }
                configure(entry.agent, editionHooks: entry.editionHooks)
            }
        }
        guard !Task.isCancelled else { return }
        print("[ZeroConfig] Supported agent configurations checked")
    }

    /// 穷尽 switch，不留 default：新增 AgentType 时编译器会强制在这里做出选择。
    /// v1.13.0 新增的 4 个工具正是因为 default 分支而被静默漏配。
    static func configure(_ agent: AgentType, editionHooks: EditionHookFiles? = nil, userInitiated: Bool = false) {
        guard !Task.isCancelled else { return }
        if ApprovalContextMapSettings.isEnabled(), MCPConfigurationManager.isSupported(agent),
           MCPConfigurationManager.isConsentGranted(for: agent, bridgePath: bridgePath) {
            do {
                try MCPConfigurationManager.configure(agent, bridgePath: bridgePath)
            } catch MCPConfigurationManager.ConfigurationError.missingClientDirectory {
                // 客户端目录不存在时视为未安装，不凭空创建配置目录。
            } catch {
                print("[ZeroConfig] \(agent.rawValue) MCP configuration failed: \(error.localizedDescription)")
            }
        }
        if usesExternalIntegration(agent) { return }
        if agent == .trae || agent == .qoder {
            // 只有发现对应发行版时才能写入，不能回退到同品牌的另一份配置。
            guard let editionHooks else { return }
            do { try editionHooks.update(userInitiated ? .prepare : .automatic, bridgePath: bridgePath) }
            catch { print("[ZeroConfig] \(agent.rawValue) hook configuration failed: \(error.localizedDescription)") }
            return
        }
        if let profile = effectiveNativeProfile(for: agent) {
            guard let url = profile.configurationURL(homeDirectory: URL(fileURLWithPath: home)) else { return }
            do {
                try HookConfigurationFile.update(at: url) { try profile.merging(into: $0, bridgePath: bridgePath) }
            } catch {
                print("[ZeroConfig] \(agent.rawValue) hook configuration failed: \(error.localizedDescription)")
            }
            return
        }
        if agent == .devin {
            let url = URL(fileURLWithPath: home).appendingPathComponent(DevinHookConfiguration.relativeConfigPath)
            do {
                try HookConfigurationFile.update(at: url) { try DevinHookConfiguration.merging(into: $0, bridgePath: bridgePath) }
            } catch {
                print("[ZeroConfig] Devin hook configuration failed: \(error.localizedDescription)")
            }
            return
        }
        if agent == .windsurf {
            let url = URL(fileURLWithPath: home).appendingPathComponent(WindsurfHookConfiguration.relativeConfigPath)
            do {
                try HookConfigurationFile.update(at: url) { try WindsurfHookConfiguration.merging(into: $0, bridgePath: bridgePath) }
            } catch {
                print("[ZeroConfig] Windsurf hook configuration failed: \(error.localizedDescription)")
            }
            return
        }
        if agent == .copilotCli {
            guard let url = CopilotCliHookConfiguration.configURL(homeDirectory: home, environment: ProcessInfo.processInfo.environment) else { return }
            do {
                try HookConfigurationFile.update(at: url) { try CopilotCliHookConfiguration.merging(into: $0, bridgePath: bridgePath) }
            } catch {
                print("[ZeroConfig] Copilot CLI hook configuration failed: \(error.localizedDescription)")
            }
            return
        }
        if agent == .cursor {
            let url = URL(fileURLWithPath: home).appendingPathComponent(CursorHookConfiguration.relativeConfigPath)
            do {
                try HookConfigurationFile.update(at: url) { try CursorHookConfiguration.merging(into: $0, bridgePath: bridgePath) }
            } catch {
                print("[ZeroConfig] Cursor hook configuration failed: \(error.localizedDescription)")
            }
            return
        }
        if agent == .antigravity {
            let url = URL(fileURLWithPath: home).appendingPathComponent(AntigravityHookConfiguration.relativeConfigPath)
            do {
                try HookConfigurationFile.update(at: url, preservingTopLevelKey: AntigravityHookConfiguration.hookName) {
                    try AntigravityHookConfiguration.merging(into: $0, bridgePath: bridgePath)
                }
            } catch {
                print("[ZeroConfig] Antigravity hook configuration failed: \(error.localizedDescription)")
            }
            return
        }
        if agent == .codeBuddy {
            let url = URL(fileURLWithPath: home).appendingPathComponent(CodeBuddyHookConfiguration.relativeConfigPath)
            do { try HookConfigurationFile.update(at: url) { try CodeBuddyHookConfiguration.merging(into: $0, bridgePath: bridgePath) } }
            catch { print("[ZeroConfig] CodeBuddy hook configuration failed: \(error.localizedDescription)") }
            return
        }
        if agent == .cline {
            let directory = clineHooksDirectory
            do { try ClineHookConfiguration.install(in: directory, bridgePath: bridgePath) }
            catch { print("[ZeroConfig] Cline hook configuration failed: \(error.localizedDescription)") }
            return
        }
        switch agent {
        case .openCode: configureOpenCode()
        case .kiloCode: configureKiloCode()
        case .copilot: configureCopilot()
        case .kimi: configureKimi()
        case .deepseek: configureDeepSeek()
        case .amp: configureAmp()
        case .pi: configurePi()
        case .aider: configureAider()
        // 其他来源已交由专用协议或外部接入处理，不生成猜测的 JSON 模板。
        default: return
        }
    }

    /// 每项只核对刚写过的目标。整批结束后由接入管理器统一刷新安装情况。
    static func configurationDiagnostic(for entry: IntegrationSetupDiscoveryEntry) -> String? {
        let agent = entry.agent
        let bridge = "\(home)/.xisland/bin/di-bridge"
        if entry.mcpRequired, ApprovalContextMapSettings.isEnabled(),
           MCPConfigurationManager.isConsentGranted(for: agent, bridgePath: bridge),
           !MCPConfigurationManager.isConfigured(for: agent, bridgePath: bridge) {
            do {
                try MCPConfigurationManager.configure(agent, bridgePath: bridge)
            } catch {
                let path = MCPConfigurationManager.configurationPath(for: agent) ?? agent.displayName
                return "\(path): \(error.localizedDescription)"
            }
        }
        if let files = entry.editionHooks {
            guard let url = files.firstUnconfigured(bridgePath: bridge) else { return nil }
            let name = url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
            return L10n.effectiveLanguage == "zh"
                ? "\(name) 未通过检查。请检查 JSON 格式和保留的事件，确认后再点「准备接入」。"
                : "Check the JSON and selected events in \(name), then choose Set up to retry."
        }
        return hasConfiguration(for: agent) ? nil : "Configuration did not verify after the automatic repair pass."
    }

    /// Factory 仍支持 settings.json 回退；不新建更高优先级文件去遮蔽用户既有 hooks。
    static func effectiveNativeProfile(for agent: AgentType, homeDirectory: String? = nil) -> NativeHookProfile? {
        guard let profile = NativeHookProfile.profile(for: agent) else { return nil }
        let directory = homeDirectory ?? home
        if agent == .droid,
           !FileManager.default.fileExists(atPath: "\(directory)/\(profile.relativeConfigPath)"),
           FileManager.default.fileExists(atPath: "\(directory)/.factory/settings.json") {
            return NativeHookProfile(agent: agent, relativeConfigPath: ".factory/settings.json", hooksAreAtRoot: false,
                                     timeoutUnit: profile.timeoutUnit, bindings: profile.bindings)
        }
        return profile
    }

    static func isAutoConfigEnabled(for agent: AgentType, defaults: UserDefaults = AppPreferences.defaults) -> Bool {
        let key = autoConfigKey(for: agent)
        if agent == .copilotCli, defaults.object(forKey: key) == nil,
           defaults.object(forKey: autoConfigKey(for: .copilot)) != nil {
            return defaults.bool(forKey: autoConfigKey(for: .copilot))
        }
        if defaults.object(forKey: key) == nil { return true }
        return defaults.bool(forKey: key)
    }

    /// Local 首次切换前保留新版入口原来的实际值，之后两个开关分别管理。
    @MainActor
    static func saveAutoConfigPreference(_ enabled: Bool, for agent: AgentType, defaults: UserDefaults) {
        let shared = autoConfigKey(for: .copilotCli)
        if agent == .copilot, defaults.object(forKey: shared) == nil {
            defaults.set(isAutoConfigEnabled(for: .copilotCli, defaults: defaults), forKey: shared)
        }
        defaults.set(enabled, forKey: autoConfigKey(for: agent))
    }

    // Muse 不维护第三方配置文件，可在偏好开关的同步回调内完成停用。
    @MainActor
    static func setMuseEnabled(_ enabled: Bool, defaults: UserDefaults) {
        defaults.set(enabled, forKey: autoConfigKey(for: .muse))
    }

    @MainActor
    static func setAutoConfigEnabled(_ enabled: Bool, for agent: AgentType,
                                     onDisabled: @MainActor () -> Void) async {
        guard !Task.isCancelled else { return }
        saveAutoConfigPreference(enabled, for: agent, defaults: AppPreferences.defaults)
        if !enabled { onDisabled() }
        let editionHooks: EditionHookFiles?
        if enabled && (agent == .trae || agent == .qoder || agent == .copilot) {
            guard let entry = await IntegrationSetupDiscovery.scan().first(where: { $0.agent == agent }),
                  entry.canAutoConfigure else { return }
            editionHooks = entry.editionHooks
        } else {
            editionHooks = nil
        }
        _ = try? await IntegrationSetupIO.run {
            guard isAutoConfigEnabled(for: agent) == enabled else { return }
            if enabled {
                configure(agent, editionHooks: editionHooks, userInitiated: true)
            } else {
                removeConfiguration(for: agent)
            }
        }
    }

    /// The graph MCP entry follows the context-map visibility switch so agents
    /// cannot submit an approval graph that the user has hidden.
    @MainActor
    static func setApprovalGraphMCPEnabled(_ enabled: Bool) async {
        if !enabled, !AppPreferences.isIsolated {
            AppDelegate.shared?.integrationSetupManager.invalidateMapConnections(for: MCPConfigurationManager.supportedAgents())
        }
        approvalGraphMCPUpdateGeneration += 1
        let generation = approvalGraphMCPUpdateGeneration
        let previous = approvalGraphMCPUpdateTail
        let work = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled, generation == approvalGraphMCPUpdateGeneration else { return }
            _ = try? await IntegrationSetupIO.run {
                for agent in MCPConfigurationManager.supportedAgents() + [.openCode] {
                    guard !Task.isCancelled else { continue }
                    if enabled {
                        if isAutoConfigEnabled(for: agent),
                           MCPConfigurationManager.isConsentGranted(for: agent, bridgePath: bridgePath) {
                            _ = try? MCPConfigurationManager.configure(agent, bridgePath: bridgePath)
                        }
                    } else {
                        _ = try? MCPConfigurationManager.remove(agent)
                    }
                }
            }
        }
        approvalGraphMCPUpdateTail = work
        await work.value
        if generation == approvalGraphMCPUpdateGeneration {
            approvalGraphMCPUpdateTail = nil
        }
    }

    static func hookStatus(for agent: AgentType) -> HookInstallStatus {
        if let external = externalHookStatus(for: agent) { return external }
        return hasConfiguration(for: agent) ? .active : .inactive
    }

    /// 界面渲染只需要接入类型，不能同步读取可能等待系统授权的客户端文件。
    static func externalHookStatus(for agent: AgentType) -> HookInstallStatus? {
        if agent == .glm { return .modelSource }
        if agent == .kiro { return .externalKiro }
        if usesWorkBuddyPlugin(agent) { return .externalWorkBuddy }
        if usesAmazonQWrapper(agent) { return .externalAmazonQ }
        if usesCodyBridge(agent) { return .externalCody }
        if usesStateObserver(agent) { return .externalObserver }
        if usesACPBridge(agent) { return .externalAgent }
        if hasUnverifiedIntegration(agent) { return .unverified }
        if usesCompanionExtension(agent) { return .externalExtension }
        return nil
    }

    static func acceptsActivity(from agent: AgentType, message: DIMessage? = nil) -> Bool {
        // 已加载的客户端、旧配置目录与项目级 Hooks 都可能在关闭接入后继续发消息。
        guard isAutoConfigEnabled(for: agent) else { return false }
        guard let message else { return true }
        let source = AgentType.from(message.agentType) ?? agent
        guard source == agent || isAutoConfigEnabled(for: source) else { return false }
        // 未携带目录标识的 socket 消息已在 SocketServer 核对。内存事件不继承测试宿主的目录。
        return message.clientScopeID == nil || ClientHookScope.accepts(message, agent: source.rawValue)
    }

    /// 外部插件由客户端加载。关闭接入后仅忽略事件，不替用户删插件或授权。
    static func usesExternalIntegration(_ agent: AgentType) -> Bool {
        agent == .muse || IntegrationSetupArtifacts.supportsPreparation(for: agent) || usesCompanionExtension(agent)
            || usesACPBridge(agent) || usesStateObserver(agent) || usesCodyBridge(agent) || usesAmazonQWrapper(agent)
    }

    static func usesCompanionExtension(_ agent: AgentType) -> Bool {
        agent == .rooCode || agent == .pearai
    }

    static func hasUnverifiedIntegration(_ agent: AgentType) -> Bool {
        agent == .kiro
    }

    static func usesWorkBuddyPlugin(_ agent: AgentType) -> Bool { agent == .workBuddy }

    static func usesAmazonQWrapper(_ agent: AgentType) -> Bool { agent == .amazonQ }

    static func usesCodyBridge(_ agent: AgentType) -> Bool { agent == .cody }

    static func usesStateObserver(_ agent: AgentType) -> Bool { agent == .`continue` }

    static func usesACPBridge(_ agent: AgentType) -> Bool { agent == .zed || agent == .jetbrainsAi }

    /// 仅检查已有文件；轮询修复不为未安装的软件创建配置目录。
    static func shouldRepairNativeHooks(for agent: AgentType, homeDirectory: String,
                                        environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        // 双发行版在 repairDetectedAgents 中逐文件处理，不能按品牌猜路径。
        if usesExternalIntegration(agent) || agent == .trae || agent == .qoder { return false }
        // 用户可能有意删掉了部分事件。只要还能找到我们注入的条目，就不补齐——
        // 否则每次"检查修复"都会把他的编辑抹掉，而他会以为设置没生效。
        if userPrunedHooksDeliberately(for: agent, homeDirectory: homeDirectory) { return false }
        if agent == .kiloCode {
            let url = KiloPluginConfiguration.pluginURL(homeDirectory: homeDirectory, environment: environment)
            guard let existing = try? String(contentsOf: url, encoding: .utf8),
                  KiloPluginConfiguration.isOwnedSource(existing),
                  let expected = try? KiloPluginConfiguration.source(bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge")
            else { return false }
            return existing != expected
        }
        if agent == .deepseek {
            return DeepSeekHookInstallation.shouldRepair(homeDirectory: homeDirectory, bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge",
                                                        environment: environment)
        }
        if agent == .aider {
            let url = URL(fileURLWithPath: homeDirectory).appendingPathComponent(AiderWrapperConfiguration.relativePath)
            return AiderWrapperConfiguration.shouldRepair(at: url, bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge")
        }
        if agent == .copilot {
            return VSCodeHookInstallation.shouldRepair(homeDirectory: homeDirectory, bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge")
        }
        if agent == .cline {
            let directory = homeDirectory == home ? clineHooksDirectory
                : URL(fileURLWithPath: homeDirectory).appendingPathComponent(ClineHookConfiguration.relativeHooksDirectory)
            return ClineHookConfiguration.shouldRepair(in: directory, bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge")
        }
        if agent == .kimi {
            return KimiHookInstallation.shouldRepair(homeDirectory: homeDirectory, bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge",
                                                      environment: environment)
        }
        if agent == .antigravity {
            let url = URL(fileURLWithPath: homeDirectory)
                .appendingPathComponent(AntigravityHookConfiguration.relativeConfigPath)
            guard FileManager.default.fileExists(atPath: url.path),
                  let config = try? HookConfigurationFile.read(at: url) else { return false }
            return !AntigravityHookConfiguration.isConfigured(in: config, bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge")
        }
        if let profile = effectiveNativeProfile(for: agent, homeDirectory: homeDirectory) {
            guard let url = profile.configurationURL(homeDirectory: URL(fileURLWithPath: homeDirectory), environment: environment),
                  FileManager.default.fileExists(atPath: url.path),
                  let config = try? HookConfigurationFile.read(at: url) else { return false }
            return !profile.isConfigured(in: config, bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge")
        }
        let relativePath: String
        if agent == .devin { relativePath = DevinHookConfiguration.relativeConfigPath }
        else if agent == .windsurf { relativePath = WindsurfHookConfiguration.relativeConfigPath }
        else if agent == .cursor { relativePath = CursorHookConfiguration.relativeConfigPath }
        else if agent == .codeBuddy { relativePath = CodeBuddyHookConfiguration.relativeConfigPath }
        else if agent == .copilotCli {
            guard let url = CopilotCliHookConfiguration.configURL(homeDirectory: homeDirectory, environment: environment) else { return false }
            guard FileManager.default.fileExists(atPath: url.path), let config = try? HookConfigurationFile.read(at: url) else { return false }
            return !CopilotCliHookConfiguration.isConfigured(in: config, bridgePath: "\(homeDirectory)/.xisland/bin/di-bridge")
        }
        else { return false }
        let url = URL(fileURLWithPath: homeDirectory).appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path),
              let config = try? HookConfigurationFile.read(at: url) else { return false }
        let bridge = "\(homeDirectory)/.xisland/bin/di-bridge"
        if agent == .devin { return !DevinHookConfiguration.isConfigured(in: config, bridgePath: bridge) }
        if agent == .cursor { return !CursorHookConfiguration.isConfigured(in: config, bridgePath: bridge) }
        if agent == .codeBuddy { return !CodeBuddyHookConfiguration.isConfigured(in: config, bridgePath: bridge) }
        return !WindsurfHookConfiguration.isConfigured(in: config, bridgePath: bridge)
    }

    /// 用户是否故意删掉了部分事件。
    ///
    /// 只在能读到配置、且其中仍有我们注入的条目时才成立。
    /// 配置读不出来（格式异常）时不拦修复——那种情况需要重建。
    ///
    /// 归属判定不依赖各配置类型的内部 `isOwned`（它们是 private）：
    /// 用「`removing` 之后配置是否发生变化」来等价判断——
    /// 变了就说明里面有我们的东西。
    private static func userPrunedHooksDeliberately(for agent: AgentType, homeDirectory: String) -> Bool {
        // 只有这些客户端走「JSON hooks 文件 + 移除式合并」的统一路径。
        let relativePath: String
        let remove: ([String: Any]) throws -> [String: Any]
        switch agent {
        case .cursor:
            relativePath = CursorHookConfiguration.relativeConfigPath
            remove = { try CursorHookConfiguration.removing(from: $0) }
        case .windsurf:
            relativePath = WindsurfHookConfiguration.relativeConfigPath
            remove = { try WindsurfHookConfiguration.removing(from: $0) }
        case .devin:
            relativePath = DevinHookConfiguration.relativeConfigPath
            remove = { try DevinHookConfiguration.removing(from: $0) }
        case .codeBuddy:
            relativePath = CodeBuddyHookConfiguration.relativeConfigPath
            remove = { try CodeBuddyHookConfiguration.removing(from: $0) }
        case .antigravity:
            relativePath = AntigravityHookConfiguration.relativeConfigPath
            remove = { try AntigravityHookConfiguration.removing(from: $0) }
        default:
            return false
        }

        let url = URL(fileURLWithPath: homeDirectory).appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path),
              let configuration = try? HookConfigurationFile.read(at: url),
              let stripped = try? remove(configuration) else { return false }

        // 判定逻辑集中在 HookDriftPolicy，保证被测试的就是生效的。
        return HookDriftPolicy.shouldPreservePartial(original: configuration, stripped: stripped)
    }
    @MainActor
    static func repairHooksIfNeeded(agents: Set<AgentType>? = nil) async {
        let discovered = await IntegrationSetupDiscovery.scan()
        let detected = IntegrationSetupDiscovery.automaticAgents(in: discovered, requested: agents)
        _ = try? await IntegrationSetupIO.run { repairDetectedAgents(discovered.filter { detected.contains($0.agent) }) }
    }

    private static func repairDetectedAgents(_ entries: [IntegrationSetupDiscoveryEntry]) {
        let detected = Set(entries.map(\.agent))
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        if ApprovalContextMapSettings.isEnabled() {
            for agent in MCPConfigurationManager.supportedAgents() where detected.contains(agent) {
                guard !Task.isCancelled, isAutoConfigEnabled(for: agent) else { continue }
                _ = try? MCPConfigurationManager.configure(agent, bridgePath: bridgePath)
            }
        }

        // 按完整事件集合检测；只剩一条旧命令不能视为配置正常。
        for entry in entries where isAutoConfigEnabled(for: entry.agent) {
            guard !Task.isCancelled else { return }
            if let files = entry.editionHooks {
                if !entry.configured { try? files.update(.repair, bridgePath: bridgePath) }
            } else if shouldRepairNativeHooks(for: entry.agent, homeDirectory: home) {
                configure(entry.agent)
            }
        }

        // Plugin/script file agents
        var fileAgents: [(AgentType, String)] = [
            (.openCode, openCodePluginURL.path),
            (.amp, ampPluginURL.path),
        ]
        if let piPluginURL { fileAgents.append((.pi, piPluginURL.path)) }

        for (agent, path) in fileAgents {
            guard !Task.isCancelled else { return }
            guard detected.contains(agent), isAutoConfigEnabled(for: agent) else { continue }
            guard FileManager.default.isReadableFile(atPath: path), !hasConfiguration(for: agent) else { continue }
            configure(agent)
            if hasConfiguration(for: agent) {
                print("[ZeroConfig] Repaired \(agent.displayName) plugin at \(path)")
            }
        }
    }

    private static var bridgePath: String {
        let stable = "\(home)/.xisland/bin/di-bridge"
        let bundled = Bundle.main.bundlePath + "/Contents/MacOS/di-bridge"
        syncBundledFileIfNeeded(bundled: bundled, stable: stable)
        return stable
    }

    static func syncCommandLineTools() {
        guard !Task.isCancelled else { return }
        let binDir = "\(home)/.xisland/bin"
        ensureDir("\(home)/.xisland", permissions: 0o700)
        ensureDir(binDir, permissions: 0o700)
        ensureDir("\(binDir)/lib", permissions: 0o700)

        syncBundledFileIfNeeded(
            bundled: Bundle.main.bundlePath + "/Contents/MacOS/di-bridge",
            stable: "\(binDir)/di-bridge"
        )
        syncBundledFileIfNeeded(
            bundled: Bundle.main.bundlePath + "/Contents/Resources/cli/xisland",
            stable: "\(binDir)/xisland"
        )
        syncBundledFileIfNeeded(
            bundled: Bundle.main.bundlePath + "/Contents/Resources/cli/lib/xisland-cli.sh",
            stable: "\(binDir)/lib/xisland-cli.sh"
        )
    }

    static func syncBundledFileIfNeeded(bundled: String, stable: String) {
        guard !Task.isCancelled else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundled) else { return }

        ensureDir((stable as NSString).deletingLastPathComponent, permissions: 0o700)

        // 以内容哈希而不是修改时间判断是否需要替换。
        // mtime 比对无法发现 stable 被外部篡改的情况 —— 篡改后的 mtime 反而更新，
        // 会让被替换的桥接程序永久残留；而该文件已被注入所有 agent 的全局 hook 配置。
        let bundledHash = AppUpdater.computeSHA256(of: URL(fileURLWithPath: bundled))
        let shouldCopy: Bool
        if let bundledHash, fm.fileExists(atPath: stable) {
            shouldCopy = AppUpdater.computeSHA256(of: URL(fileURLWithPath: stable)) != bundledHash
        } else {
            shouldCopy = bundledHash != nil
        }

        guard shouldCopy, !Task.isCancelled else { return }
        let staging = stable + ".preparing-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: staging) }
        do {
            try fm.copyItem(atPath: bundled, toPath: staging)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staging)
            try Task.checkCancellation()
            // 取消或复制失败不能先删掉仍可用的桥接程序。
            guard rename(staging, stable) == 0 else { return }
        } catch { return }
    }

    // MARK: - OpenCode

    private enum PluginConfigurationError: Error { case userOwnedFile }

    private static var openCodePluginURL: URL {
        OpenCodePluginConfiguration.pluginURL(homeDirectory: home, environment: ProcessInfo.processInfo.environment)
    }

    private static var kiloCodePluginURL: URL {
        KiloPluginConfiguration.pluginURL(homeDirectory: home, environment: ProcessInfo.processInfo.environment)
    }

    private static func configureOpenCode() {
        let url = openCodePluginURL
        do {
            let source = try OpenCodePluginConfiguration.source(bridgePath: bridgePath)
            try HookConfigurationFile.updateText(at: url) { existing in
                guard existing.isEmpty || OpenCodePluginConfiguration.isOwnedSource(existing) else {
                    throw PluginConfigurationError.userOwnedFile
                }
                return source
            }
            try removeOpenCodeLegacyRegistration(at: url)
        } catch {
            print("[ZeroConfig] OpenCode plugin configuration failed: \(error.localizedDescription)")
        }
    }

    private static func configureKiloCode() {
        let url = kiloCodePluginURL
        do {
            let source = try KiloPluginConfiguration.source(bridgePath: bridgePath)
            try HookConfigurationFile.updateText(at: url) { existing in
                guard existing.isEmpty || KiloPluginConfiguration.isOwnedSource(existing) else {
                    throw PluginConfigurationError.userOwnedFile
                }
                return source
            }
        } catch {
            print("[ZeroConfig] Kilo Code plugin configuration failed: \(error.localizedDescription)")
        }
    }

    private static func removeOpenCodeLegacyRegistration(at url: URL) throws {
        // 本地插件目录自动加载，安装/卸载均清理旧版的重复注册。
        let directory = url.deletingLastPathComponent().deletingLastPathComponent()
        let legacyURL = URL(fileURLWithPath: "\(home)/.config/opencode/plugins/xisland.js")
        var managedURLs = [url]
        if legacyURL != url, let text = try? String(contentsOf: legacyURL, encoding: .utf8),
           OpenCodePluginConfiguration.isOwnedSource(text) { managedURLs.append(legacyURL) }
        for name in ["config.json", "opencode.json"] {
            let configURL = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: configURL.path) else { continue }
            try HookConfigurationFile.update(at: configURL) { original in
                OpenCodePluginConfiguration.removingLegacyReferences(from: original, pluginURLs: managedURLs)
            }
        }
    }

    // MARK: - Copilot

    private static func configureCopilot() {
        do { try VSCodeHookInstallation.install(homeDirectory: home, bridgePath: bridgePath) }
        catch { print("[ZeroConfig] VS Code Local hook configuration failed: \(error.localizedDescription)") }
    }

    private static var clineHooksDirectory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: home).appendingPathComponent("Documents")
        return documents.appendingPathComponent("Cline/Hooks", isDirectory: true)
    }

    // MARK: - Kimi Code

    private static func configureKimi() {
        do {
            try KimiHookInstallation.install(homeDirectory: home, bridgePath: bridgePath,
                                             environment: ProcessInfo.processInfo.environment)
        } catch {
            print("[ZeroConfig] Kimi hook configuration failed: \(error.localizedDescription)")
        }
    }

    // MARK: - DeepSeek-TUI

    private static func configureDeepSeek() {
        do {
            _ = try DeepSeekHookInstallation.install(homeDirectory: home, bridgePath: bridgePath,
                                                    environment: ProcessInfo.processInfo.environment)
        } catch { print("[ZeroConfig] Codewhale hook configuration failed: \(error.localizedDescription)") }
    }

    // MARK: - Amp

    private static var ampPluginURL: URL {
        AmpPluginConfiguration.pluginURL(homeDirectory: home, environment: ProcessInfo.processInfo.environment)
    }

    private static func configureAmp() {
        let url = ampPluginURL
        do {
            let source = try AmpPluginConfiguration.source(bridgePath: bridgePath)
            if FileManager.default.fileExists(atPath: url.path) {
                let existing = try String(contentsOf: url, encoding: .utf8)
                guard AmpPluginConfiguration.isOwnedSource(existing) else {
                    print("[ZeroConfig] Amp plugin path contains a user file; kept unchanged")
                    return
                }
                guard existing != source else { return }
            }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Task.checkCancellation()
            try source.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            print("[ZeroConfig] Amp plugin configuration failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Pi Agent

    private static var piPluginURL: URL? {
        PiPluginConfiguration.pluginURL(homeDirectory: home, environment: ProcessInfo.processInfo.environment)
    }

    private static func configurePi() {
        guard let url = piPluginURL else { return }
        do {
            let source = try PiPluginConfiguration.source(bridgePath: bridgePath)
            if FileManager.default.fileExists(atPath: url.path) {
                let existing = try String(contentsOf: url, encoding: .utf8)
                guard PiPluginConfiguration.isOwnedSource(existing) else {
                    print("[ZeroConfig] Pi extension path contains a user file; kept unchanged")
                    return
                }
                guard existing != source else { return }
            }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Task.checkCancellation()
            try source.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            print("[ZeroConfig] Pi extension configuration failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Aider

    private static func configureAider() {
        let url = URL(fileURLWithPath: home).appendingPathComponent(AiderWrapperConfiguration.relativePath)
        do { try AiderWrapperConfiguration.install(at: url, bridgePath: bridgePath) }
        catch { print("[ZeroConfig] Aider wrapper configuration failed: \(error.localizedDescription)") }
    }

    // MARK: - Helpers

    /// 创建目录。指定 `permissions` 时，对已存在的目录同样收紧权限 ——
    /// `createDirectory` 的 attributes 只在新建时生效。
    private static func ensureDir(_ path: String, permissions: Int? = nil) {
        guard !Task.isCancelled else { return }
        let fm = FileManager.default
        if let permissions {
            try? fm.createDirectory(atPath: path, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: permissions])
            guard fm.fileExists(atPath: path) else { return }
            try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
            return
        }
        try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    private static func autoConfigKey(for agent: AgentType) -> String {
        autoConfigKeyPrefix + agent.rawValue
    }

    static func hasConfiguration(for agent: AgentType) -> Bool {
        guard agent != .qoder, agent != .trae else { return false }
        if usesExternalIntegration(agent) { return false }
        if agent == .codeBuddy {
            let url = URL(fileURLWithPath: home).appendingPathComponent(CodeBuddyHookConfiguration.relativeConfigPath)
            guard let config = try? HookConfigurationFile.read(at: url) else { return false }
            return CodeBuddyHookConfiguration.isConfigured(in: config, bridgePath: "\(home)/.xisland/bin/di-bridge")
        }
        if agent == .cline {
            let directory = clineHooksDirectory
            return ClineHookConfiguration.isConfigured(in: directory, bridgePath: "\(home)/.xisland/bin/di-bridge")
        }
        if let profile = effectiveNativeProfile(for: agent) {
            guard let url = profile.configurationURL(homeDirectory: URL(fileURLWithPath: home)) else { return false }
            guard let config = try? HookConfigurationFile.read(at: url) else { return false }
            return profile.isConfigured(in: config, bridgePath: "\(home)/.xisland/bin/di-bridge")
        }
        if agent == .devin {
            let url = URL(fileURLWithPath: home).appendingPathComponent(DevinHookConfiguration.relativeConfigPath)
            guard let config = try? HookConfigurationFile.read(at: url) else { return false }
            return DevinHookConfiguration.isConfigured(in: config, bridgePath: "\(home)/.xisland/bin/di-bridge")
        }
        if agent == .windsurf {
            let url = URL(fileURLWithPath: home).appendingPathComponent(WindsurfHookConfiguration.relativeConfigPath)
            guard let config = try? HookConfigurationFile.read(at: url) else { return false }
            return WindsurfHookConfiguration.isConfigured(in: config, bridgePath: "\(home)/.xisland/bin/di-bridge")
        }
        if agent == .copilotCli {
            guard let url = CopilotCliHookConfiguration.configURL(homeDirectory: home, environment: ProcessInfo.processInfo.environment) else { return false }
            guard let config = try? HookConfigurationFile.read(at: url) else { return false }
            return CopilotCliHookConfiguration.isConfigured(in: config, bridgePath: "\(home)/.xisland/bin/di-bridge")
        }
        if agent == .cursor {
            let url = URL(fileURLWithPath: home).appendingPathComponent(CursorHookConfiguration.relativeConfigPath)
            guard let config = try? HookConfigurationFile.read(at: url) else { return false }
            return CursorHookConfiguration.isConfigured(in: config, bridgePath: "\(home)/.xisland/bin/di-bridge")
        }
        switch agent {
        case .openCode:
            guard let text = try? String(contentsOf: openCodePluginURL, encoding: .utf8),
                  let expected = try? OpenCodePluginConfiguration.source(bridgePath: "\(home)/.xisland/bin/di-bridge") else { return false }
            return text == expected
        case .kiloCode:
            guard let text = try? String(contentsOf: kiloCodePluginURL, encoding: .utf8),
                  let expected = try? KiloPluginConfiguration.source(bridgePath: "\(home)/.xisland/bin/di-bridge") else { return false }
            return text == expected
        case .antigravity:
            let url = URL(fileURLWithPath: home).appendingPathComponent(AntigravityHookConfiguration.relativeConfigPath)
            guard let config = try? HookConfigurationFile.read(at: url) else { return false }
            return AntigravityHookConfiguration.isConfigured(in: config, bridgePath: "\(home)/.xisland/bin/di-bridge")
        case .copilot:
            return VSCodeHookInstallation.isConfigured(homeDirectory: home, bridgePath: "\(home)/.xisland/bin/di-bridge")
        case .kimi:
            return KimiHookInstallation.isConfigured(homeDirectory: home, bridgePath: "\(home)/.xisland/bin/di-bridge",
                                                      environment: ProcessInfo.processInfo.environment)
        case .deepseek:
            return DeepSeekHookInstallation.isConfigured(homeDirectory: home, bridgePath: "\(home)/.xisland/bin/di-bridge",
                                                        environment: ProcessInfo.processInfo.environment)
        case .amp:
            guard let text = try? String(contentsOf: ampPluginURL, encoding: .utf8),
                  let expected = try? AmpPluginConfiguration.source(bridgePath: "\(home)/.xisland/bin/di-bridge") else { return false }
            return text == expected
        case .pi:
            guard let piPluginURL, let text = try? String(contentsOf: piPluginURL, encoding: .utf8),
                  let expected = try? PiPluginConfiguration.source(bridgePath: "\(home)/.xisland/bin/di-bridge") else { return false }
            return text == expected
        case .aider:
            let url = URL(fileURLWithPath: home).appendingPathComponent(AiderWrapperConfiguration.relativePath)
            return AiderWrapperConfiguration.isConfigured(at: url, bridgePath: "\(home)/.xisland/bin/di-bridge")
        default: return false
        }
    }

    private static func removeConfiguration(for agent: AgentType) {
        guard !Task.isCancelled else { return }
        if MCPConfigurationManager.canRemove(agent) {
            _ = try? MCPConfigurationManager.remove(agent)
        }
        if usesExternalIntegration(agent) { return }
        if agent == .codeBuddy {
            let url = URL(fileURLWithPath: home).appendingPathComponent(CodeBuddyHookConfiguration.relativeConfigPath)
            do { try HookConfigurationFile.update(at: url) { try CodeBuddyHookConfiguration.removing(from: $0) } }
            catch { print("[ZeroConfig] CodeBuddy hook removal failed: \(error.localizedDescription)") }
            return
        }
        if agent == .cline {
            let directory = clineHooksDirectory
            do { try ClineHookConfiguration.remove(from: directory) }
            catch { print("[ZeroConfig] Cline hook removal failed: \(error.localizedDescription)") }
            return
        }
        if agent == .trae || agent == .qoder {
            // 关闭接入也要清理已卸载版本遗留的自有条目，不创建缺失的文件。
            let directory = URL(fileURLWithPath: home)
            let files: EditionHookFiles = agent == .trae
                ? .trae(home: directory, cn: true, international: true)
                : .qoder(home: directory, cn: true, international: true,
                         cnDirectory: ProcessInfo.processInfo.environment["QODERCN_CONFIG_DIR"])
            do { try files.update(.remove, bridgePath: "\(home)/.xisland/bin/di-bridge") }
            catch { print("[ZeroConfig] \(agent.rawValue) hook removal failed: \(error.localizedDescription)") }
            return
        }
        if let profile = effectiveNativeProfile(for: agent) {
            guard let url = profile.configurationURL(homeDirectory: URL(fileURLWithPath: home)) else { return }
            do { try HookConfigurationFile.update(at: url) { try profile.removing(from: $0) } }
            catch { print("[ZeroConfig] \(agent.rawValue) hook removal failed: \(error.localizedDescription)") }
            return
        }
        if agent == .devin {
            let url = URL(fileURLWithPath: home).appendingPathComponent(DevinHookConfiguration.relativeConfigPath)
            do { try HookConfigurationFile.update(at: url) { try DevinHookConfiguration.removing(from: $0) } }
            catch { print("[ZeroConfig] Devin hook removal failed: \(error.localizedDescription)") }
            return
        }
        if agent == .windsurf {
            let url = URL(fileURLWithPath: home).appendingPathComponent(WindsurfHookConfiguration.relativeConfigPath)
            do { try HookConfigurationFile.update(at: url) { try WindsurfHookConfiguration.removing(from: $0) } }
            catch { print("[ZeroConfig] Windsurf hook removal failed: \(error.localizedDescription)") }
            return
        }
        if agent == .copilotCli {
            guard let url = CopilotCliHookConfiguration.configURL(homeDirectory: home, environment: ProcessInfo.processInfo.environment) else { return }
            do { try HookConfigurationFile.update(at: url) { try CopilotCliHookConfiguration.removing(from: $0) } }
            catch { print("[ZeroConfig] Copilot CLI hook removal failed: \(error.localizedDescription)") }
            return
        }
        if agent == .cursor {
            let url = URL(fileURLWithPath: home).appendingPathComponent(CursorHookConfiguration.relativeConfigPath)
            do { try HookConfigurationFile.update(at: url) { try CursorHookConfiguration.removing(from: $0) } }
            catch { print("[ZeroConfig] Cursor hook removal failed: \(error.localizedDescription)") }
            return
        }
        switch agent {
        case .openCode:
            do {
                let text = try String(contentsOf: openCodePluginURL, encoding: .utf8)
                if OpenCodePluginConfiguration.isOwnedSource(text) {
                    try removeOpenCodeLegacyRegistration(at: openCodePluginURL)
                    try Task.checkCancellation()
                    try FileManager.default.removeItem(at: openCodePluginURL)
                }
            } catch {
                print("[ZeroConfig] OpenCode plugin removal failed: \(error.localizedDescription)")
            }
        case .kiloCode:
            do {
                let text = try String(contentsOf: kiloCodePluginURL, encoding: .utf8)
                if KiloPluginConfiguration.isOwnedSource(text) {
                    try Task.checkCancellation()
                    try FileManager.default.removeItem(at: kiloCodePluginURL)
                }
            } catch {
                print("[ZeroConfig] Kilo Code plugin removal failed: \(error.localizedDescription)")
            }
        case .antigravity:
            let url = URL(fileURLWithPath: home).appendingPathComponent(AntigravityHookConfiguration.relativeConfigPath)
            do {
                try HookConfigurationFile.update(at: url, preservingTopLevelKey: AntigravityHookConfiguration.hookName) {
                    try AntigravityHookConfiguration.removing(from: $0)
                }
            } catch {
                print("[ZeroConfig] Antigravity hook removal failed: \(error.localizedDescription)")
            }
        case .doubaoWork:
            break
        case .copilot:
            do { try VSCodeHookInstallation.remove(homeDirectory: home) }
            catch { print("[ZeroConfig] VS Code Local hook removal failed: \(error.localizedDescription)") }
        case .kimi:
            do { try KimiHookInstallation.remove(homeDirectory: home, environment: ProcessInfo.processInfo.environment) }
            catch { print("[ZeroConfig] Kimi hook removal failed: \(error.localizedDescription)") }
        case .deepseek:
            do { try DeepSeekHookInstallation.remove(homeDirectory: home, environment: ProcessInfo.processInfo.environment) }
            catch { print("[ZeroConfig] Codewhale hook removal failed: \(error.localizedDescription)") }
        case .amp:
            do {
                let text = try String(contentsOf: ampPluginURL, encoding: .utf8)
                if AmpPluginConfiguration.isOwnedSource(text) {
                    try Task.checkCancellation()
                    try FileManager.default.removeItem(at: ampPluginURL)
                }
            } catch {
                print("[ZeroConfig] Amp plugin removal failed: \(error.localizedDescription)")
            }
        case .pi:
            guard let piPluginURL else { return }
            do {
                let text = try String(contentsOf: piPluginURL, encoding: .utf8)
                if PiPluginConfiguration.isOwnedSource(text) {
                    try Task.checkCancellation()
                    try FileManager.default.removeItem(at: piPluginURL)
                }
            } catch {
                print("[ZeroConfig] Pi extension removal failed: \(error.localizedDescription)")
            }
        case .aider:
            let url = URL(fileURLWithPath: home).appendingPathComponent(AiderWrapperConfiguration.relativePath)
            do { try AiderWrapperConfiguration.remove(at: url) }
            catch { print("[ZeroConfig] Aider wrapper removal failed: \(error.localizedDescription)") }
        default: return
        }
    }
}
