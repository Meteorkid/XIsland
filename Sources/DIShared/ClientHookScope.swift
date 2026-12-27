import CryptoKit
import Foundation

/// 将同品牌、不同配置目录的回执隔开。只传非默认目录的摘要，不把用户目录路径写入消息。
public struct ClientHookScope: Sendable {
    public static let variables = ["codex": "CODEX_HOME", "claude_code": "CLAUDE_CONFIG_DIR",
                                   "pi": "PI_CODING_AGENT_DIR", "copilot_cli": "COPILOT_HOME"]
    public let directory: URL
    public let identifier: String?
    public let mcpFile: URL?
    public let mcpIdentifier: String?

    public init?(agent: String, home: URL, environment: [String: String]) {
        guard let key = Self.variables[agent] else { return nil }
        let relative: String
        switch agent {
        case "codex": relative = ".codex"
        case "claude_code": relative = ".claude"
        case "pi": relative = ".pi/agent"
        case "copilot_cli": relative = ".copilot"
        default: return nil
        }
        let standard = Self.normalizedDirectory(home.appendingPathComponent(relative, isDirectory: true))
        let raw = environment[key] ?? ""
        if !raw.isEmpty {
            guard raw.hasPrefix("/"), !raw.utf8.contains(0) else { return nil }
            directory = Self.normalizedDirectory(URL(fileURLWithPath: raw, isDirectory: true))
            guard directory.path != "/" else { return nil }
        } else {
            directory = standard
        }
        // 未设置覆盖的旧桥接与默认目录兼容。显式的非默认目录必须匹配。
        func digest(_ value: String) -> String {
            SHA256.hash(data: Data((key + "\n" + value).utf8)).map { String(format: "%02x", $0) }.joined()
        }
        identifier = directory.path == standard.path ? nil : digest(directory.path)
        if agent == "claude_code" {
            // 显式指定 ~/.claude 与未指定时的 hooks 相同，但 .claude.json 所在目录不同。
            let file = (raw.isEmpty ? home : directory).appendingPathComponent(".claude.json")
            mcpFile = file
            mcpIdentifier = raw.isEmpty ? nil : digest(file.path)
        } else if agent == "codex" {
            mcpFile = directory.appendingPathComponent("config.toml")
            mcpIdentifier = identifier
        } else {
            mcpFile = nil
            mcpIdentifier = nil
        }
    }

    /// macOS 对尚不存在的 /private/tmp/… 保留 /private，创建后却可能省略它。
    /// 只规范化已存在的系统目录，避免首次接入前后的同一个配置目录得到不同摘要。
    private static func normalizedDirectory(_ url: URL) -> URL {
        let path = url.standardized
        let parts = path.pathComponents
        guard parts.count >= 3, parts[1] == "private" else { return path }
        let root = URL(fileURLWithPath: "/private", isDirectory: true)
            .appendingPathComponent(parts[2], isDirectory: true).standardizedFileURL
        return parts.dropFirst(3).reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    private static let current: [String: ClientHookScope] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment
        return Dictionary(uniqueKeysWithValues: variables.keys.compactMap { agent in
            ClientHookScope(agent: agent, home: home, environment: env).map { (agent, $0) }
        })
    }()

    public static func stamp(_ message: inout DIMessage) {
        guard let agent = message.agentType, variables[agent] != nil else { return }
        guard let scope = current[agent] else {
            message.clientScopeID = "invalid"
            return
        }
        message.clientScopeID = scope.identifier(for: message.type)
    }

    public static func accepts(_ message: DIMessage, agent: String) -> Bool {
        guard variables[agent] != nil else { return true }
        guard let scope = current[agent] else { return false }
        return scope.accepts(message)
    }

    public func accepts(_ message: DIMessage) -> Bool {
        identifier(for: message.type) == message.clientScopeID
    }

    private func identifier(for type: DIMessageType) -> String? {
        type == .mcpHandshake || type == .approvalGraphRequest ? mcpIdentifier : identifier
    }
}
