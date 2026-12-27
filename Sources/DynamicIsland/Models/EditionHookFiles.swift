import Foundation

/// 同一品牌可同时安装多个发行版。写入和核对必须使用同一次发现得到的文件集合。
struct EditionHookFiles: Sendable {
    enum Format: Sendable { case trae, qoder }

    let format: Format
    let urls: [URL]
    private let cn: Bool
    private let international: Bool
    private(set) var invalidCNDirectory = false
    var hasBothEditions: Bool { cn && international }

    static func trae(home: URL, cn: Bool, international: Bool) -> Self {
        var files: [URL] = []
        if cn { files.append(home.appendingPathComponent(TraeHookConfiguration.relativeConfigPath)) }
        if international { files.append(home.appendingPathComponent(TraeHookConfiguration.internationalConfigPath)) }
        return Self(format: .trae, urls: files, cn: cn, international: international)
    }

    static func qoder(home: URL, cn: Bool, international: Bool, cnDirectory: String?) -> Self {
        var files: [URL] = []
        if international { files.append(home.appendingPathComponent(".qoder/settings.json")) }
        if cn {
            let override = cnDirectory ?? ""
            let directory: URL
            if override.isEmpty {
                directory = home.appendingPathComponent(".qoder-cn")
            } else if override.hasPrefix("/"), !override.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                      URL(fileURLWithPath: override).standardizedFileURL.path != "/" {
                directory = URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
            } else {
                // 无法判定客户端相对目录时，不能把用户配置写到进程的当前目录。
                return Self(format: .qoder, urls: files, cn: cn, international: international, invalidCNDirectory: true)
            }
            let file = directory.appendingPathComponent("settings.json")
            if !files.contains(file) { files.append(file) }
        }
        return Self(format: .qoder, urls: files, cn: cn, international: international)
    }

    func editionName(for url: URL) -> String {
        switch format {
        case .trae: return cn && urls.first == url ? "TRAE CN" : "TRAE Global"
        case .qoder:
            if hasBothEditions && urls.count == 1 && !invalidCNDirectory { return "Qoder CN / Global" }
            return international && urls.first == url ? "Qoder Global" : "Qoder CN"
        }
    }

    var fingerprintSuffix: String {
        // 即便两个发行版共用文件，也不能沿用另一版的接通证据。
        // 保留历史上单装 TRAE CN 或 Qoder 国际版时的指纹。
        if format == .trae ? !international : !cn { return "" }
        let paths = invalidCNDirectory ? "invalid-QODERCN_CONFIG_DIR" : urls.map(\.path).joined(separator: "\n")
        return "\ncn=\(cn),international=\(international)\n" + paths
    }

    func isConfigured(bridgePath: String) -> Bool {
        !invalidCNDirectory && !urls.isEmpty && firstUnconfigured(bridgePath: bridgePath) == nil
    }

    func firstUnconfigured(bridgePath: String) -> URL? {
        urls.first { url in
            guard let config = try? HookConfigurationFile.read(at: url) else { return true }
            switch format {
            case .trae: return !TraeHookConfiguration.isConfigured(in: config, bridgePath: bridgePath)
            case .qoder: return NativeHookProfile.profile(for: .qoder)?.isConfigured(in: config, bridgePath: bridgePath) != true
            }
        }
    }

    enum Operation { case prepare, automatic, repair, remove }

    func update(_ operation: Operation, bridgePath: String) throws {
        guard !invalidCNDirectory || operation == .remove else { return }
        var failure: Error?
        for url in urls {
            try Task.checkCancellation()
            if operation == .repair || operation == .remove,
               !FileManager.default.fileExists(atPath: url.path) { continue }
            do {
                try HookConfigurationFile.update(at: url) { config in
                    if operation != .prepare {
                        let stripped = try removing(from: config)
                        if operation == .remove { return stripped }
                        // 自动准备和后台修复均尊重用户精简的事件，手动重试才补齐。
                        if HookDriftPolicy.shouldPreservePartial(original: config, stripped: stripped) { return config }
                    }
                    switch format {
                    case .trae: return try TraeHookConfiguration.merging(into: config, bridgePath: bridgePath)
                    case .qoder: return try NativeHookProfile.profile(for: .qoder)?.merging(into: config, bridgePath: bridgePath) ?? config
                    }
                }
            } catch {
                // 某一版的 JSON 损坏时，其他发行版仍能独立完成配置。
                if failure == nil { failure = error }
            }
        }
        if let failure { throw failure }
    }

    private func removing(from config: [String: Any]) throws -> [String: Any] {
        switch format {
        case .trae: return try TraeHookConfiguration.removing(from: config)
        case .qoder: return try NativeHookProfile.profile(for: .qoder)?.removing(from: config) ?? config
        }
    }
}
