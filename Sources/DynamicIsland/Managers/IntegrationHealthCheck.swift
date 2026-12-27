import Foundation
import Darwin
import DIShared

/// 主动体检只读客户端已知位置。返回计数和建议，不携带原命令、环境变量或会话内容。
enum IntegrationHealthCheck {
    struct Item: Identifiable, Equatable, Sendable {
        let agent: AgentType?
        let title: String
        let issue: Issue
        var id: String { (agent?.rawValue ?? "bridge") + "-" + title }
    }

    enum Issue: Equatable, Sendable {
        case bridgeMissing
        case unavailable
        case verified(Int)
        case preview(before: Int, after: Int, retained: Int)
        case plugin(enabled: Int, stale: Int, redirected: Int, variant: String? = nil)
        case connector
        case manual
        case waiting
        case authorizedOnly
        case awaitingAuthorization
        case missingMap
        case checkFailed

        var needsAttention: Bool {
            switch self {
            case .bridgeMissing, .unavailable, .preview, .awaitingAuthorization, .missingMap, .connector, .checkFailed: return true
            case .plugin(let enabled, let stale, let redirected, _):
                return enabled != 1 || stale > 0 || redirected > 0
            default: return false
            }
        }
    }

    static func scan(_ entries: [IntegrationSetupDiscoveryEntry], home: URL,
                     environment: [String: String], phases: [AgentType: IntegrationSetupPhase]) -> [Item] {
        let bridge = home.appendingPathComponent(".xisland/bin/di-bridge").path
        var items: [Item] = []
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: bridge, isDirectory: &isDirectory)
            || isDirectory.boolValue || !FileManager.default.isExecutableFile(atPath: bridge) {
            items.append(Item(agent: nil, title: "di-bridge", issue: .bridgeMissing))
        }
        for entry in entries where entry.installed && phases[entry.agent] != .disabled {
            guard !Task.isCancelled else { return [] }
            let agent = entry.agent
            func add(_ issue: Issue, title: String? = nil) {
                items.append(Item(agent: agent, title: title ?? agent.displayName, issue: issue))
            }
            if phases[agent] == .needsAuthorization { add(.awaitingAuthorization, title: agent.displayName + " · Hooks") }
            if phases[agent] == .checkFailed { add(.checkFailed, title: agent.displayName + " · X Island") }
            if agent == .workBuddy {
                add(workBuddy(in: home))
                continue
            }
            if let editions = entry.editionHooks {
                if editions.invalidCNDirectory { add(.unavailable, title: "Qoder CN") }
                for file in editions.urls {
                    add(preview(agent, file: file, bridge: bridge), title: editions.editionName(for: file))
                }
                if editions.urls.isEmpty && !editions.invalidCNDirectory { add(.manual) }
                continue
            }
            let file: URL?
            switch agent {
            case .windsurf: file = home.appendingPathComponent(WindsurfHookConfiguration.relativeConfigPath)
            case .devin: file = home.appendingPathComponent(DevinHookConfiguration.relativeConfigPath)
            case .cursor: file = home.appendingPathComponent(CursorHookConfiguration.relativeConfigPath)
            case .copilotCli: file = CopilotCliHookConfiguration.configURL(homeDirectory: home.path, environment: environment)
            case .antigravity: file = home.appendingPathComponent(AntigravityHookConfiguration.relativeConfigPath)
            case .codeBuddy: file = home.appendingPathComponent(CodeBuddyHookConfiguration.relativeConfigPath)
            default:
                if let profile = ZeroConfigManager.effectiveNativeProfile(for: agent, homeDirectory: home.path) {
                    file = profile.configurationURL(homeDirectory: home, environment: environment)
                } else {
                    if phases[agent] == .checkFailed { continue }
                    if agent == .doubaoWork && phases[agent] != .connected { add(.connector) }
                    else if phases[agent] == .connected { add(.authorizedOnly) }
                    else { add(entry.configured ? .waiting : .manual) }
                    continue
                }
            }
            guard let file else { add(.unavailable); continue }
            let issue = preview(agent, file: file, bridge: bridge)
            add(issue)
            if case .verified = issue, entry.mcpRequired && !entry.configured {
                add(.missingMap, title: agent.displayName + " · MCP")
            }
        }
        return items.sorted {
            if $0.issue.needsAttention != $1.issue.needsAttention { return $0.issue.needsAttention }
            return $0.title < $1.title
        }
    }

    /// 使用和写入器相同的剥离及合并规则，仅在内存中计算方案。
    static func preview(_ agent: AgentType, file: URL, bridge: String) -> Issue {
        do {
            let source = try HookConfigurationFile.read(at: file)
            typealias Config = [String: Any]
            func compare(_ remove: (Config) throws -> Config,
                         _ merge: (Config, String) throws -> Config,
                         _ matches: (Config, String) -> Bool,
                         atRoot: Bool = false) throws -> Issue {
                let stripped = try remove(source)
                func count(_ config: Config) -> Int {
                    // 忽略 MCP、环境变量及其他设置中恰好名为 command 的字段。
                    let events = atRoot ? config : config["hooks"] as? Config ?? [:]
                    return commands(in: events).count
                }
                let keep = count(stripped)
                let before = count(source) - keep
                if before > 0 && matches(source, bridge) { return .verified(before) }
                let after = count(try merge(source, bridge)) - keep
                guard before >= 0, after > 0 else { return .unavailable }
                return .preview(before: before, after: after, retained: keep)
            }
            switch agent {
            case .trae:
                return try compare(TraeHookConfiguration.removing, TraeHookConfiguration.merging,
                                   TraeHookConfiguration.isConfigured)
            case .cursor:
                return try compare(CursorHookConfiguration.removing, CursorHookConfiguration.merging,
                                   CursorHookConfiguration.isConfigured)
            case .copilotCli:
                return try compare(CopilotCliHookConfiguration.removing, CopilotCliHookConfiguration.merging,
                                   CopilotCliHookConfiguration.isConfigured)
            case .antigravity:
                return try compare(AntigravityHookConfiguration.removing, AntigravityHookConfiguration.merging,
                                   AntigravityHookConfiguration.isConfigured, atRoot: true)
            case .codeBuddy:
                return try compare(CodeBuddyHookConfiguration.removing, CodeBuddyHookConfiguration.merging,
                                   CodeBuddyHookConfiguration.isConfigured)
            case .devin:
                return try compare(DevinHookConfiguration.removing, DevinHookConfiguration.merging,
                                   DevinHookConfiguration.isConfigured)
            case .windsurf:
                return try compare(WindsurfHookConfiguration.removing, WindsurfHookConfiguration.merging,
                                   WindsurfHookConfiguration.isConfigured)
            default:
                guard let profile = ZeroConfigManager.effectiveNativeProfile(for: agent,
                    homeDirectory: file.deletingLastPathComponent().deletingLastPathComponent().path) else { return .manual }
                return try compare(profile.removing, profile.merging, profile.isConfigured, atRoot: profile.hooksAreAtRoot)
            }
        } catch { return .unavailable }
    }

    private static func commands(in value: Any) -> [String] {
        if let list = value as? [Any] { return list.flatMap(commands) }
        guard let map = value as? [String: Any] else { return [] }
        if let cmd = map["command"] as? String ?? map["bash"] as? String ?? map["exec"] as? String {
            return [cmd]
        }
        return map.values.flatMap(commands)
    }

    static func workBuddy(in home: URL) -> Issue {
        let root = home.appendingPathComponent(".workbuddy", isDirectory: true)
        do {
            let settings = try HookConfigurationFile.read(at: root.appendingPathComponent("settings.json"))
            guard let enabled = settings["enabledPlugins"] as? [String: Any] else {
                return settings["enabledPlugins"] == nil ? .manual : .unavailable
            }
            let ids = enabled.keys.filter {
                $0.hasPrefix("xisland-workbuddy-") && (enabled[$0] as? Bool == true)
            }
            guard !ids.isEmpty else { return .manual }
            let plugins = root.appendingPathComponent("plugins", isDirectory: true)
            let index = try HookConfigurationFile.read(at: plugins.appendingPathComponent("installed_plugins.json"))
            guard let values = index["plugins"] as? [String: Any] else { return .unavailable }
            var stale = 0, redirected = 0
            var variants = Set<String>()
            for key in ids {
                guard let rows = values[key] as? [[String: Any]], rows.count == 1,
                      let path = rows.first?["installPath"] as? String, path.hasPrefix("/") else { return .unavailable }
                let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("hooks/hooks.json")
                guard url.resolvingSymlinksInPath().path.hasPrefix(plugins.resolvingSymlinksInPath().path + "/"),
                      let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576 else { return .unavailable }
                let configuration = try HookConfigurationFile.read(at: url)
                let hooks = commands(in: configuration["hooks"] as? [String: Any] ?? [:])
                    .filter { $0.contains(" --agent workbuddy ") }
                guard !hooks.isEmpty else { return .unavailable }
                for command in hooks where command.contains("DI_SOCKET_PATH=") {
                    redirected += 1
                    // 只展示两个已知插件名，不把任意市场名、配置路径或环境变量带入界面。
                    if let name = key.split(separator: "@").first,
                       ["xisland-workbuddy-active", "xisland-workbuddy-observer"].contains(String(name)) {
                        variants.insert(String(name))
                    }
                    guard let range = command.range(of: #"(?<!\S)DI_SOCKET_PATH=(/[^\s"']+)"#, options: .regularExpression)
                    else { continue }
                    let target = String(command[range].dropFirst("DI_SOCKET_PATH=".count))
                    let parent = URL(fileURLWithPath: target).standardizedFileURL.deletingLastPathComponent()
                    // 不探查任意命令指向的外部路径，只检查用户自己的本机接收端。
                    guard parent.resolvingSymlinksInPath().path.hasPrefix(home.resolvingSymlinksInPath().path + "/"),
                          target.hasSuffix(".sock") else { continue }
                    var record = stat()
                    if lstat(target, &record) != 0 || record.st_mode & S_IFMT != S_IFSOCK { stale += 1 }
                }
            }
            return .plugin(enabled: ids.count, stale: stale, redirected: redirected,
                           variant: variants.count == 1 ? variants.first : nil)
        } catch { return .unavailable }
    }
}
