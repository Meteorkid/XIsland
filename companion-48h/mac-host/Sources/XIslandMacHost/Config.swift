import Foundation

/// Runtime configuration for the Mac host process.
///
/// Security default: bind loopback only. `--lan` (or an explicit non-loopback
/// `--bind`) exposes the server to the local network and forces a token:
/// one is generated and printed if the operator did not supply `--token`.
struct HostConfig {
    var port: UInt16 = 8765
    var bindAddress: String = "127.0.0.1"
    var token: String? = nil
    var maxWidth: Int = 1440
    var initialFPS: Double = 15
    var jpegQuality: Double = 0.62

    var isLoopback: Bool {
        bindAddress == "127.0.0.1" || bindAddress == "::1" || bindAddress == "localhost"
    }

    static let usage = """
    XIslandMacHost — companion-48h Mac capture / injection host

    Usage:
      XIslandMacHost [options]            start HTTP + WebSocket server
      XIslandMacHost permissions          print permission status, open Settings if missing
      XIslandMacHost windows              list capturable windows as JSON and exit

    Options:
      --port <n>        TCP port (default 8765)
      --bind <addr>     bind address (default 127.0.0.1)
      --lan             bind 0.0.0.0 so a phone PWA on the same Wi-Fi can connect
      --token <value>   shared secret required by clients (auto-generated when non-loopback)
      --max-width <px>  cap captured frame width (default 1440)
      --fps <n>         initial capture frame rate, 2...30 (default 15)
      --quality <0..1>  initial JPEG quality (default 0.62)
      --help            show this help
    """

    enum ParseResult {
        case run(HostConfig)
        case permissions
        case windows
        case help
        case error(String)
    }

    static func parse(_ args: [String]) -> ParseResult {
        var config = HostConfig()
        var i = 0
        while i < args.count {
            let arg = args[i]
            func nextValue() -> String? {
                guard i + 1 < args.count else { return nil }
                i += 1
                return args[i]
            }
            switch arg {
            case "--help", "-h":
                return .help
            case "permissions":
                return .permissions
            case "windows":
                return .windows
            case "--lan":
                config.bindAddress = "0.0.0.0"
            case "--port":
                guard let v = nextValue(), let n = UInt16(v), n > 0 else {
                    return .error("--port needs a number in 1...65535")
                }
                config.port = n
            case "--bind":
                guard let v = nextValue() else { return .error("--bind needs an address") }
                config.bindAddress = v
            case "--token":
                guard let v = nextValue(), !v.isEmpty else { return .error("--token needs a value") }
                config.token = v
            case "--max-width":
                guard let v = nextValue(), let n = Int(v), n >= 320 else {
                    return .error("--max-width needs a number >= 320")
                }
                config.maxWidth = n
            case "--fps":
                guard let v = nextValue(), let n = Double(v) else { return .error("--fps needs a number") }
                config.initialFPS = min(30, max(2, n))
            case "--quality":
                guard let v = nextValue(), let n = Double(v) else { return .error("--quality needs a number") }
                config.jpegQuality = min(0.9, max(0.2, n))
            default:
                return .error("unknown argument: \(arg)")
            }
            i += 1
        }
        if !config.isLoopback && config.token == nil {
            config.token = HostConfig.generateToken()
        }
        return .run(config)
    }

    static func generateToken() -> String {
        // 24 hex chars from the system RNG; printed once at startup for pairing.
        var rng = SystemRandomNumberGenerator()
        return (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &rng)) }.joined()
    }

    /// Constant-time-ish comparison so token checks do not leak prefix length.
    func accepts(token candidate: String?) -> Bool {
        guard let expected = token else { return true } // loopback, no token configured
        guard let candidate = candidate, candidate.count == expected.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(expected.utf8, candidate.utf8) { diff |= a ^ b }
        return diff == 0
    }
}

// MARK: - Wire protocol DTOs (contract with the PWA; see README "Protocol")

struct WindowInfo: Codable, Equatable {
    var id: UInt32
    var title: String
    var appName: String
    var bundleID: String?
    var pid: Int32
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var isOnScreen: Bool
}

struct PermissionStatus: Codable, Equatable {
    var screenRecording: Bool
    var accessibility: Bool
}

/// Client -> server control message (WebSocket text frame, JSON).
/// Unknown fields are ignored so the PWA can evolve independently.
struct ClientMessage: Decodable {
    var type: String
    var windowID: UInt32?
    var maxWidth: Int?
    var fps: Double?
    var text: String?
    var submit: Bool?
    var mode: String?       // "paste" (default) | "type"
    var pid: Int32?
    var seq: UInt64?
    var ts: Double?
}

enum JSONWire {
    static func encode<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(value)
    }

    static func encodeObject(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func decodeClientMessage(_ data: Data) -> ClientMessage? {
        try? JSONDecoder().decode(ClientMessage.self, from: data)
    }
}
