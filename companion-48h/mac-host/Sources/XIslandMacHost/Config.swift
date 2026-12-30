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
    /// 只在本次 Mac Host 进程内有效。手机不能决定共享哪块屏幕。
    var sharedDisplayID: UInt32?
    var chooseDisplay = false
    var initialFPS: Double = 15
    var jpegQuality: Double = 0.62
    /// Signaling bridge (bridge-protocol-v2 §四). All three must be set
    /// together: base URL of the signaling service, pairing room id, and
    /// the host token issued when the pairing was created.
    var signalingURL: String? = nil
    var roomID: String? = nil
    var hostToken: String? = nil
    /// Pairing id, used to fetch pairing status (device public key +
    /// fingerprint) for approval verification. Optional but recommended.
    var pairingID: String? = nil
    /// One-time pairing QR token the host created. Only used to derive
    /// the HS256 approval key (SHA-256 raw bytes); never printed or sent.
    /// Prefer the XISLAND_PAIRING_TOKEN env var over argv in production.
    var pairingToken: String? = nil
    /// Directory holding the built PWA; when set, HTTPServer serves it
    /// same-origin at / (bridge-protocol-v2 §五) instead of the smoke page.
    var pwaDirectory: String? = nil
    /// Operator scope cap for the room guest (protocol v2.1), from
    /// --guest-scopes. Intersects with the signaling grant when both
    /// are known; on its own it is the explicit opt-in that restores
    /// scopes against a pre-v2.1 signaling server (which otherwise
    /// downgrades the guest to view-only).
    var guestScopeCap: GuestScopes? = nil

    var signalingEnabled: Bool {
        signalingURL != nil && roomID != nil && hostToken != nil
    }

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
      --share-display <ask|id>
                        opt in to one display for this process (default: windows only)
                        ask opens a Mac picker. Sharing includes other windows and notifications.
      --max-width <px>  cap captured frame width (default 1440)
      --fps <n>         initial capture frame rate, 2...30 (default 15)
      --quality <0..1>  initial JPEG quality (default 0.62)
      --signaling <url> signaling service base URL, ws/wss/http/https
                        (requires --room and --host-token)
      --room <id>       pairing room id from the signaling service
      --host-token <t>  host token for the room (never printed back)
      --pairing-id <id> pairing id; enables fetching the device public
                        key for Ed25519 approval verification
      --pairing-token <t> pairing QR token; derives the HS256 approval
                        key (or set XISLAND_PAIRING_TOKEN instead)
      --guest-scopes <list>
                        cap room-guest scopes, comma list of
                        view,approve,inject (protocol v2.1). Intersects
                        with the signaling grant; without a grant from
                        the server the guest is view-only unless this
                        flag explicitly restores more
      --pwa-dir <path>  serve the PWA in this directory same-origin at /
      --help            show this help

    Environment:
      XISLAND_WEBRTC=1  enable the WebRTC media track (video + DataChannel
                        to the PWA, signaling over the room). Requires a
                        binary built with XISLAND_WEBRTC=1 swift build;
                        default off in both places, frame-chunk fallback
                        always remains. No TURN relay is provisioned.
      XISLAND_WEBRTC_ICE_SERVERS
                        comma-separated stun:/turn:/turns: URLs, or
                        "none" for host candidates only (same LAN).
                        Default: one public STUN server.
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
            case "--share-display":
                guard config.sharedDisplayID == nil, !config.chooseDisplay, let value = nextValue() else {
                    return .error("--share-display needs a single display ID or ask")
                }
                if value == "ask" {
                    config.chooseDisplay = true
                } else if let id = UInt32(value), id > 0 {
                    config.sharedDisplayID = id
                } else {
                    return .error("--share-display needs a positive display ID or ask")
                }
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
            case "--signaling":
                guard let v = nextValue(), !v.isEmpty else { return .error("--signaling needs a URL") }
                config.signalingURL = v
            case "--room":
                guard let v = nextValue(), !v.isEmpty else { return .error("--room needs a room id") }
                config.roomID = v
            case "--host-token":
                guard let v = nextValue(), !v.isEmpty else { return .error("--host-token needs a value") }
                config.hostToken = v
            case "--pairing-id":
                guard let v = nextValue(), !v.isEmpty else { return .error("--pairing-id needs a value") }
                config.pairingID = v
            case "--pairing-token":
                guard let v = nextValue(), !v.isEmpty else { return .error("--pairing-token needs a value") }
                config.pairingToken = v
            case "--guest-scopes":
                guard let v = nextValue(), let scopes = GuestScopes.parse(flag: v) else {
                    return .error("--guest-scopes needs a comma list of view,approve,inject")
                }
                config.guestScopeCap = scopes
            case "--pwa-dir":
                guard let v = nextValue(), !v.isEmpty else { return .error("--pwa-dir needs a path") }
                config.pwaDirectory = (v as NSString).expandingTildeInPath
            default:
                return .error("unknown argument: \(arg)")
            }
            i += 1
        }
        let signalingParts = [config.signalingURL, config.roomID, config.hostToken]
            .filter { $0 != nil }.count
        if signalingParts != 0 && signalingParts != 3 {
            return .error("--signaling, --room and --host-token must be given together")
        }
        if signalingParts == 0 && (config.pairingID != nil || config.pairingToken != nil) {
            return .error("--pairing-id/--pairing-token require --signaling, --room and --host-token")
        }
        if let raw = config.signalingURL {
            guard let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  ["ws", "wss", "http", "https"].contains(scheme),
                  url.host != nil else {
                return .error("--signaling must be a ws/wss/http/https URL with a host")
            }
        }
        if (!config.isLoopback || config.sharedDisplayID != nil || config.chooseDisplay) && config.token == nil {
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

enum CaptureSource: Equatable {
    case window(UInt32)
    case display(UInt32)

    var windowID: UInt32 {
        if case .window(let id) = self { return id }
        return 0  // 仅供帧头兼容，不能作为 startCapture 的窗口编号
    }
    var displayID: UInt32? {
        if case .display(let id) = self { return id }
        return nil
    }
}

extension HostConfig {
    func captureSource(for message: ClientMessage) -> CaptureSource? {
        if let id = message.displayID {
            guard id > 0, id == sharedDisplayID, message.confirmDisplay == true,
                  message.windowID == nil else { return nil }
            return .display(id)
        }
        guard let id = message.windowID, id > 0, message.confirmDisplay != true else { return nil }
        return .window(id)
    }
}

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
    // Bridge protocol v2 envelope fields (all optional: legacy
    // {type:"listWindows"} messages keep decoding unchanged).
    var v: Int?
    var kind: String?
    var id: String?
    var sessionId: String?
    var windowID: UInt32?
    var displayID: UInt32?
    var confirmDisplay: Bool?
    var maxWidth: Int?
    var fps: Double?
    var text: String?
    var submit: Bool?
    var mode: String?       // "paste" (default) | "type"
    var pid: Int32?
    var seq: UInt64?
    var ts: Double?
    // Protocol v2.2 fields (all optional, additive): attachment upload,
    // task follow, device management. Legacy messages decode unchanged.
    var attachmentId: String?
    var name: String?
    var mime: String?
    var totalBytes: Int?
    var count: Int?
    var index: Int?
    var data: String?       // base64 attachment chunk
    var sha256: String?
    var delivery: String?   // attachment: "paste" | "path"
    var caption: String?
    var title: String?      // follow-task display title
    var categories: [String]?
    var muted: Bool?
    var mutedCategories: [String]?
    var pairingId: String?  // revokeDevice target
    // Key / pointer injection (control/injectKey, control/pointer).
    // The pointer action rides in payload.kind on the wire, which
    // collides with the envelope kind; decodeControlMessage lifts it
    // to pointerKind before merging (see below).
    var key: String?        // injectKey key name / single character
    var modifiers: [String]? // injectKey: command|option|control|shift
    var pointerKind: String? // pointer: move|click|scroll
    var button: String?     // pointer click: left|right
    var dx: Double?         // pointer move/scroll relative delta
    var dy: Double?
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

    /// Decode a control message in either shape:
    ///   legacy  {"type":"startCapture","windowID":42}
    ///   v2      {"v":2,"type":"control","kind":"startCapture",
    ///            "id":"…","sessionId":"…","payload":{"windowID":42}}
    ///   v2 ack  {"v":2,"type":"ack","kind":"frame","seq":42} (seq may also
    ///            live in payload)
    /// Payload fields are merged under top-level fields (top level wins),
    /// and a v2 control kind becomes the message type HostCore switches on.
    static func decodeControlMessage(_ data: Data) -> ClientMessage? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return decodeClientMessage(data) }
        var merged: [String: Any] = [:]
        if let payload = object["payload"] as? [String: Any] {
            for (key, value) in payload { merged[key] = value }
        }
        for (key, value) in object where key != "payload" { merged[key] = value }
        // Pointer collision: the envelope kind is "pointer" while the
        // action is payload.kind ("move"|"click"|"scroll"), and the
        // merge above lets the envelope kind win. Lift the action to
        // pointerKind first. Shapes covered: v2 control envelope,
        // the signaling bridge's flattened form (type already
        // "pointer", kind already the action), legacy
        // {type:"pointer",kind:"move",…}, and payload.action /
        // payload.pointerKind spellings. An explicit pointerKind
        // anywhere wins over the lifted kind.
        let payloadObject = object["payload"] as? [String: Any]
        let isPointer = (object["kind"] as? String) == "pointer"
            || (object["type"] as? String) == "pointer"
        if isPointer, merged["pointerKind"] == nil {
            let action = (payloadObject?["kind"] as? String)
                ?? (payloadObject?["action"] as? String)
                ?? (object["action"] as? String)
                ?? ((object["kind"] as? String) != "pointer"
                    ? object["kind"] as? String : nil)
            if let action = action, action != "pointer" {
                merged["pointerKind"] = action
            }
        }
        if (merged["type"] as? String) == "control",
           let kind = merged["kind"] as? String, !kind.isEmpty {
            merged["type"] = kind
        }
        guard let normalized = encodeObject(merged) else { return nil }
        return decodeClientMessage(normalized)
    }
}
