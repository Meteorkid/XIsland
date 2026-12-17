import Foundation

/// A connected WebSocket client (implemented by the HTTP server session).
protocol ClientSink: AnyObject {
    func sendText(_ data: Data)
    func sendBinary(_ data: Data)
}

/// Glue between transport (HTTP/WebSocket), capture and injection.
/// One capture stream is shared by all clients: the companion use case is
/// one phone watching one window; a second client starting capture simply
/// retargets the shared stream (last writer wins, documented in README).
final class HostCore {
    let config: HostConfig
    private let engine: CaptureEngine
    private let lock = NSLock()
    private var sinks: [ObjectIdentifier: WeakSink] = [:]
    private var frameSentAt: [UInt64: Date] = [:]
    private var framesSinceStats = 0

    private final class WeakSink {
        weak var value: ClientSink?
        init(_ value: ClientSink) { self.value = value }
    }

    init(config: HostConfig) {
        self.config = config
        self.engine = CaptureEngine(config: config)
        engine.onFrame = { [weak self] frame in self?.broadcast(frame) }
        engine.onStopped = { [weak self] reason in
            self?.broadcastText(["type": "captureStopped", "reason": reason])
        }
    }

    // MARK: Client registry

    func register(_ sink: ClientSink) {
        lock.lock()
        sinks[ObjectIdentifier(sink)] = WeakSink(sink)
        lock.unlock()
        send(["type": "hello",
              "version": 1,
              "permissions": permissionObject(),
              "capturing": engine.isRunning], to: sink)
    }

    func unregister(_ sink: ClientSink) {
        lock.lock()
        sinks.removeValue(forKey: ObjectIdentifier(sink))
        lock.unlock()
    }

    // MARK: Control messages

    func handle(_ message: ClientMessage, from sink: ClientSink) {
        switch message.type {
        case "listWindows":
            Task { [weak self] in
                guard let self = self else { return }
                do {
                    let windows = try await WindowCatalog.listWindows()
                    self.send(["type": "windows",
                               "windows": windows.map { self.windowObject($0) }], to: sink)
                } catch {
                    self.sendError(code: "listWindowsFailed", message: String(describing: error), to: sink)
                }
            }
        case "startCapture":
            guard let windowID = message.windowID else {
                sendError(code: "badRequest", message: "startCapture needs windowID", to: sink)
                return
            }
            Task { [weak self] in
                guard let self = self else { return }
                do {
                    guard let window = try await WindowCatalog.window(withID: windowID) else {
                        self.sendError(code: "windowNotFound",
                                       message: "window \(windowID) is gone; call listWindows again",
                                       to: sink)
                        return
                    }
                    try await self.engine.start(window: window,
                                                maxWidth: message.maxWidth,
                                                fps: message.fps)
                    let settings = self.engine.currentSettings
                    self.broadcastText(["type": "captureStarted",
                                        "windowID": Int(windowID),
                                        "fps": settings.fps,
                                        "quality": settings.quality])
                } catch {
                    self.sendError(code: "captureFailed", message: String(describing: error), to: sink)
                }
            }
        case "stopCapture":
            Task { [weak self] in
                guard let self = self else { return }
                await self.engine.stop()
                self.broadcastText(["type": "captureStopped", "reason": "client request"])
            }
        case "setQuality":
            engine.overrideQuality(fps: message.fps, quality: nil)
            let settings = engine.currentSettings
            send(["type": "quality", "fps": settings.fps, "quality": settings.quality], to: sink)
        case "injectText":
            guard let text = message.text else {
                sendError(code: "badRequest", message: "injectText needs text", to: sink)
                return
            }
            inject(text: text, mode: message.mode, submit: message.submit ?? false,
                   pid: message.pid) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success:
                    self.send(["type": "injected", "ok": true], to: sink)
                case .failure(let error):
                    self.sendError(code: "injectFailed", message: error.description, to: sink)
                }
            }
        case "ping":
            send(["type": "pong",
                  "ts": message.ts ?? 0,
                  "serverTs": Date().timeIntervalSince1970 * 1000], to: sink)
        case "ack":
            if let seq = message.seq {
                lock.lock()
                let sentAt = frameSentAt.removeValue(forKey: seq)
                lock.unlock()
                if let sentAt = sentAt {
                    engine.noteRTT(ms: Date().timeIntervalSince(sentAt) * 1000)
                }
            }
        case "permissions":
            send(["type": "permissions", "permissions": permissionObject()], to: sink)
        default:
            sendError(code: "unknownType", message: "unknown message type: \(message.type)", to: sink)
        }
    }

    /// Shared by WebSocket injectText and POST /api/inject.
    func inject(text: String, mode: String?, submit: Bool, pid: Int32?,
                completion: @escaping (Result<Void, TextInjector.InjectError>) -> Void) {
        let resolvedMode = TextInjector.Mode(rawValue: mode ?? "paste") ?? .paste
        TextInjector.inject(text: text, mode: resolvedMode, submit: submit,
                            activatePID: pid, completion: completion)
    }

    // MARK: Frame broadcast

    private func broadcast(_ frame: CapturedFrame) {
        let header: [String: Any] = [
            "windowID": Int(frame.windowID),
            "seq": Int(frame.seq),
            "width": frame.width,
            "height": frame.height,
            "tsMs": frame.timestampMs,
            "quality": frame.quality,
            "fps": frame.fps,
        ]
        guard let packed = FrameEnvelope.pack(header: header, jpeg: frame.jpeg) else { return }

        lock.lock()
        frameSentAt[frame.seq] = Date()
        if frameSentAt.count > 64 {
            // Keep only the newest entries; acks for older frames are useless.
            let cutoff = frame.seq > 64 ? frame.seq - 64 : 0
            frameSentAt = frameSentAt.filter { $0.key > cutoff }
        }
        let targets = sinks.values.compactMap { $0.value }
        framesSinceStats += 1
        let sendStats = framesSinceStats >= 30
        if sendStats { framesSinceStats = 0 }
        lock.unlock()

        for target in targets { target.sendBinary(packed) }
        if sendStats {
            let settings = engine.currentSettings
            broadcastText(["type": "stats",
                           "fps": settings.fps,
                           "quality": settings.quality,
                           "scale": settings.scale,
                           "seq": Int(frame.seq)])
        }
    }

    // MARK: Helpers

    func permissionObject() -> [String: Any] {
        let status = Permissions.status()
        return ["screenRecording": status.screenRecording,
                "accessibility": status.accessibility]
    }

    func windowObject(_ window: WindowInfo) -> [String: Any] {
        var object: [String: Any] = [
            "id": Int(window.id),
            "title": window.title,
            "appName": window.appName,
            "pid": Int(window.pid),
            "x": window.x, "y": window.y,
            "width": window.width, "height": window.height,
            "isOnScreen": window.isOnScreen,
        ]
        if let bundleID = window.bundleID { object["bundleID"] = bundleID }
        return object
    }

    private func send(_ object: [String: Any], to sink: ClientSink) {
        if let data = JSONWire.encodeObject(object) { sink.sendText(data) }
    }

    private func broadcastText(_ object: [String: Any]) {
        guard let data = JSONWire.encodeObject(object) else { return }
        lock.lock()
        let targets = sinks.values.compactMap { $0.value }
        lock.unlock()
        for target in targets { target.sendText(data) }
    }

    private func sendError(code: String, message: String, to sink: ClientSink) {
        send(["type": "error", "code": code, "message": message], to: sink)
    }
}
