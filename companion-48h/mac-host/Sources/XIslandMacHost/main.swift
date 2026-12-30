import AppKit
import Darwin
import Foundation

// Entry point. Top-level code (no @main) so the executable target stays a
// plain SwiftPM command-line tool; package it into a .app bundle when a
// stable TCC identity is needed (see Packaging/ + README).

func printLine(_ line: String = "") {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func runPermissionsCommand() -> Int32 {
    var status = Permissions.status()
    printLine("XIslandMacHost permission status:")
    for line in Permissions.guidanceLines(status) { printLine(line) }
    if !status.screenRecording {
        printLine("Requesting Screen Recording (system prompt may appear)…")
        Permissions.requestScreenRecording()
        Permissions.openSettings(.screenRecording)
    }
    if !status.accessibility {
        printLine("Requesting Accessibility (system prompt may appear)…")
        Permissions.requestAccessibility()
        Permissions.openSettings(.accessibility)
    }
    status = Permissions.status()
    printLine("After granting Screen Recording, relaunch the host — macOS applies it per process.")
    return (status.screenRecording && status.accessibility) ? 0 : 2
}

func runWindowsCommand() -> Int32 {
    let semaphore = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0
    Task {
        do {
            let windows = try await WindowCatalog.listWindows()
            let objects = windows.map { window -> [String: Any] in
                var object: [String: Any] = [
                    "id": Int(window.id), "title": window.title,
                    "appName": window.appName, "pid": Int(window.pid),
                    "width": window.width, "height": window.height,
                ]
                if let bundleID = window.bundleID { object["bundleID"] = bundleID }
                return object
            }
            if let data = JSONWire.encodeObject(["windows": objects]),
               let text = String(data: data, encoding: .utf8) {
                printLine(text)
            }
        } catch {
            FileHandle.standardError.write(Data("windows failed: \(error)\n".utf8))
            exitCode = 2
        }
        semaphore.signal()
    }
    semaphore.wait()
    return exitCode
}

/// Approval verification keys, in priority order:
///   1. Pairing-derived (production): HS256 key = SHA-256(pairing QR
///      token) raw bytes, token from --pairing-token or
///      XISLAND_PAIRING_TOKEN; Ed25519 device public key fetched from
///      pairing status (--pairing-id) / welcome at runtime.
///   2. Env-provisioned static keys (dev / fallback), never printed:
///      XISLAND_APPROVAL_HMAC_KEY   HS256 secret; raw UTF-8, or prefixed
///                                  "hex:" / "base64url:" for binary keys
///      XISLAND_APPROVAL_KID        kid for it (default "default")
///      XISLAND_APPROVAL_ED25519_PUBLIC_KEY  base64url raw 32-byte key
///      XISLAND_APPROVAL_ED25519_KID         kid for it (default: HS256 kid)
/// No key at all means approval decisions are rejected as
/// unverifiable, never executed.
func staticApprovalKeysFromEnvironment() -> StaticApprovalKeyProvider? {
    let env = ProcessInfo.processInfo.environment
    var keys: [String: ApprovalKey] = [:]
    let kid = env["XISLAND_APPROVAL_KID"] ?? "default"
    if let raw = env["XISLAND_APPROVAL_HMAC_KEY"], !raw.isEmpty {
        let secret: Data?
        if raw.hasPrefix("hex:") {
            secret = Data(hexString: String(raw.dropFirst(4)))
        } else if raw.hasPrefix("base64url:") {
            secret = ApprovalDecisionVerifier.base64URLDecode(String(raw.dropFirst(10)))
        } else {
            secret = Data(raw.utf8)
        }
        if let secret = secret, !secret.isEmpty {
            keys[kid] = .hmac(secret)
        } else {
            FileHandle.standardError.write(Data(
                "warning: XISLAND_APPROVAL_HMAC_KEY is not decodable; ignoring\n".utf8))
        }
    }
    if let raw = env["XISLAND_APPROVAL_ED25519_PUBLIC_KEY"], !raw.isEmpty,
       let publicKey = ApprovalDecisionVerifier.base64URLDecode(raw),
       publicKey.count == 32 {
        keys[env["XISLAND_APPROVAL_ED25519_KID"] ?? kid] = .ed25519(publicKey)
    }
    guard !keys.isEmpty else { return nil }
    return StaticApprovalKeyProvider(keysByKid: keys)
}

extension Data {
    init?(hexString: String) {
        let hex = hexString.trimmingCharacters(in: .whitespaces)
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}

struct LocalIPv4Address {
    let interface: String
    let address: String
}

/// Non-loopback IPv4 addresses so `--lan` prints real URLs the phone can open.
func localIPv4Addresses() -> [LocalIPv4Address] {
    var result: [LocalIPv4Address] = []
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
    defer { freeifaddrs(ifaddr) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let current = cursor {
        defer { cursor = current.pointee.ifa_next }
        let flags = current.pointee.ifa_flags
        guard (flags & UInt32(IFF_UP)) != 0,
              (flags & UInt32(IFF_LOOPBACK)) == 0,
              let addr = current.pointee.ifa_addr,
              addr.pointee.sa_family == UInt8(AF_INET) else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                          &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
        let ip = String(cString: host)
        if ip.hasPrefix("169.254.") { continue } // link-local is not useful for pairing
        let name = String(cString: current.pointee.ifa_name)
        result.append(LocalIPv4Address(interface: name, address: ip))
    }
    return result
}

func runServer(config initial: HostConfig) -> Int32 {
    var config = initial
    if let pwaDirectory = config.pwaDirectory {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: pwaDirectory,
                                                    isDirectory: &isDirectory)
        guard exists, isDirectory.boolValue else {
            FileHandle.standardError.write(Data(
                "error: --pwa-dir is not a directory: \(pwaDirectory)\n".utf8))
            return 64
        }
    }
    // SkyLight/CoreGraphics requires an initialized NSApplication in a CLI
    // process; otherwise SCContentFilter(desktopIndependentWindow:) aborts
    // with CGS_REQUIRE_INIT ("did_initialize") on first capture.
    let application = NSApplication.shared
    let sharingRequested = config.chooseDisplay || config.sharedDisplayID != nil
    application.setActivationPolicy(sharingRequested ? .accessory : .prohibited)
    if config.chooseDisplay { config.sharedDisplayID = DisplaySharing.choose() }
    if let id = config.sharedDisplayID, DisplaySharing.screen(id) == nil {
        FileHandle.standardError.write(Data("Selected display unavailable.\n".utf8))
        return 64
    }

    let status = Permissions.status()
    printLine("XIslandMacHost — companion Mac host")
    for line in Permissions.guidanceLines(status) { printLine(line) }
    if !status.screenRecording {
        // Prompt once at startup so first-run setup is one click, but keep
        // serving: /health and the PWA can explain what is missing.
        Permissions.requestScreenRecording()
    }
    if !status.accessibility {
        Permissions.requestAccessibility(prompt: false)
    }

    let core = HostCore(config: config)
    // Agent-session receipt sink: one JSON line per terminal receipt on
    // stdout (and XISLAND_APPROVAL_RECEIPTS file when set), so a local
    // agent wrapper can tail/poll the outcome without a server.
    core.onApprovalReceipt = { request in
        var object = request.wireObject()
        object["type"] = "approval-receipt"
        guard let data = JSONWire.encodeObject(object),
              let line = String(data: data, encoding: .utf8) else { return }
        printLine(line)
        if let path = ProcessInfo.processInfo.environment["XISLAND_APPROVAL_RECEIPTS"],
           !path.isEmpty {
            let handle = FileHandle(forWritingAtPath: path)
                ?? { FileManager.default.createFile(
                        atPath: path, contents: nil,
                        attributes: [.posixPermissions: 0o600])
                     return FileHandle(forWritingAtPath: path) }()
            handle?.seekToEndOfFile()
            handle?.write(Data((line + "\n").utf8))
            try? handle?.close()
        }
    }
    let server = HTTPServer(core: core)
    do {
        try server.start()
    } catch {
        FileHandle.standardError.write(Data("failed to start server: \(error)\n".utf8))
        return 1
    }

    let tokenSuffix = config.token.map { "?token=\($0)" } ?? ""
    if let token = config.token {
        printLine("Pairing token: \(token)")
    }
    let pageLabel = config.pwaDirectory != nil ? "PWA (same-origin)" : "Smoke test page"
    if config.isLoopback {
        printLine("\(pageLabel): http://127.0.0.1:\(config.port)/\(tokenSuffix)")
    } else {
        let addresses = localIPv4Addresses()
        if addresses.isEmpty {
            printLine("\(pageLabel): http://<this-Mac-LAN-IP>:\(config.port)/\(tokenSuffix)")
        } else {
            for entry in addresses {
                printLine("\(pageLabel) (\(entry.interface)): http://\(entry.address):\(config.port)/\(tokenSuffix)")
            }
        }
    }

    // Signaling bridge: retained for the process lifetime. The host
    // token is never printed; room id and service host are enough to
    // correlate logs.
    var signalingClient: SignalingClient?
    if config.signalingEnabled {
        let pairingToken = config.pairingToken
            ?? ProcessInfo.processInfo.environment["XISLAND_PAIRING_TOKEN"]
        let pairingKeys = PairingApprovalKeyProvider(pairingToken: pairingToken)
        var providers: [ApprovalKeyProvider] = [pairingKeys]
        if let staticKeys = staticApprovalKeysFromEnvironment() {
            providers.append(staticKeys)
        }
        if !pairingKeys.hasHS256Key && providers.count == 1
            && config.pairingID == nil {
            printLine("Approval decisions: no pairing token / pairing id / "
                      + "env key configured; decisions will be rejected")
        }
        let verifier = ApprovalDecisionVerifier(
            keyProvider: CompositeApprovalKeyProvider(providers: providers))
        let client = SignalingClient(config: config, core: core,
                                     approvalVerifier: verifier,
                                     pairingKeyProvider: pairingKeys)
        client.start()
        signalingClient = client
        printLine("Signaling bridge: joining room \(config.roomID ?? "?")")
        printLine(WebRTCGate.isEnabled
            ? "WebRTC media: enabled (direct only; frame-chunk fallback stays)"
            : "WebRTC media: off (frame-chunk only; build + launch with XISLAND_WEBRTC=1 to enable)")
    }
    _ = signalingClient // retained until RunLoop exits
    if !config.isLoopback {
        printLine("LAN mode: plain HTTP, token-gated. Do NOT port-forward to the internet.")
    }
    printLine("Press Ctrl+C to stop.")

    // Keep the process alive; NWListener/SCStream callbacks run on their
    // own queues, AppKit pasteboard work hops to its injector queue.
    if let id = config.sharedDisplayID {
        let sharing = DisplaySharing(core: core, displayID: id)
        withExtendedLifetime(sharing) { application.run() }
    } else {
        RunLoop.main.run()
    }
    return 0
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch HostConfig.parse(arguments) {
case .help:
    printLine(HostConfig.usage)
    exit(0)
case .error(let message):
    FileHandle.standardError.write(Data("error: \(message)\n\n\(HostConfig.usage)\n".utf8))
    exit(64)
case .permissions:
    exit(runPermissionsCommand())
case .windows:
    exit(runWindowsCommand())
case .run(let config):
    exit(runServer(config: config))
}
