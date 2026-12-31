import AppKit
import ApplicationServices
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import Darwin
import Foundation
import Observation
import Security

/// 可用于手机扫码配对的本机网络接口候选。
struct CompanionNetworkInterface: Identifiable, Equatable, Sendable {
    let name: String
    let ip: String
    let kind: Kind

    enum Kind: Int, Equatable, Sendable {
        case primaryEthernet = 0   // en0 / en1
        case secondaryEthernet = 1 // 其他物理网卡（如 USB 网卡 en7）
        case tailscale = 2         // utun 100.64.0.0/10
        case other = 3
    }

    var id: String { "\(name):\(ip)" }

    var label: String {
        switch kind {
        case .primaryEthernet: return "\(name) · 局域网 (\(ip))"
        case .secondaryEthernet: return "\(name) · 以太网 (\(ip))"
        case .tailscale: return "\(name) · Tailscale (\(ip))"
        case .other: return "\(name) (\(ip))"
        }
    }
}

/// 已配对设备脱敏视图（来自 signaling `/v1/devices`，不包含令牌或公钥）。
struct CompanionPairedDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let fingerprintShort: String
    let guestScopes: [String]
    let status: String
    let isCurrent: Bool
    let lastSeenAt: String?

    var isActive: Bool {
        status == "redeemed" || status == "active"
    }

    var displayName: String {
        name.isEmpty ? "手机设备" : name
    }

    var scopeSummary: String {
        let map = ["view": "查看", "approve": "审批", "inject": "输入"]
        let labels = guestScopes.compactMap { map[$0] }
        return labels.isEmpty ? "查看" : labels.joined(separator: " / ")
    }
}

/// 桌面端扫码配对纯逻辑工具（可单测、无副作用、零第三方依赖）。
enum CompanionPairingBuilder {
    static let rootOverrideDefaultsKey = "companionSourceRootPath"
    static let allowApproveDefaultsKey = "companionHostAllowApprove"
    static let allowInputDefaultsKey = "companionHostAllowInput"
    static let selectedInterfaceDefaultsKey = "companionSelectedInterfaceName"
    static let defaultHostPort: UInt16 = 48765
    static let defaultSignalingPort: UInt16 = 48720
    static let pairingTTLMs = 900_000 // 15 分钟

    private static let ignoredInterfacePrefixes = [
        "lo", "bridge", "vmnet", "awdl", "llw", "anpi", "gif", "stf", "p2p", "ipsec", "ap",
    ]

    static func guestScopes(allowApprove: Bool, allowInput: Bool) -> [String] {
        var scopes = ["view"]
        if allowApprove { scopes.append("approve") }
        if allowInput { scopes.append("inject") }
        return scopes
    }

    /// 构造与 companion-48h/pwa/app.js `parsePairingText` 完全一致的一次性配对链接。
    static func pairingURL(
        lanIP: String,
        hostPort: UInt16,
        roomId: String,
        pairingId: String,
        token: String,
        signalingPort: UInt16
    ) -> URL? {
        guard !lanIP.isEmpty, !roomId.isEmpty, !pairingId.isEmpty, !token.isEmpty else { return nil }
        let server = "http://\(lanIP):\(signalingPort)"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encServer = server.addingPercentEncoding(withAllowedCharacters: allowed),
              let encRoom = roomId.addingPercentEncoding(withAllowedCharacters: allowed),
              let encPairing = pairingId.addingPercentEncoding(withAllowedCharacters: allowed),
              let encToken = token.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        return URL(string: "http://\(lanIP):\(hostPort)/#room=\(encRoom)&pairingId=\(encPairing)&token=\(encToken)&server=\(encServer)")
    }

    /// 用系统 CoreImage 生成高清无插值二维码，不引入任何第三方库。
    static func qrCodeImage(from text: String, scale: CGFloat = 8) -> NSImage? {
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }

    /// RFC 2544 / 代理 TUN Fake-IP 保留段（198.18.0.0/15），绝不能用于局域网扫码。
    static func isFakeIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 198 && (parts[1] == 18 || parts[1] == 19)
    }

    /// Tailscale / CGNAT 地址段（100.64.0.0/10）。
    static func isTailscaleIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// 过滤回环、链路本地、Fake-IP 与常见虚拟网桥，并按连接可靠性排序。
    static func rankAndFilterInterfaces(_ raw: [(name: String, ip: String)]) -> [CompanionNetworkInterface] {
        var result: [CompanionNetworkInterface] = []
        var seen = Set<String>()
        for entry in raw {
            let name = entry.name
            let ip = entry.ip
            guard !name.isEmpty, !ip.isEmpty else { continue }
            guard !ip.hasPrefix("127."), !ip.hasPrefix("169.254."), !isFakeIPv4(ip) else { continue }
            if ignoredInterfacePrefixes.contains(where: { name.hasPrefix($0) }) { continue }
            if name.hasPrefix("utun") && !isTailscaleIPv4(ip) { continue }

            let kind: CompanionNetworkInterface.Kind
            if name == "en0" || name == "en1" {
                kind = .primaryEthernet
            } else if name.hasPrefix("en") {
                kind = .secondaryEthernet
            } else if name.hasPrefix("utun") && isTailscaleIPv4(ip) {
                kind = .tailscale
            } else {
                kind = .other
            }

            let key = "\(name):\(ip)"
            guard seen.insert(key).inserted else { continue }
            result.append(CompanionNetworkInterface(name: name, ip: ip, kind: kind))
        }
        return result.sorted { lhs, rhs in
            if lhs.kind.rawValue != rhs.kind.rawValue { return lhs.kind.rawValue < rhs.kind.rawValue }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 枚举当前 Mac 上可用于扫码配对的全部活跃 IPv4 接口。
    static func detectLANInterfaces() -> [CompanionNetworkInterface] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var raw: [(name: String, ip: String)] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let iface = current.pointee
            defer { ptr = iface.ifa_next }
            guard let addr = iface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(iface.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: iface.ifa_name)
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            raw.append((name: name, ip: String(cString: buffer)))
        }
        return rankAndFilterInterfaces(raw)
    }

    /// 读取优先级最高的局域网 IPv4（en0 > en1 > 其他物理 en* > Tailscale）。
    static func detectLANIPv4() -> String? {
        detectLANInterfaces().first?.ip
    }

    /// 优先尝试默认端口；被占用时回退系统分配的空闲端口。
    static func availablePort(preferred: UInt16) -> UInt16? {
        if let bound = tryBindPort(preferred) { return bound }
        return tryBindPort(0)
    }

    private static func tryBindPort(_ port: UInt16) -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var out = sockaddr_in()
        var outLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &out) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &outLen)
            }
        }
        guard nameResult == 0 else { return nil }
        return UInt16(bigEndian: out.sin_port)
    }

    /// 比较形如 `v22.18.0` / `20.11.1` 的语义版本号，供 nvm 多版本倒序选择。
    static func compareSemver(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let parse: (String) -> [Int] = { raw in
            raw.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .split(separator: ".")
                .compactMap { Int($0) }
        }
        let a = parse(lhs)
        let b = parse(rhs)
        let count = max(a.count, b.count)
        for idx in 0..<count {
            let av = idx < a.count ? a[idx] : 0
            let bv = idx < b.count ? b[idx] : 0
            if av != bv { return av < bv ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// 探测 Node.js 可执行文件，覆盖 Homebrew、系统路径、PATH 及 nvm/fnm/volta/mise/asdf/nodenv。
    static func resolveNodeExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        systemCandidates: [String] = ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
    ) -> URL? {
        let fm = FileManager.default
        let home = homeDirectory.path
        var candidates = systemCandidates
        if let path = environment["PATH"] {
            for dir in path.split(separator: ":") {
                candidates.append(String(dir) + "/node")
            }
        }
        candidates.append(contentsOf: [
            "\(home)/.volta/bin/node",
            "\(home)/.local/share/mise/shims/node",
            "\(home)/.asdf/shims/node",
            "\(home)/.nodenv/shims/node",
            "\(home)/.fnm/aliases/default/bin/node",
            "\(home)/Library/Application Support/fnm/aliases/default/bin/node",
        ])

        let nvmVersionsURL = homeDirectory.appendingPathComponent(".nvm/versions/node")
        if let entries = try? fm.contentsOfDirectory(atPath: nvmVersionsURL.path) {
            let sorted = entries.sorted { compareSemver($0, $1) == .orderedDescending }
            for version in sorted {
                candidates.append(nvmVersionsURL.appendingPathComponent("\(version)/bin/node").path)
            }
        }

        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    /// 定位 companion-48h 根目录：用户指定路径 → 应用资源目录 → 从 bundle/cwd 向上查找。
    static func locateCompanionRoot(
        overridePath: String? = nil,
        bundleURL: URL = Bundle.main.bundleURL,
        resourceURL: URL? = Bundle.main.resourceURL,
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) -> URL? {
        let fm = FileManager.default
        func isValidRoot(_ dir: URL) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent("signaling/server.mjs").path)
                && fm.fileExists(atPath: dir.appendingPathComponent("pwa/index.html").path)
        }
        if let overridePath, !overridePath.isEmpty {
            let url = URL(fileURLWithPath: overridePath)
            if isValidRoot(url) { return url }
        }
        if let bundled = resourceURL?.appendingPathComponent("companion-48h"), isValidRoot(bundled) {
            return bundled
        }
        for start in [bundleURL, currentDirectoryURL] {
            var cursor = start.standardizedFileURL
            for _ in 0..<6 {
                let candidate = cursor.appendingPathComponent("companion-48h")
                if isValidRoot(candidate) { return candidate }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
        }
        return nil
    }

    static func locateMacHostExecutable(companionRoot: URL, bundleURL: URL = Bundle.main.bundleURL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            bundleURL.appendingPathComponent("Contents/Helpers/XIslandMacHost.app/Contents/MacOS/XIslandMacHost"),
            companionRoot.appendingPathComponent("mac-host/.build/release/XIslandMacHost"),
            companionRoot.appendingPathComponent("mac-host/.build/debug/XIslandMacHost"),
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    /// 脱敏解析 `/v1/devices` 响应，仅保留展示与撤销所需的非敏感字段。
    static func parsePairedDevices(data: Data) -> [CompanionPairedDevice]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["devices"] as? [[String: Any]] else {
            return nil
        }
        return list.compactMap { item in
            guard let id = item["pairingId"] as? String, !id.isEmpty,
                  let status = item["status"] as? String else {
                return nil
            }
            let scopes = (item["guestScopes"] as? [String]) ?? ["view"]
            return CompanionPairedDevice(
                id: id,
                name: (item["name"] as? String) ?? "",
                fingerprintShort: (item["fingerprintShort"] as? String) ?? "",
                guestScopes: scopes,
                status: status,
                isCurrent: (item["isCurrent"] as? Bool) ?? false,
                lastSeenAt: item["lastSeenAt"] as? String
            )
        }
    }

    /// 解析 `/v1/pairings/:id` 当前配对状态。
    static func parsePairingStatus(data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = json["status"] as? String, !status.isEmpty else {
            return nil
        }
        return status
    }

    static func randomHex(bytes count: Int = 24) -> String? {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// 桌面端「设置 → 手机查看端（扫码配对）」管理器。
///
/// 设计约束：
/// - **默认关闭**，不随应用启动监听任何端口；仅用户在设置页明确点击开启时启动。
/// - 令牌与配对链接仅驻留内存，不落盘、不打印日志。
/// - 通过双代次计数守护信令与主机子进程；意外退出时自动回收并提示重试。
/// - 退出应用或停止服务时主动回收子进程并清理 CompanionApprovalAdapter 内存配置。
@MainActor
@Observable
final class CompanionHostManager {
    static let shared = CompanionHostManager()

    enum State: Equatable {
        case stopped
        case starting(String)
        case ready
        case failed(String)
    }

    private(set) var state: State = .stopped
    private(set) var qrImage: NSImage?
    private(set) var pairingURLString: String?
    private(set) var qrPayloadText: String?
    private(set) var expiresAt: Date?
    private(set) var lanIP: String?
    private(set) var hostPort: UInt16?
    private(set) var signalingPort: UInt16?
    private(set) var screenRecordingGranted = false
    private(set) var accessibilityGranted = false
    private(set) var needsRootSelection = false
    private(set) var remainingSeconds = 0
    private(set) var availableInterfaces: [CompanionNetworkInterface] = []
    private(set) var selectedInterfaceName: String = ""
    private(set) var pairedDevices: [CompanionPairedDevice] = []
    private(set) var currentPairingStatus: String = "pending"

    var connectedDeviceCount: Int {
        pairedDevices.filter(\.isActive).count
    }

    var allowApprove: Bool {
        didSet {
            AppPreferences.defaults.set(allowApprove, forKey: CompanionPairingBuilder.allowApproveDefaultsKey)
            if state == .ready { refreshPairing() }
        }
    }
    var allowInput: Bool {
        didSet {
            AppPreferences.defaults.set(allowInput, forKey: CompanionPairingBuilder.allowInputDefaultsKey)
            if state == .ready { refreshPairing() }
        }
    }

    private var signalingProcess: Process?
    private var hostProcess: Process?
    private var hostPublicKeyBase64: String?
    private var hostAPIToken: String?
    private var currentPairingId: String?
    private var currentHostToken: String?
    private var currentCompanionRoot: URL?
    private var countdownTimer: Timer?
    private var statusPollTimer: Timer?
    private var startupTask: Task<Void, Never>?
    private var signalingGeneration: UInt64 = 0
    private var hostGeneration: UInt64 = 0

    private init() {
        let defaults = AppPreferences.defaults
        defaults.register(defaults: [
            CompanionPairingBuilder.allowApproveDefaultsKey: false,
            CompanionPairingBuilder.allowInputDefaultsKey: false,
            CompanionPairingBuilder.selectedInterfaceDefaultsKey: "",
        ])
        self.allowApprove = defaults.bool(forKey: CompanionPairingBuilder.allowApproveDefaultsKey)
        self.allowInput = defaults.bool(forKey: CompanionPairingBuilder.allowInputDefaultsKey)
        self.selectedInterfaceName = defaults.string(forKey: CompanionPairingBuilder.selectedInterfaceDefaultsKey) ?? ""
        refreshInterfaces()
        refreshPermissions()
    }

    func refreshInterfaces() {
        let found = CompanionPairingBuilder.detectLANInterfaces()
        availableInterfaces = found
        if !selectedInterfaceName.isEmpty, found.contains(where: { $0.name == selectedInterfaceName }) {
            return
        }
        selectedInterfaceName = found.first?.name ?? ""
    }

    func selectInterface(_ name: String) {
        guard name != selectedInterfaceName else { return }
        selectedInterfaceName = name
        AppPreferences.defaults.set(name, forKey: CompanionPairingBuilder.selectedInterfaceDefaultsKey)
        if state == .ready {
            start()
        }
    }

    func refreshPermissions() {
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        accessibilityGranted = AXIsProcessTrusted()
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func setCompanionRoot(_ url: URL) {
        AppPreferences.defaults.set(url.path, forKey: CompanionPairingBuilder.rootOverrideDefaultsKey)
        needsRootSelection = false
        if case .failed = state { start() }
    }

    func start() {
        startupTask?.cancel()
        stopProcessesAndClearPairing()
        refreshPermissions()
        refreshInterfaces()
        needsRootSelection = false
        state = .starting("正在检查环境…")

        startupTask = Task { @MainActor in
            await performStart()
        }
    }

    func refreshPairing() {
        guard let sigPort = signalingPort,
              let hPort = hostPort,
              let ip = lanIP,
              let root = currentCompanionRoot,
              let apiToken = hostAPIToken,
              let pubKey = hostPublicKeyBase64,
              signalingProcess?.isRunning == true else {
            start()
            return
        }
        startupTask?.cancel()
        hostGeneration &+= 1
        terminateProcess(&hostProcess)
        clearPairingPayload()
        state = .starting("正在生成新配对码…")
        startupTask = Task { @MainActor in
            await issuePairingAndStartHost(
                companionRoot: root,
                lanIP: ip,
                signalingPort: sigPort,
                hostPort: hPort,
                hostAPIToken: apiToken,
                hostPublicKeyBase64: pubKey
            )
        }
    }

    func stop() {
        startupTask?.cancel()
        startupTask = nil
        stopProcessesAndClearPairing()
        state = .stopped
    }

    func copyPairingLink() -> Bool {
        guard let link = pairingURLString, !link.isEmpty else { return false }
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(link, forType: .string)
    }

    @discardableResult
    func openPairingInBrowser() -> Bool {
        guard let link = pairingURLString, let url = URL(string: link) else { return false }
        return NSWorkspace.shared.open(url)
    }

    func revokeDevice(pairingId: String) {
        guard let sigPort = signalingPort,
              let hostToken = currentHostToken,
              !pairingId.isEmpty else {
            return
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encodedID = pairingId.addingPercentEncoding(withAllowedCharacters: allowed),
              let endpoint = URL(string: "http://127.0.0.1:\(sigPort)/v1/devices/\(encodedID)/revoke") else {
            return
        }
        let gen = signalingGeneration
        Task { @MainActor [weak self] in
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 4
            req.setValue("Bearer \(hostToken)", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: req)
            guard let self, self.signalingGeneration == gen else { return }
            await self.fetchRuntimeStatus(expectedGen: gen)
        }
    }

    private func handleChildTerminated(kind: String, status: Int32, isSignaling: Bool, generation: UInt64) {
        let currentGen = isSignaling ? signalingGeneration : hostGeneration
        guard generation == currentGen else { return }
        if state == .stopped { return }
        startupTask?.cancel()
        startupTask = nil
        stopProcessesAndClearPairing()
        state = .failed("\(kind)已意外退出（代码 \(status)），请重试。")
    }

    private func performStart() async {
        let overridePath = AppPreferences.defaults.string(forKey: CompanionPairingBuilder.rootOverrideDefaultsKey)
        guard let root = CompanionPairingBuilder.locateCompanionRoot(overridePath: overridePath) else {
            needsRootSelection = true
            state = .failed("未找到 companion-48h 目录，请手动选择该文件夹。")
            return
        }
        guard CompanionPairingBuilder.locateMacHostExecutable(companionRoot: root) != nil else {
            state = .failed("未找到 XIslandMacHost 可执行文件，请在 companion-48h/mac-host 执行 swift build。")
            return
        }
        guard let nodeURL = CompanionPairingBuilder.resolveNodeExecutable() else {
            state = .failed("未找到 Node.js，请安装 Node 18+（已检测 Homebrew、系统 PATH、nvm、fnm、volta 与 mise）。")
            return
        }
        guard let chosen = availableInterfaces.first(where: { $0.name == selectedInterfaceName }) ?? availableInterfaces.first else {
            state = .failed("未检测到可用局域网 IP，请确认 Mac 已连接 Wi-Fi 或以太网。")
            return
        }
        let ip = chosen.ip
        selectedInterfaceName = chosen.name

        guard let sigPort = CompanionPairingBuilder.availablePort(preferred: CompanionPairingBuilder.defaultSignalingPort),
              let hPort = CompanionPairingBuilder.availablePort(preferred: CompanionPairingBuilder.defaultHostPort),
              hPort != sigPort else {
            state = .failed("分配本地监听端口失败。")
            return
        }
        guard let apiToken = CompanionPairingBuilder.randomHex(bytes: 24) else {
            state = .failed("生成主机访问令牌失败。")
            return
        }

        let signingKey = Curve25519.Signing.PrivateKey()
        let spkiPrefix = Data([0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00])
        let pubKeyB64 = (spkiPrefix + signingKey.publicKey.rawRepresentation).base64EncodedString()

        state = .starting("正在启动局域网信令…")
        signalingGeneration &+= 1
        let sigGen = signalingGeneration
        let sigProcess = Process()
        sigProcess.executableURL = nodeURL
        sigProcess.currentDirectoryURL = root.appendingPathComponent("signaling")
        sigProcess.arguments = ["server.mjs"]
        var sigEnv = ProcessInfo.processInfo.environment
        sigEnv["PORT"] = String(sigPort)
        sigEnv["HOST"] = "0.0.0.0"
        sigEnv["PUBLIC_BASE_URL"] = "http://\(ip):\(sigPort)"
        sigEnv["PAIRING_TTL_MS"] = String(CompanionPairingBuilder.pairingTTLMs)
        sigProcess.environment = sigEnv
        sigProcess.standardOutput = FileHandle.nullDevice
        sigProcess.standardError = FileHandle.nullDevice
        sigProcess.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor [weak self] in
                self?.handleChildTerminated(kind: "信令服务", status: code, isSignaling: true, generation: sigGen)
            }
        }
        do {
            try sigProcess.run()
        } catch {
            state = .failed("启动信令服务失败：\(error.localizedDescription)")
            return
        }
        signalingProcess = sigProcess
        currentCompanionRoot = root
        lanIP = ip
        signalingPort = sigPort
        hostPort = hPort
        hostAPIToken = apiToken
        hostPublicKeyBase64 = pubKeyB64

        guard let sigHealth = URL(string: "http://127.0.0.1:\(sigPort)/healthz"),
              await waitHTTPReady(url: sigHealth, process: sigProcess) else {
            guard !Task.isCancelled else { return }
            stopProcessesAndClearPairing()
            state = .failed("信令服务健康检查超时，请检查防火墙或端口状态。")
            return
        }
        guard !Task.isCancelled else { return }

        await issuePairingAndStartHost(
            companionRoot: root,
            lanIP: ip,
            signalingPort: sigPort,
            hostPort: hPort,
            hostAPIToken: apiToken,
            hostPublicKeyBase64: pubKeyB64
        )
    }

    private func issuePairingAndStartHost(
        companionRoot: URL,
        lanIP: String,
        signalingPort: UInt16,
        hostPort: UInt16,
        hostAPIToken: String,
        hostPublicKeyBase64: String
    ) async {
        guard let hostBin = CompanionPairingBuilder.locateMacHostExecutable(companionRoot: companionRoot) else {
            stopProcessesAndClearPairing()
            state = .failed("未找到 XIslandMacHost 可执行文件。")
            return
        }

        state = .starting("正在创建一次性配对码…")
        guard let pairing = await createPairing(
            signalingPort: signalingPort,
            hostPublicKeyBase64: hostPublicKeyBase64,
            guestScopes: CompanionPairingBuilder.guestScopes(allowApprove: allowApprove, allowInput: allowInput)
        ) else {
            guard !Task.isCancelled else { return }
            stopProcessesAndClearPairing()
            state = .failed("创建配对房间失败。")
            return
        }
        guard !Task.isCancelled else { return }

        state = .starting("正在启动画面与审批主机…")
        hostGeneration &+= 1
        let curHostGen = hostGeneration
        let hostProc = Process()
        hostProc.executableURL = hostBin
        let macHostDir = companionRoot.appendingPathComponent("mac-host")
        hostProc.currentDirectoryURL = FileManager.default.fileExists(atPath: macHostDir.path) ? macHostDir : companionRoot
        hostProc.arguments = [
            "--lan",
            "--port", String(hostPort),
            "--token", hostAPIToken,
            "--pwa-dir", companionRoot.appendingPathComponent("pwa").path,
            "--signaling", "http://127.0.0.1:\(signalingPort)",
            "--room", pairing.roomId,
            "--host-token", pairing.hostToken,
            "--pairing-id", pairing.pairingId,
        ]
        var hostEnv = ProcessInfo.processInfo.environment
        hostEnv["XISLAND_PAIRING_TOKEN"] = pairing.token
        hostProc.environment = hostEnv
        hostProc.standardOutput = FileHandle.nullDevice
        hostProc.standardError = FileHandle.nullDevice
        hostProc.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor [weak self] in
                self?.handleChildTerminated(kind: "画面主机", status: code, isSignaling: false, generation: curHostGen)
            }
        }
        do {
            try hostProc.run()
        } catch {
            stopProcessesAndClearPairing()
            state = .failed("启动 XIslandMacHost 失败：\(error.localizedDescription)")
            return
        }
        hostProcess = hostProc

        guard let hostHealth = URL(string: "http://127.0.0.1:\(hostPort)/health"),
              await waitHTTPReady(url: hostHealth, process: hostProc) else {
            guard !Task.isCancelled else { return }
            stopProcessesAndClearPairing()
            state = .failed("Mac 主机健康检查超时，请重试。")
            return
        }
        guard !Task.isCancelled else { return }

        guard let url = CompanionPairingBuilder.pairingURL(
            lanIP: lanIP,
            hostPort: hostPort,
            roomId: pairing.roomId,
            pairingId: pairing.pairingId,
            token: pairing.token,
            signalingPort: signalingPort
        ) else {
            stopProcessesAndClearPairing()
            state = .failed("生成配对二维码失败。")
            return
        }

        if let loopbackURL = URL(string: "http://127.0.0.1:\(hostPort)") {
            CompanionApprovalAdapter.shared.configure(url: loopbackURL, token: hostAPIToken)
        }
        currentPairingId = pairing.pairingId
        currentHostToken = pairing.hostToken
        currentPairingStatus = "pending"
        pairingURLString = url.absoluteString
        qrPayloadText = pairing.qrText
        qrImage = CompanionPairingBuilder.qrCodeImage(from: url.absoluteString, scale: 8)
        expiresAt = pairing.expiresAt
        startCountdown()
        startStatusPolling()
        refreshPermissions()
        state = .ready
    }

    private struct PairingResponse {
        let pairingId: String
        let roomId: String
        let token: String
        let hostToken: String
        let expiresAt: Date
        let qrText: String
    }

    private func createPairing(
        signalingPort: UInt16,
        hostPublicKeyBase64: String,
        guestScopes: [String]
    ) async -> PairingResponse? {
        guard let endpoint = URL(string: "http://127.0.0.1:\(signalingPort)/v1/pairings") else { return nil }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "hostName": Host.current().localizedName ?? "Mac",
            "hostPublicKey": hostPublicKeyBase64,
            "guestScopes": guestScopes,
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = payload
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pairingId = json["pairingId"] as? String,
              let roomId = json["roomId"] as? String,
              let token = json["token"] as? String,
              let hostToken = json["hostToken"] as? String else {
            return nil
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expires = (json["expiresAt"] as? String).flatMap { iso.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            ?? Date().addingTimeInterval(TimeInterval(CompanionPairingBuilder.pairingTTLMs) / 1000)
        let qrData = (json["qrPayload"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        let qrText = qrData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return PairingResponse(
            pairingId: pairingId,
            roomId: roomId,
            token: token,
            hostToken: hostToken,
            expiresAt: expires,
            qrText: qrText
        )
    }

    private func startStatusPolling() {
        statusPollTimer?.invalidate()
        let gen = signalingGeneration
        Task { @MainActor [weak self] in
            await self?.fetchRuntimeStatus(expectedGen: gen)
        }
        statusPollTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.fetchRuntimeStatus(expectedGen: gen)
            }
        }
    }

    private func fetchRuntimeStatus(expectedGen: UInt64) async {
        guard signalingGeneration == expectedGen,
              let sigPort = signalingPort,
              let hostToken = currentHostToken else {
            return
        }
        let session = URLSession.shared
        if let devicesURL = URL(string: "http://127.0.0.1:\(sigPort)/v1/devices") {
            var req = URLRequest(url: devicesURL)
            req.timeoutInterval = 3
            req.setValue("Bearer \(hostToken)", forHTTPHeaderField: "Authorization")
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let parsed = CompanionPairingBuilder.parsePairedDevices(data: data),
               signalingGeneration == expectedGen {
                pairedDevices = parsed.filter { $0.status != "cancelled" && !($0.status == "pending" && $0.isCurrent) }
            }
        }
        if let pairingId = currentPairingId,
           let pairingURL = URL(string: "http://127.0.0.1:\(sigPort)/v1/pairings/\(pairingId)") {
            var req = URLRequest(url: pairingURL)
            req.timeoutInterval = 3
            req.setValue("Bearer \(hostToken)", forHTTPHeaderField: "Authorization")
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let status = CompanionPairingBuilder.parsePairingStatus(data: data),
               signalingGeneration == expectedGen {
                currentPairingStatus = status
            }
        }
    }

    private func waitHTTPReady(url: URL, process: Process, maxAttempts: Int = 40) async -> Bool {
        let session = URLSession.shared
        for _ in 0..<maxAttempts {
            if Task.isCancelled || !process.isRunning { return false }
            var req = URLRequest(url: url)
            req.timeoutInterval = 1.5
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode) {
                return true
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    private func startCountdown() {
        countdownTimer?.invalidate()
        updateRemaining()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateRemaining() }
        }
    }

    private func updateRemaining() {
        guard let expiresAt else {
            remainingSeconds = 0
            return
        }
        remainingSeconds = max(0, Int(ceil(expiresAt.timeIntervalSinceNow)))
        if remainingSeconds == 0 {
            countdownTimer?.invalidate()
            countdownTimer = nil
        }
    }

    private func clearPairingPayload() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        statusPollTimer?.invalidate()
        statusPollTimer = nil
        qrImage = nil
        pairingURLString = nil
        qrPayloadText = nil
        expiresAt = nil
        currentPairingId = nil
        currentHostToken = nil
        currentPairingStatus = "pending"
        remainingSeconds = 0
    }

    private func stopProcessesAndClearPairing() {
        signalingGeneration &+= 1
        hostGeneration &+= 1
        clearPairingPayload()
        pairedDevices = []
        terminateProcess(&hostProcess)
        terminateProcess(&signalingProcess)
        CompanionApprovalAdapter.shared.clearConfiguration()
        currentCompanionRoot = nil
        hostAPIToken = nil
        hostPublicKeyBase64 = nil
        lanIP = nil
        hostPort = nil
        signalingPort = nil
    }

    private func terminateProcess(_ slot: inout Process?) {
        guard let proc = slot else { return }
        slot = nil
        proc.terminationHandler = nil
        guard proc.isRunning else { return }
        proc.terminate()
    }
}
