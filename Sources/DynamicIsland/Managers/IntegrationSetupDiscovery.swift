import AppKit
import CryptoKit
import DIShared
import Foundation

struct IntegrationSetupDiscoveryEntry: Sendable {
    let agent: AgentType
    let installed: Bool
    let configured: Bool
    let fingerprint: String
    let appURL: URL?
    let codexBinary: URL?
    let detail: String?
    let canAutoConfigure: Bool
    let mcpRequired: Bool
    let editionHooks: EditionHookFiles?

    init(agent: AgentType, installed: Bool, configured: Bool, fingerprint: String,
         appURL: URL?, codexBinary: URL?, detail: String?, canAutoConfigure: Bool,
         mcpRequired: Bool = false, editionHooks: EditionHookFiles? = nil) {
        self.agent = agent
        self.installed = installed
        self.configured = configured
        self.fingerprint = fingerprint
        self.appURL = appURL
        self.codexBinary = codexBinary
        self.detail = detail
        self.canAutoConfigure = canAutoConfigure
        self.mcpRequired = mcpRequired
        self.editionHooks = editionHooks
    }
}

enum IntegrationSetupDiscovery {
    struct Environment: Sendable {
        let homeDirectory: URL
        let path: String
        let applicationURL: @Sendable (String) -> URL?
        /// 仅少数客户端（如豆包工作独立端）未公布 bundle id，按安装名核对。
        var applicationNamedURL: @Sendable (String) -> URL? = { _ in nil }
        let isExecutable: @Sendable (URL) -> Bool
        let extensionIDs: Set<String>?
        let hasConfiguration: @Sendable (AgentType) -> Bool
        var qoderCNDirectory: String?
        var configDirectories: [String: String] = [:]
        var hasCopilotConfiguration: (@Sendable ([VSCodeHookInstallation.Edition]) -> Bool)?

        @MainActor
        static var live: Self {
            let home = FileManager.default.homeDirectoryForCurrentUser
            // AppKit 留在主线程，只把不可变的 URL 快照交给文件扫描。
            let identifiers = Set(AgentType.allCases.flatMap { applicationIDs(for: $0) }
                + ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"])
            let applications = Dictionary(uniqueKeysWithValues: identifiers.compactMap { identifier in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier).map { (identifier, $0) }
            })
            return Self(homeDirectory: home, path: ProcessInfo.processInfo.environment["PATH"] ?? "",
                        applicationURL: { applications[$0] },
                        applicationNamedURL: { name in
                            guard !name.isEmpty, !name.contains("/") else { return nil }
                            let candidates = ["/Applications/\(name).app",
                                              home.appendingPathComponent("Applications/\(name).app").path]
                            return candidates.first { FileManager.default.fileExists(atPath: $0) }
                                .map { URL(fileURLWithPath: $0) }
                        },
                        isExecutable: { url in
                            var directory: ObjCBool = false
                            return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
                                && !directory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
                        }, extensionIDs: nil,
                        hasConfiguration: { ZeroConfigManager.hasConfiguration(for: $0) },
                        qoderCNDirectory: ProcessInfo.processInfo.environment["QODERCN_CONFIG_DIR"],
                        configDirectories: ProcessInfo.processInfo.environment.filter {
                            ClientHookScope.variables.values.contains($0.key)
                        }, hasCopilotConfiguration: { editions in
                            VSCodeHookInstallation.isConfigured(homeDirectory: home.path,
                                bridgePath: home.appendingPathComponent(".xisland/bin/di-bridge").path,
                                editions: editions)
                        })
        }
    }

    @MainActor
    static func scan() async -> [IntegrationSetupDiscoveryEntry] {
        await scanInBackground(environment: .live)
    }

    static func scanInBackground(environment: Environment) async -> [IntegrationSetupDiscoveryEntry] {
        (try? await IntegrationSetupIO.run { scan(environment: environment) }) ?? []
    }

    static func scan(environment: Environment) -> [IntegrationSetupDiscoveryEntry] {
        let bridge = environment.homeDirectory.appendingPathComponent(".xisland/bin/di-bridge").path
        let byEdition = environment.extensionIDs == nil ? extensionInventory(home: environment.homeDirectory) : [:]
        let extensions = environment.extensionIDs.map { Set($0.map { $0.lowercased() }) }
            ?? Set(byEdition.values.joined())
        let bundledHosts = VSCodeHookInstallation.Edition.allCases.filter { edition in
            guard environment.extensionIDs == nil, let host = environment.applicationURL(edition.bundleID) else { return false }
            return hasBundledCopilot(in: host)
        }
        let directories = executableDirectories(home: environment.homeDirectory, path: environment.path)
        func executable(_ names: [String]) -> URL? {
            for name in names {
                for directory in directories {
                    guard !Task.isCancelled else { return nil }
                    let url = directory.appendingPathComponent(name, isDirectory: false)
                    guard environment.isExecutable(url) else { continue }
                    // 随 VS Code 提供的启动器即使没有安装 CLI 也可执行。内置宿主另核对扩展清单。
                    if name == "copilot", url.resolvingSymlinksInPath().path.hasSuffix("/bin/copilot-shim/copilot") {
                        continue
                    }
                    return url
                }
            }
            return nil
        }
        var result: [IntegrationSetupDiscoveryEntry] = []
        for agent in AgentType.allCases where agent.isSupported {
            guard !Task.isCancelled else { return [] }
            let descriptor = IntegrationSetupDescriptor.descriptor(for: agent, language: "en")
            let appIDs = applicationIDs(for: agent)
            let applications = appIDs.compactMap { id in environment.applicationURL(id).map { (id, $0) } }
            let binary = executable(executableNames(for: agent))
            let namedApp = namedApplication(for: agent).flatMap { environment.applicationNamedURL($0) }
            let extensionInstalled = extensionIDs(for: agent).contains { extensions.contains($0) }
            var app = applications.first?.1 ?? namedApp ?? (extensionInstalled
                ? environment.applicationURL("com.microsoft.VSCode") ?? environment.applicationURL("com.microsoft.VSCodeInsiders") : nil)
            let codexBinary = agent == .codex ? applications.lazy.flatMap { codexExecutables(in: $0.1) }
                .first(where: environment.isExecutable) ?? binary : nil
            var installed = app != nil || binary != nil || extensionInstalled
            var automatic = descriptor.canAutoConfigure
            var detail: String?
            var editionHooks: EditionHookFiles?
            var copilotHosts: [VSCodeHookInstallation.Edition] = []
            if agent == .glm {
                installed = false
                automatic = false
                detail = "GLM 是模型来源，需要通过已接入的客户端上报。"
            } else if agent == .cursor, app == nil, binary == nil,
                      let alias = executable(["agent"]) {
                // 官方 CLI 也可能只留下 agent 符号链接。解析目标即可，扫描时不运行命令。
                installed = alias.resolvingSymlinksInPath().lastPathComponent == "cursor-agent"
            } else if agent == .trae {
                let files = EditionHookFiles.trae(home: environment.homeDirectory,
                    cn: applications.contains { $0.0 == "cn.trae.app" },
                    international: applications.contains { $0.0 == "com.trae.app" })
                editionHooks = files
                automatic = !files.urls.isEmpty
                if installed && !automatic { detail = "TRAE Solo 需单独核对 Hooks 设置。" }
            } else if agent == .qoder {
                let cn = executable(["qodercn"]) != nil
                installed = installed || cn
                let files = EditionHookFiles.qoder(home: environment.homeDirectory, cn: cn,
                    international: binary != nil, cnDirectory: environment.qoderCNDirectory)
                editionHooks = files
                automatic = !files.invalidCNDirectory && !files.urls.isEmpty
                if installed && !automatic { detail = "请为 QODERCN_CONFIG_DIR 指定绝对路径。" }
            } else if agent == .copilot {
                // 仅有编辑器不算安装。内置扩展也不代表用户启用了旧版 Local 运行时。
                installed = extensionInstalled
                if environment.extensionIDs == nil {
                    if extensionInstalled {
                        copilotHosts = copilotEditions(in: byEdition)
                    } else {
                        copilotHosts = bundledHosts
                        installed = !copilotHosts.isEmpty
                        automatic = false
                    }
                    app = copilotHosts.compactMap { environment.applicationURL($0.bundleID) }.first
                }
            } else if agent == .copilotCli, !bundledHosts.isEmpty {
                // 新运行时无需另装 CLI。编辑器和命令行共用一个注册目标和原生会话命名空间。
                installed = true
                app = bundledHosts.compactMap { environment.applicationURL($0.bundleID) }.first
            } else if agent == .tabnine || agent == .codeBuddy {
                automatic = automatic && binary != nil
                if installed && !automatic { detail = "自动配置需要对应的 CLI，IDE 扩展需单独核对。" }
            } else if agent == .deepseek {
                automatic = binary?.lastPathComponent == "codewhale"
                if installed && !automatic { detail = "自动配置仅覆盖已核对的 Codewhale 发布线。" }
            } else if agent == .amazonQ && binary?.lastPathComponent == "q" {
                detail = "已发现旧 Amazon Q 入口；当前接入仅覆盖 qchat 1.19.7 包装器。"
            } else if agent == .doubaoWork {
                detail = installed
                    ? "已发现豆包工作。该客户端没有公开 hooks，需在插件页手动添加本地连接器。"
                    : nil
            } else if agent == .antigravity {
                detail = "Antigravity App / CLI / IDE 共用 ~/.gemini/config/hooks.json 的全局 hooks。"
            } else if agent == .kiloCode {
                detail = "Kilo Code CLI 与 VS Code 扩展共用 ~/.config/kilo/plugin；插件只观察，权限与问答仍在 Kilo 内处理。"
            }
            let directoryKey = ClientHookScope.variables[agent.rawValue]
            let scope = ClientHookScope(agent: agent.rawValue, home: environment.homeDirectory,
                                        environment: environment.configDirectories)
            let validDirectory = directoryKey == nil || scope != nil
            let hookConfigured: Bool
            if !installed || agent == .glm || agent == .muse || !validDirectory {
                hookConfigured = false
            } else if agent == .copilot, let check = environment.hasCopilotConfiguration {
                hookConfigured = check(copilotHosts)
            } else {
                hookConfigured = editionHooks?.isConfigured(bridgePath: bridge) ?? environment.hasConfiguration(agent)
            }
            let mcpRequired = installed && ApprovalContextMapSettings.isEnabled()
                && MCPConfigurationManager.isSupported(agent)
                && MCPConfigurationManager.isConsentGranted(for: agent, bridgePath: bridge)
            let mcpConfigured = !mcpRequired || MCPConfigurationManager.isConfigured(
                for: agent, bridgePath: bridge, homeDirectory: environment.homeDirectory, environment: environment.configDirectories
            )
            let configured = hookConfigured && mcpConfigured
            var definition = try? expectedDefinition(for: agent, homeDirectory: environment.homeDirectory.path, bridgePath: bridge)
            if !copilotHosts.isEmpty {
                definition = definition.map { $0 + "\nvscode-hosts\n" + copilotHosts.map(\.bundleID).joined(separator: "\n") }
            }
            if let editionHooks, let current = definition {
                definition = current + editionHooks.fingerprintSuffix
            }
            if MCPConfigurationManager.isSupported(agent),
               let mcp = MCPConfigurationManager.expectedDefinition(
                for: agent, bridgePath: bridge, homeDirectory: environment.homeDirectory, environment: environment.configDirectories
            ) {
                definition = (definition ?? "") + "\napproval-graph-mcp-v1\n" + mcp
                if let mcpID = scope?.mcpIdentifier {
                    definition = definition.map { $0 + "\nmcp-location\n" + mcpID }
                }
                if installed, ApprovalContextMapSettings.isEnabled() {
                    switch MCPConfigurationManager.consentDecision(for: agent, bridgePath: bridge) {
                    case true?:
                        detail = mcpConfigured
                            ? "审批任务图 MCP 已配置；重启客户端后首次调用会请求信任。"
                            : "审批任务图 MCP 将在下次自动配置时写入；完成后需重启客户端并确认首次信任。"
                    case false?:
                        detail = "审批任务图 MCP 尚未启用，可在 X Island 中重新配置。"
                    case nil:
                        detail = "首次启用审批任务图 MCP 前会显示将写入的客户端和完整命令。"
                    }
                }
            }
            if definition == nil { automatic = false; detail = "无法生成当前接入定义。" }
            if let scopeID = scope?.identifier {
                definition = definition.map { $0 + "\nclient-location\n" + scopeID }
            } else if let key = directoryKey, !validDirectory {
                automatic = false
                detail = "请为 \(key) 指定有效的绝对目录。"
            }
            let data = Data("xisland-integration-v2\n\(agent.rawValue)\n\(automatic)\n\(configured)\n\(mcpRequired)\n\(definition ?? "unavailable")".utf8)
            let fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            result.append(IntegrationSetupDiscoveryEntry(agent: agent, installed: installed, configured: configured,
                fingerprint: fingerprint, appURL: app, codexBinary: codexBinary,
                detail: detail, canAutoConfigure: installed && automatic, mcpRequired: mcpRequired,
                editionHooks: editionHooks))
        }
        return result
    }

    static func automaticAgents(in entries: [IntegrationSetupDiscoveryEntry], requested: Set<AgentType>? = nil) -> Set<AgentType> {
        Set(entries.filter { $0.agent.isSupported && $0.installed && $0.canAutoConfigure
            && (requested?.contains($0.agent) ?? true) }.map(\.agent))
    }

    static func codexExpectedCommands() -> Set<String> {
        codexExpectedCommands(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
    }

    static func codexExpectedCommands(homeDirectory: URL) -> Set<String> {
        guard let profile = NativeHookProfile.profile(for: .codex),
              let config = try? profile.merging(into: [:], bridgePath: homeDirectory.appendingPathComponent(".xisland/bin/di-bridge").path),
              let events = config["hooks"] as? [String: [[String: Any]]] else { return [] }
        return Set(events.values.flatMap { $0 }.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
            .compactMap { $0["command"] as? String })
    }

    private static func expectedDefinition(for agent: AgentType, homeDirectory: String, bridgePath: String) throws -> String {
        func json(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
        }
        if let profile = ZeroConfigManager.effectiveNativeProfile(for: agent, homeDirectory: homeDirectory) {
            return try json(profile.merging(into: [:], bridgePath: bridgePath))
        }
        switch agent {
        case .devin: return try json(DevinHookConfiguration.merging(into: [:], bridgePath: bridgePath))
        case .antigravity: return try json(AntigravityHookConfiguration.hooksFile(bridgePath: bridgePath))
        case .windsurf: return try json(WindsurfHookConfiguration.merging(into: [:], bridgePath: bridgePath))
        case .copilotCli: return try json(CopilotCliHookConfiguration.merging(into: [:], bridgePath: bridgePath))
        case .cursor: return try json(CursorHookConfiguration.merging(into: [:], bridgePath: bridgePath))
        case .trae: return try json(TraeHookConfiguration.merging(into: [:], bridgePath: bridgePath))
        case .codeBuddy: return try json(CodeBuddyHookConfiguration.merging(into: [:], bridgePath: bridgePath))
        case .cline: return try ClineHookConfiguration.events.map {
            try ClineHookConfiguration.eventFileContents(event: $0, bridgePath: bridgePath)
        }.joined(separator: "\n")
        case .copilot:
            return try json(VSCodeHookConfiguration.merging(into: [:], bridgePath: bridgePath))
                + VSCodeHookSettings.registering(in: "{}", hookPath: VSCodeHookConfiguration.registeredPath)
        case .kimi:
            return try KimiHookConfiguration.Runtime.allCases.map {
                try KimiHookConfiguration.merging(into: "", bridgePath: bridgePath, runtime: $0)
            }.joined(separator: "\n")
        case .deepseek: return try DeepSeekHookConfiguration.merging(into: "", bridgePath: bridgePath)
        case .openCode: return try OpenCodePluginConfiguration.source(bridgePath: bridgePath)
        case .kiloCode: return try KiloPluginConfiguration.source(bridgePath: bridgePath)
        case .amp: return try AmpPluginConfiguration.source(bridgePath: bridgePath)
        case .pi: return try PiPluginConfiguration.source(bridgePath: bridgePath)
        case .aider: return try AiderWrapperConfiguration.source(bridgePath: bridgePath)
        case .muse: return MuseTaskReport.definition
        case .workBuddy, .hermes, .doubaoWork:
            let files: [String: Data]
            switch agent {
            case .workBuddy: files = try WorkBuddyPluginConfiguration.files(bridgePath: bridgePath)
            case .hermes: files = try HermesPluginConfiguration.files(bridgePath: bridgePath)
            default: files = try DoubaoWorkConnectorConfiguration.files(bridgePath: bridgePath)
            }
            return files.keys.sorted().map { $0 + ":" + String(decoding: files[$0]!, as: UTF8.self) }.joined(separator: "\n")
        case .kiro:
            return try json(KiroHookConfiguration.merging(into: [:], bridgePath: bridgePath,
                cliVersion: KiroHookConfiguration.documentedCLIVersion, engine: "v3"))
        default: return "manual-integration-v1:\(agent.rawValue)"
        }
    }

    static func codexExecutables(in app: URL) -> [URL] {
        [app.appendingPathComponent("Contents/Resources/codex-cli/bin/codex"),
         app.appendingPathComponent("Contents/Resources/codex")]
    }

    static func executableDirectories(home homeURL: URL, path: String) -> [URL] {
        let home = homeURL.path
        let directories = path.split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "\(home)/.local/bin",
               "\(home)/.cargo/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin",
               "\(home)/.opencode/bin", "\(home)/.claude/local"]
        // GUI 的 PATH 与常用安装目录往往重合。按搜索顺序去重，每轮只生成一次。
        var seen = Set<String>()
        return directories.compactMap { path in
            guard path.hasPrefix("/") else { return nil }
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            return seen.insert(directory.path).inserted ? directory : nil
        }
    }

    private static func namedApplication(for agent: AgentType) -> String? {
        // 官方帮助中心确认独立端安装为 /Applications/DoubaoWork.app，但未公布 bundle id。
        agent == .doubaoWork ? "DoubaoWork" : nil
    }

    private static func executableNames(for agent: AgentType) -> [String] {
        switch agent {
        case .claudeCode: ["claude"]
        case .codex: ["codex"]
        // “cursor” 可能只是编辑器启动器，“agent” 也可能属于其他工具。
        case .cursor: ["cursor-agent"]
        case .grokTerminal: ["grok"]
        case .geminiCli: ["gemini"]
        case .antigravity: ["agy"]
        case .openCode: ["opencode"]
        case .kiloCode: ["kilo"]
        case .droid: ["droid"]
        case .qoder: ["qodercli", "qoder"]
        case .codeBuddy: ["codebuddy"]
        case .qwen: ["qwen"]
        case .kimi: ["kimi", "kimi-code"]
        case .deepseek: ["codewhale", "deepseek"]
        case .kiro: ["kiro-cli"]
        case .hermes: ["hermes"]
        case .amp: ["amp"]
        case .pi: ["pi"]
        case .aider: ["aider"]
        case .devin: ["devin"]
        case .amazonQ: ["qchat", "q"]
        case .tabnine: ["tabnine"]
        case .cody: ["cody"]
        case .copilotCli: ["copilot"]
        case .`continue`: ["cn"]
        default: []
        }
    }

    private static func applicationIDs(for agent: AgentType) -> [String] {
        switch agent {
        case .trae: ["cn.trae.app", "com.trae.app", "cn.trae.solo.app"]
        case .copilot: VSCodeHookInstallation.Edition.allCases.map(\.bundleID)
        case .jetbrainsAi:
            ["com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.pycharm", "com.jetbrains.pycharm.ce",
             "com.jetbrains.WebStorm", "com.jetbrains.goland", "com.jetbrains.CLion", "com.jetbrains.rider",
             "com.jetbrains.PhpStorm", "com.jetbrains.RubyMine", "com.jetbrains.rustrover"]
        default: agent.bundleIds
        }
    }

    private static func extensionIDs(for agent: AgentType) -> [String] {
        switch agent {
        case .copilot: ["github.copilot", "github.copilot-chat"]
        case .cline: ["saoudrizwan.claude-dev"]
        case .rooCode: ["rooveterinaryinc.roo-cline"]
        case .`continue`: ["continue.continue"]
        case .cody: ["sourcegraph.cody-ai"]
        case .amazonQ: ["amazonwebservices.amazon-q-vscode"]
        case .tabnine: ["tabnine.tabnine-vscode"]
        case .kiloCode: ["kilocode.kilo-code"]
        default: []
        }
    }

    private static func hasBundledCopilot(in app: URL) -> Bool {
        let file = app.appendingPathComponent("Contents/Resources/app/extensions/copilot/package.json")
        return extensionIdentifier(at: file) == "github.copilot-chat"
    }

    private static func extensionIdentifier(at manifest: URL) -> String? {
        guard let info = try? manifest.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576,
              let data = try? Data(contentsOf: manifest),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let publisher = value["publisher"] as? String, let name = value["name"] as? String else { return nil }
        return "\(publisher).\(name)".lowercased()
    }

    static func installedExtensionIDs(home: URL) -> Set<String> {
        Set(extensionInventory(home: home).values.joined())
    }

    static func copilotEditions(home: URL) -> [VSCodeHookInstallation.Edition] {
        copilotEditions(in: extensionInventory(home: home))
    }

    private static func copilotEditions(in inventory: [VSCodeHookInstallation.Edition: Set<String>])
        -> [VSCodeHookInstallation.Edition] {
        VSCodeHookInstallation.Edition.allCases.filter { edition in
            !(inventory[edition] ?? []).isDisjoint(with: extensionIDs(for: .copilot))
        }
    }

    private static func extensionInventory(home: URL) -> [VSCodeHookInstallation.Edition: Set<String>] {
        var result: [VSCodeHookInstallation.Edition: Set<String>] = [:]
        for edition in VSCodeHookInstallation.Edition.allCases {
            let root = home.appendingPathComponent(edition.extensionPath)
            guard let directories = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                else { continue }
            for directory in directories {
                guard !Task.isCancelled else { return [:] }
                if let id = extensionIdentifier(at: directory.appendingPathComponent("package.json")) {
                    result[edition, default: []].insert(id)
                }
            }
        }
        return result
    }
}
