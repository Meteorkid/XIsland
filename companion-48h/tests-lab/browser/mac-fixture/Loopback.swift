// 仅编入回环测试。使用正式 HostCore、SignalingClient、帧分片和 ACK 路径。
// 本文件替代 ScreenCaptureKit 和系统权限探测，不读取桌面、窗口列表、麦克风或真实配置。
import CoreMedia
import CoreVideo
import Foundation

enum Permissions {
    static func status() -> PermissionStatus { .init(screenRecording: false, accessibility: false) }
}

enum WindowCatalog {
    static func displayObject(id: UInt32) async throws -> [String: Any]? {
        id == 91 ? ["displayID": 91, "width": 600, "height": 320] : nil
    }
    struct CaptureInput {
        let source: CaptureSource
        let frame = CGRect(x: 0, y: 0, width: 600, height: 320)
        let pid: Int32? = nil
    }
    static func input(for source: CaptureSource) async throws -> CaptureInput? {
        guard source == .window(710) || source == .display(91) else { return nil }
        return CaptureInput(source: source)
    }
    struct PlaceholderOwner { var processID: Int32 }
    struct FixtureWindow {
        let id: UInt32
        let owningApplication: PlaceholderOwner? = nil
        let frame = CGRect(x: 0, y: 0, width: 600, height: 320)
    }

    static func listWindows() async throws -> [WindowInfo] {
        [WindowInfo(id: 710, title: "本地首帧验证", appName: "X Island", pid: 0,
                    x: 0, y: 0, width: 600, height: 320, isOnScreen: true)]
    }

    static func window(withID id: UInt32) async throws -> FixtureWindow? {
        id == 710 ? FixtureWindow(id: id) : nil
    }
}

final class CaptureEngine {
    var onFrame: ((CapturedFrame) -> Void)?
    var onStopped: ((String, UUID) -> Void)?
    var onPixelBuffer: ((CVPixelBuffer, CMTime, String) -> Void)?
    var isRunning = false
    let currentSettings: AdaptiveController.Settings
    init(config: HostConfig) {
        currentSettings = .init(fps: config.initialFPS, quality: config.jpegQuality, scale: 1)
    }
    func start(input: WindowCatalog.CaptureInput, session: String, revision: UUID, maxWidth: Int?, fps: Double?) async throws {
        isRunning = true
        // 主机的一帧可能比 captureStarted 控制消息先到。
        onFrame?(CapturedFrame(windowID: input.source.windowID, seq: 1, width: 600, height: 320,
                               jpeg: Loopback.frame, quality: 0.8, fps: 10,
                               timestampMs: Date().timeIntervalSince1970 * 1000,
                               sessionId: session, revision: revision, displayID: input.source.displayID))
        Loopback.marker(input.source.displayID == nil ? "sent" : "sent-display")
    }
    func stop() async { isRunning = false }
    func noteRTT(ms: Double) { Loopback.marker("acked") }
    func overrideQuality(fps: Double?, quality: Double?) {}
}

@main
enum Loopback {
    struct Input: Decodable {
        let endpoint: String
        let roomId: String
        let hostToken: String
        let jpeg: Data
        let display: Bool?
        let localRoot: String?
    }

    static var frame = Data()
    static func marker(_ name: String) {
        FileHandle.standardOutput.write(Data((name + "\n").utf8))
    }

    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--isolation" {
            frame = Data([1, 2, 3])
            verifyIsolation()
            return
        }
        guard let line = readLine() else { return }
        let input = try JSONDecoder().decode(Input.self, from: Data(line.utf8))
        guard let url = URL(string: input.endpoint), url.scheme == "http",
              url.host == "127.0.0.1", let port = url.port,
              input.endpoint == "http://127.0.0.1:\(port)" else { exit(2) }
        frame = input.jpeg
        var config = HostConfig()
        if let directory = input.localRoot {
            config.pwaDirectory = directory
            config.token = input.hostToken
            config.port = UInt16(port)
            let server = HTTPServer(core: HostCore(config: config))
            try server.start()
            withExtendedLifetime(server) { RunLoop.main.run(until: Date().addingTimeInterval(45)) }
            return
        }
        config.signalingURL = input.endpoint
        config.roomID = input.roomId
        config.hostToken = input.hostToken
        config.guestScopeCap = .view
        if input.display == true { config.sharedDisplayID = 91 }
        let core = HostCore(config: config)
        let bridge = SignalingClient(config: config, core: core, approvalVerifier: nil)
        bridge.start()
        withExtendedLifetime(bridge) { RunLoop.main.run(until: Date().addingTimeInterval(45)) }
        bridge.stop()
    }
}

private final class Receiver: ClientSink {
    private let lock = NSLock()
    private var frames = [String]()
    var sessions: [String] { lock.withLock { frames } }
    private var stopped: [String] = []
    var stoppedSessions: [String] { lock.withLock { stopped } }
    func sendText(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["type"] as? String == "captureStopped", let id = object["sessionId"] as? String else { return }
        lock.withLock { stopped.append(id) }
    }
    func sendBinary(_ data: Data) {
        guard let (header, _) = FrameEnvelope.unpack(data), let session = header["sessionId"] as? String else {
            preconditionFailure("missing capture session")
        }
        lock.withLock { frames.append(session) }
    }
}

private extension Loopback {
    static func verifyIsolation() {
        func expect(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(3)
            while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            precondition(condition(), "fixture timeout")
        }
        var config = HostConfig()
        config.sharedDisplayID = 91
        let core = HostCore(config: config)
        let owner = Receiver()
        let other = Receiver()
        core.register(owner)
        core.register(other)
        func request(_ id: String, _ from: Receiver) {
            core.handle(.init(type: "startCapture", sessionId: id, displayID: 91, confirmDisplay: true), from: from)
        }
        request("one", owner)
        expect { owner.sessions == ["one"] }
        precondition(!core.allowsFrame(session: "one", for: other))
        core.handle(.init(type: "stopCapture", sessionId: "one"), from: other)
        precondition(core.allowsFrame(session: "one", for: owner))
        core.handle(.init(type: "stopCapture", sessionId: "stale"), from: owner)
        precondition(core.allowsFrame(session: "one", for: owner))
        request("wrong-owner", other)
        precondition(core.allowsFrame(session: "one", for: owner))
        core.endDisplay(for: other)
        precondition(core.allowsFrame(session: "one", for: owner))
        core.unregister(owner)
        precondition(!core.allowsFrame(session: "one", for: owner))
        request("two", other)
        expect { other.sessions == ["two"] }
        core.endDisplay()
        request("revoked", other)
        core.handle(.init(type: "startCapture", sessionId: "window", windowID: 710), from: other)
        expect { other.sessions == ["two", "window"] }
        request("revoked-again", other)
        precondition(core.currentCaptureSessionId() == "window")
        precondition(owner.sessions == ["one"])
        precondition(other.stoppedSessions == ["two"])
        core.unregister(other)
        marker("owner-only, peer disconnect, Mac revoke, window recovery passed")
    }
}
