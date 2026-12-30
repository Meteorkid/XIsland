import CoreMedia
import CoreVideo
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
    /// Capture session id stamped on frame headers and status messages
    /// (bridge-protocol-v2: sessionId is echoed verbatim, never invented
    /// per message). Rotated on every successful startCapture.
    private var captureSessionId: String?
    private var displayOwner: ObjectIdentifier?
    private var captureRevision = UUID()
    private var requestedSession: String?
    private var captureChange: Task<Void, Never>?
    private var displayEnabled = true

    /// Hook for verified approval decisions. The agent-session router
    /// registers here; until then decisions are recorded and receipted,
    /// and answer/modify text (when present) is injected like injectText.
    var onApprovalDecision: ((VerifiedApprovalDecision) -> Void)?

    /// Stage-3 closed loop: agent-submitted approval requests, one-shot
    /// decisions, receipts. See ApprovalRouter.
    let approvalRouter = ApprovalRouter()
    /// Fired with the terminal receipt for every routed request; the
    /// agent-session adapter (main.swift) logs / forwards it.
    var onApprovalReceipt: ((ApprovalRouter.Request) -> Void)? {
        didSet { approvalRouter.onReceipt = onApprovalReceipt }
    }
    /// Protocol v2.2: screenshot attachment reassembly + task follows.
    let attachmentStore = AttachmentStore()
    let followRegistry = FollowRegistry()
    /// Device registry providers, installed by SignalingClient (the
    /// signaling service owns pairings; this host authenticates with
    /// its host token). Nil without signaling: device list/revoke
    /// answer honestly instead of fabricating a list. The revoke
    /// provider's Bool is selfOnly (phone may revoke only itself;
    /// the local HTTP API may revoke any device of this host).
    var deviceListProvider: ((@escaping ([String: Any]?) -> Void) -> Void)?
    var deviceRevokeProvider: ((String, Bool,
                                @escaping ([String: Any]?) -> Void) -> Void)?

    /// Window the shared capture stream is watching, for key/pointer
    /// injection targeting (InputInjector): keys activate its app,
    /// pointer deltas clamp inside its frame. Set on startCapture,
    /// cleared on stop/error, refreshed at most every 2 s while input
    /// arrives so a moved/resized window stays mapped correctly.
    /// All fields below are guarded by `lock`.
    private struct CapturedTarget {
        var windowID: UInt32
        var pid: Int32
        var frame: CGRect
    }
    private var capturedTarget: CapturedTarget?
    private var capturedTargetRefreshedAt: Date?
    private var capturedTargetRefreshInFlight = false
    /// Input rate limits (token buckets, InputRateLimiter): keys are
    /// human taps/shortcuts, pointer move/scroll is the PWA's 20 Hz
    /// touchpad stream, clicks are taps. Bursts absorb jitter; the
    /// sustained rates bound a buggy/hostile guest well below what
    /// would make the Mac unusable, and each category is separate so
    /// a move flood cannot starve clicks or keys.
    private var keyLimiter = InputRateLimiter(capacity: 20,
                                              refillPerSecond: 20)
    private var pointerMoveLimiter = InputRateLimiter(capacity: 45,
                                                      refillPerSecond: 30)
    private var pointerClickLimiter = InputRateLimiter(capacity: 10,
                                                       refillPerSecond: 10)
    /// Last input-error receipt per throttle key, so a 20 Hz pointer
    /// stream hitting no-capture / rate-limit / accessibility errors
    /// toasts at most once per 2 s instead of flooding the guest.
    private var lastInputErrorAt: [String: Date] = [:]

    private var captureStartedAt: Date?
    private var firstFrameAt: Date?
    private var frameBytesWindow: [Int] = []
    private var frameTimesWindow: [Date] = []
    private var encodeMsWindow: [Double] = []
    private var lastStatsAt: Date?

    private final class WeakSink {
        weak var value: ClientSink?
        init(_ value: ClientSink) { self.value = value }
    }

    /// Raw-frame tap forwarded to CaptureEngine for the optional
    /// WebRTC video track (SignalingClient installs it only when
    /// WebRTC is compiled in *and* enabled at runtime).
    var onCapturedPixelBuffer: ((CVPixelBuffer, CMTime, String) -> Void)? {
        get { engine.onPixelBuffer }
        set { engine.onPixelBuffer = newValue }
    }

    init(config: HostConfig) {
        self.config = config
        self.engine = CaptureEngine(config: config)
        engine.onFrame = { [weak self] frame in self?.broadcast(frame) }
        engine.onStopped = { [weak self] reason, revision in
            self?.captureEnded(reason, revision: revision)
        }
    }

    // MARK: Client registry

    func register(_ sink: ClientSink) {
        lock.lock()
        sinks[ObjectIdentifier(sink)] = WeakSink(sink)
        lock.unlock()
        sendHello(to: sink)
        // A phone that (re)connects must see requests submitted while it
        // was away; replay everything still pending.
        replayPendingApprovals(to: sink)
    }

    func replayPendingApprovals(to sink: ClientSink) {
        for request in approvalRouter.pending() {
            send(Self.approvalRequestObject(request), to: sink)
        }
    }

    static func approvalRequestObject(_ request: ApprovalRouter.Request) -> [String: Any] {
        var object = request.wireObject()
        object["type"] = "approval-request"
        object["kind"] = "approval-request"
        return object
    }

    /// Agent entry point (POST /api/approval-request): register the
    /// request and push it to every connected phone sink. The signaling
    /// bridge sink re-wraps it for the room guest, so local and remote
    /// phones see the same request.
    func submitApprovalRequest(id: String?, sessionId: String?, agent: String?,
                               title: String?, category: String?, risk: String?,
                               action: String?, params: [String: String],
                               ttlMs: Double?) throws -> ApprovalRouter.Request {
        let request = try approvalRouter.submit(
            id: id, sessionId: sessionId, agent: agent, title: title,
            category: category, risk: risk, action: action,
            params: params, ttlMs: ttlMs)
        broadcastText(Self.approvalRequestObject(request))
        // Followers also get a categorized approval push (the card
        // itself still goes to every approve-scope sink as before).
        _ = submitTaskEvent(category: "approval", windowID: nil,
                            sessionId: request.sessionId,
                            title: request.title, detail: request.action,
                            state: "approval")
        return request
    }

    /// Categorized task push (protocol v2.2): supplement / approval /
    /// completion events go only to sinks that follow this window or
    /// session, subscribed to the category, unmuted, unexpired.
    /// Returns how many sinks were interrupted.
    @discardableResult
    func submitTaskEvent(category: String, windowID: Int?,
                         sessionId: String?, title: String?,
                         detail: String?, state: String?) -> Int {
        let recipients = followRegistry.recipients(
            category: category, windowID: windowID, sessionId: sessionId)
        guard !recipients.isEmpty else { return 0 }
        var object: [String: Any] = [
            "type": "task-event", "kind": "task-event",
            "category": category,
            "title": title ?? "任务更新",
            "detail": detail ?? "",
        ]
        if let windowID = windowID { object["windowID"] = windowID }
        if let sessionId = sessionId { object["sessionId"] = sessionId }
        if let state = state { object["state"] = state }
        lock.lock()
        let targets = recipients.compactMap { sinks[$0]?.value }
        lock.unlock()
        for target in targets { send(object, to: target) }
        return targets.count
    }

    @discardableResult
    func cancelApprovalRequest(id: String) -> ApprovalRouter.Request? {
        guard let request = approvalRouter.cancel(requestId: id) else { return nil }
        broadcastText(["type": "approval-resolved", "kind": "approval-cancel",
                       "requestId": request.id, "sessionId": request.sessionId,
                       "status": request.status])
        return request
    }


    func unregister(_ sink: ClientSink) {
        endDisplay(for: sink)
        lock.lock()
        sinks.removeValue(forKey: ObjectIdentifier(sink))
        lock.unlock()
        followRegistry.removeSink(ObjectIdentifier(sink))
    }

    func helloObject() -> [String: Any] {
        var object: [String: Any] = [
            "type": "hello",
            "version": 2,
            "permissions": permissionObject(),
            "capturing": engine.isRunning,
            // Lets the PWA wait for a host offer vs. going straight
            // to frame-chunk fallback (see WebRTCGate.helloObject).
            "webrtc": WebRTCGate.helloObject(),
            // Protocol v2.2 capability advertisement (additive; old
            // PWA builds ignore unknown hello fields).
            "features": ["attachment", "task-follow", "device-list",
                         "inject-key", "pointer"],
            "attachmentMaxBytes": AttachmentStore.maxBytes,
            "followCategories": ["supplement", "approval", "completion"],
            "followTtlMs": FollowRegistry.ttl * 1000,
        ]
        if let sessionId = lock.withLock({ displayOwner == nil ? captureSessionId : nil }) {
            object["sessionId"] = sessionId
        }
        return object
    }

    func sendHello(to sink: ClientSink) {
        send(helloObject(), to: sink)
    }

    func allowsFrame(session: String, for sink: ClientSink) -> Bool {
        lock.withLock {
            session == captureSessionId && (displayOwner == nil || displayOwner == ObjectIdentifier(sink))
        }
    }

    func currentCaptureSessionId() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return captureSessionId
    }

    // WindowCatalog 的枚举和 SCStream 启停均为异步。串行切换，防止慢请求在新请求之后覆盖画面。
    // 整屏流只送给发起预览的连接。它离线后立即清除所有权，禁止新连接接管旧画面。
    private func changeCapture(_ source: CaptureSource?, request: ClientMessage, sink: ClientSink) {
        var stopped: String?
        let accepted = lock.withLock { () -> Bool in
            if source?.displayID != nil && !displayEnabled { return false }
            if let displayOwner {
                guard displayOwner == ObjectIdentifier(sink) else { return false }
                if source == nil && (request.sessionId == nil || request.sessionId != requestedSession) { return false }
            }
            if source == nil, let id = request.sessionId, id != requestedSession { return false }
            if source?.displayID != nil, request.sessionId?.isEmpty != false { return false }
            if source == nil { stopped = requestedSession }
            scheduleCapture(source, request: request, sink: sink)
            return true
        }
        if !accepted {
            sendError(code: "displayUnavailable", message: "This capture is no longer available",
                      sessionId: request.sessionId, to: sink)
        } else if let stopped {
            broadcastText(["type": "captureStopped", "sessionId": stopped])
        }
    }

    func endDisplay(for sink: ClientSink? = nil) {
        var receipt: (ClientSink, String)?
        lock.withLock {
            if let sink {
                guard displayOwner == ObjectIdentifier(sink) else { return }
            } else {
                displayEnabled = false
                guard displayOwner != nil else { return }
            }
            if let owner = displayOwner, let client = sinks[owner]?.value, let session = requestedSession {
                receipt = (client, session)
            }
            scheduleCapture(nil, request: nil, sink: nil)
        }
        // 撤销在锁内已经生效。停止回执独立于可取消的下一次启动任务。
        if let (client, session) = receipt {
            send(["type": "captureStopped", "sessionId": session], to: client)
        }
    }

    /// 以下两个方法由持锁调用方使用，锁内只更新引用，不等待异步工作或写入网络。
    @discardableResult
    private func clearCaptureLocked() -> String? {
        let previous = requestedSession
        requestedSession = nil
        captureRevision = UUID()
        captureSessionId = nil
        displayOwner = nil
        capturedTarget = nil
        capturedTargetRefreshedAt = nil
        frameSentAt.removeAll()
        return previous
    }

    private func scheduleCapture(_ source: CaptureSource?, request: ClientMessage?, sink: ClientSink?) {
        let prior = captureChange
        prior?.cancel()
        clearCaptureLocked()
        let revision = captureRevision
        if source != nil { requestedSession = request?.sessionId ?? UUID().uuidString }
        if source?.displayID != nil, let sink { displayOwner = ObjectIdentifier(sink) }
        captureChange = Task { [weak self] in
            await prior?.value
            guard let self, !Task.isCancelled else { return }
            await self.engine.stop()
            guard !Task.isCancelled else { return }
            guard let source, let request, let sink else { return }
            await self.startCapture(source, request: request, sink: sink, revision: revision)
        }
    }

    private func startCapture(_ source: CaptureSource, request: ClientMessage, sink: ClientSink, revision: UUID) async {
        do {
            guard let input = try await WindowCatalog.input(for: source) else {
                if !Task.isCancelled {
                    abandonCapture()
                    sendError(code: "windowNotFound", message: "Selected source is no longer available", sessionId: request.sessionId, to: sink)
                }
                return
            }
            guard let session = lock.withLock({ () -> String? in
                guard !Task.isCancelled, revision == captureRevision, let session = requestedSession else { return nil }
                // 首帧可能早于 start 返回。先绑定会话，再允许画面和 ACK 通过。
                captureSessionId = session
                captureStartedAt = Date()
                firstFrameAt = nil
                frameBytesWindow = []
                frameTimesWindow = []
                encodeMsWindow = []
                lastStatsAt = nil
                return session
            }) else { return }
            try await engine.start(input: input, session: session, revision: revision, maxWidth: request.maxWidth, fps: request.fps)
            guard lock.withLock({
                guard !Task.isCancelled, captureRevision == revision, captureSessionId == session else { return false }
                if let pid = input.pid {
                    capturedTarget = CapturedTarget(windowID: source.windowID, pid: pid, frame: input.frame)
                    capturedTargetRefreshedAt = Date()
                }
                return true
            }) else { return }
            let settings = engine.currentSettings
            var object: [String: Any] = ["type": "captureStarted", "sessionId": session,
                                         "fps": settings.fps, "quality": settings.quality]
            if let displayID = source.displayID {
                object["displayID"] = Int(displayID)
                send(object, to: sink)
            } else {
                object["windowID"] = Int(source.windowID)
                broadcastText(object)
            }
        } catch {
            guard !Task.isCancelled else { return }
            abandonCapture()
            sendError(code: "captureFailed", message: String(describing: error), sessionId: request.sessionId, to: sink)
        }
    }

    private func abandonCapture() {
        lock.withLock {
            if !Task.isCancelled { clearCaptureLocked() }
        }
    }

    private func captureEnded(_ reason: String, revision: UUID) {
        let last = lock.withLock { revision == captureRevision ? clearCaptureLocked() : nil }
        if let last { broadcastText(["type": "captureStopped", "sessionId": last, "reason": reason]) }
    }

    // MARK: Control messages

    func handle(_ message: ClientMessage, from sink: ClientSink) {
        switch message.type {
        case "listWindows":
            Task { [weak self] in
                guard let self = self else { return }
                do {
                    let windows = try await WindowCatalog.listWindows()
                    var response: [String: Any] = ["type": "windows", "windows": windows.map(self.windowObject)]
                    if let id = self.config.sharedDisplayID, self.lock.withLock({ self.displayEnabled }),
                       let display = try? await WindowCatalog.displayObject(id: id) {
                        response["displays"] = [display]
                    }
                    self.send(response, to: sink)
                } catch {
                    self.sendError(code: "listWindowsFailed", message: String(describing: error), to: sink)
                }
            }
        case "startCapture":
            guard let source = config.captureSource(for: message) else {
                sendError(code: "displayUnavailable", message: "Capture source unavailable or not enabled on Mac", sessionId: message.sessionId, to: sink)
                return
            }
            changeCapture(source, request: message, sink: sink)
        case "stopCapture":
            changeCapture(nil, request: message, sink: sink)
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
        case "injectKey":
            handleInjectKey(message, from: sink)
        case "pointer":
            handlePointer(message, from: sink)
        case "ping":
            send(["type": "pong",
                  "ts": message.ts ?? 0,
                  "serverTs": Date().timeIntervalSince1970 * 1000], to: sink)
        case "ack":
            // v2 {v:2,type:"ack",kind:"frame",seq} and legacy
            // {type:"ack",seq} both land here; decodeControlMessage has
            // already lifted a payload-nested seq to the top level.
            if let seq = message.seq {
                lock.lock()
                guard (message.sessionId == nil || message.sessionId == captureSessionId),
                      displayOwner == nil || displayOwner == ObjectIdentifier(sink) else {
                    lock.unlock()
                    return
                }
                let sentAt = frameSentAt.removeValue(forKey: seq)
                lock.unlock()
                if let sentAt = sentAt {
                    engine.noteRTT(ms: Date().timeIntervalSince(sentAt) * 1000)
                }
            }
        case "permissions":
            send(["type": "permissions", "permissions": permissionObject()], to: sink)
        case "attachment-begin", "attachment-chunk", "attachment-complete",
             "attachment-cancel":
            handleAttachment(message, from: sink)
        case "follow-task", "unfollow-task", "set-follow-prefs":
            handleFollow(message, from: sink)
        case "listDevices":
            guard let provider = deviceListProvider else {
                sendError(code: "device_list_unavailable",
                          message: "device registry needs the signaling bridge on the Mac",
                          to: sink)
                return
            }
            provider { [weak self] object in
                guard let self = self else { return }
                guard let object = object else {
                    self.sendError(code: "device_list_failed",
                                   message: "signaling device list fetch failed",
                                   to: sink)
                    return
                }
                var reply = object
                reply["type"] = "device-list"
                reply["kind"] = "device-list"
                self.send(reply, to: sink)
            }
        case "revokeDevice":
            guard let pairingId = message.pairingId, !pairingId.isEmpty else {
                sendError(code: "badRequest",
                          message: "revokeDevice needs pairingId", to: sink)
                return
            }
            guard let provider = deviceRevokeProvider else {
                sendError(code: "device_revoke_unavailable",
                          message: "device registry needs the signaling bridge on the Mac",
                          to: sink)
                return
            }
            // selfOnly=true: a phone may revoke itself, never another
            // device; other revokes happen on the Mac (HTTP API).
            provider(pairingId, true) { [weak self] object in
                guard let self = self else { return }
                guard let object = object else {
                    self.sendError(code: "device_revoke_failed",
                                   message: "signaling device revoke failed",
                                   to: sink)
                    return
                }
                if let error = object["error"] as? String {
                    self.sendError(
                        code: error,
                        message: object["message"] as? String ?? error,
                        to: sink)
                    return
                }
                var reply = object
                reply["type"] = "device-list"
                reply["kind"] = "device-list"
                reply["revokedPairingId"] = pairingId
                self.send(reply, to: sink)
            }
        default:
            sendError(code: "unknownType", message: "unknown message type: \(message.type)", to: sink)
        }
    }

    /// Apply a decision that has already passed signature verification
    /// (ApprovalDecisionVerifier). Unverified decisions never reach here.
    /// Receipts go back through the originating sink so the guest sees
    /// approval-resolved (and injected, when text was carried) on the same
    /// channel it decided on.
    ///
    /// Scope gate (protocol v2.1): an answer/modify decision carrying
    /// text types into the frontmost app, so the caller passes
    /// allowTextInjection=false when the guest holds approve without
    /// inject. The decision itself is still recorded exactly once;
    /// only the injection side effect is withheld, and the receipt
    /// says so (ok:true, injected:false, code:forbidden_scope) —
    /// never a silent drop and never a smuggled injection.
    func applyApprovalDecision(_ decision: VerifiedApprovalDecision, from sink: ClientSink,
                               allowTextInjection: Bool = true) {
        // Closed loop gate: a decision only executes against a request
        // this host actually issued, once, in its own session, unexpired.
        let decisionText = (decision.payload["text"] as? String)
            ?? ((decision.payload["params"] as? [String: Any])?["text"] as? String)
        do {
            _ = try approvalRouter.decide(requestId: decision.requestId,
                                          sessionId: decision.sessionId,
                                          kind: decision.kind,
                                          text: decisionText)
        } catch let error as ApprovalRouter.DecideError {
            send(["type": "approval-resolved", "requestId": decision.requestId,
                  "sessionId": decision.sessionId, "decision": decision.kind,
                  "ok": false, "code": error.code,
                  "message": error.description], to: sink)
            return
        } catch {
            sendError(code: "approval_failed", message: String(describing: error), to: sink)
            return
        }
        onApprovalDecision?(decision)
        let text = (decision.payload["text"] as? String)
            ?? ((decision.payload["params"] as? [String: Any])?["text"] as? String)
        let receipt: [String: Any] = [
            "type": "approval-resolved",
            "requestId": decision.requestId,
            "sessionId": decision.sessionId,
            "decision": decision.kind,
            "ok": true,
        ]
        guard let text = text, !text.isEmpty,
              decision.kind == "answer" || decision.kind == "modify" else {
            send(receipt, to: sink)
            return
        }
        guard allowTextInjection else {
            var object = receipt
            object["injected"] = false
            object["code"] = "forbidden_scope"
            object["message"] = "decision recorded; text not injected "
                + "(guest token lacks inject scope)"
            send(object, to: sink)
            return
        }
        let pid = (decision.payload["pid"] as? NSNumber)?.int32Value
        inject(text: text, mode: decision.payload["mode"] as? String,
               submit: decision.payload["submit"] as? Bool ?? true,
               pid: pid) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                var object = receipt
                object["injected"] = true
                self.send(object, to: sink)
                self.send(["type": "injected", "ok": true,
                           "sessionId": decision.sessionId,
                           "requestId": decision.requestId], to: sink)
            case .failure(let error):
                self.sendError(code: "injectFailed", message: error.description, to: sink)
            }
        }
    }

    /// Shared by WebSocket injectText and POST /api/inject.
    func inject(text: String, mode: String?, submit: Bool, pid: Int32?,
                completion: @escaping (Result<Void, TextInjector.InjectError>) -> Void) {
        let resolvedMode = TextInjector.Mode(rawValue: mode ?? "paste") ?? .paste
        TextInjector.inject(text: text, mode: resolvedMode, submit: submit,
                            activatePID: pid, completion: completion)
    }

    // MARK: Key / pointer injection (control/injectKey, control/pointer)

    /// Scope note: guest traffic reaches here only after the inject
    /// gate in SignalingClient.handleControl (and the signaling
    /// relay's own gate); local LAN-token clients are not scope-gated,
    /// same as injectText. Validation, rate limiting and the
    /// captured-window mapping below apply to both paths.
    private func handleInjectKey(_ message: ClientMessage,
                                 from sink: ClientSink) {
        let stroke: KeyStroke
        switch KeyMap.resolve(key: message.key,
                              modifiers: message.modifiers) {
        case .success(let resolved):
            stroke = resolved
        case .failure(let error):
            sendInputError(code: "badRequest", message: error.description,
                           throttleKey: "injectKey:badRequest", to: sink)
            return
        }
        guard allowInput(.key) else {
            sendInputError(code: "rate_limited",
                           message: InputValidationError.rateLimited.description,
                           throttleKey: "injectKey:rate_limited", to: sink)
            return
        }
        // With a capture running the key goes to that window's app;
        // without one it goes to the frontmost app, like injectText
        // without a pid (the virtual keyboard stays usable before a
        // window is picked).
        let target = currentCapturedTarget()
        maybeRefreshCapturedTarget()
        InputInjector.injectKey(stroke, activatePID: target?.pid) {
            [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.send(["type": "injected", "ok": true,
                           "input": "injectKey"], to: sink)
            case .failure(let error):
                self.sendInputError(code: "injectFailed",
                                    message: error.description,
                                    throttleKey: "injectKey:injectFailed",
                                    to: sink)
            }
        }
    }

    private func handlePointer(_ message: ClientMessage,
                               from sink: ClientSink) {
        let action: PointerAction
        switch PointerAction.resolve(kind: message.pointerKind,
                                     button: message.button,
                                     dx: message.dx, dy: message.dy) {
        case .success(let resolved):
            action = resolved
        case .failure(let error):
            sendInputError(code: "badRequest", message: error.description,
                           throttleKey: "pointer:badRequest", to: sink)
            return
        }
        // Pointer deltas only mean something mapped onto the window
        // being watched; without a capture there is no safe target,
        // so refuse instead of clicking wherever the cursor sits.
        guard let target = currentCapturedTarget() else {
            sendInputError(code: "no_capture",
                           message: InputValidationError.noCapture.description,
                           throttleKey: "pointer:no_capture", to: sink)
            return
        }
        guard allowInput(action.isClick ? .pointerClick : .pointerMove)
        else {
            sendInputError(code: "rate_limited",
                           message: InputValidationError.rateLimited.description,
                           throttleKey: "pointer:rate_limited", to: sink)
            return
        }
        maybeRefreshCapturedTarget()
        // No success receipt: move/scroll arrive at 20 Hz and a reply
        // per event would flood the guest (and the relay rate bucket)
        // for zero information; the next frame is the feedback.
        InputInjector.injectPointer(action, windowFrame: target.frame,
                                    activatePID: target.pid) {
            [weak self] result in
            guard let self = self, case .failure(let error) = result
            else { return }
            self.sendInputError(code: "injectFailed",
                                message: error.description,
                                throttleKey: "pointer:injectFailed",
                                to: sink)
        }
    }

    private enum InputCategory {
        case key, pointerMove, pointerClick
    }

    private func allowInput(_ category: InputCategory) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        switch category {
        case .key: return keyLimiter.allow(now: now)
        case .pointerMove: return pointerMoveLimiter.allow(now: now)
        case .pointerClick: return pointerClickLimiter.allow(now: now)
        }
    }

    private func currentCapturedTarget() -> CapturedTarget? {
        lock.lock()
        defer { lock.unlock() }
        return capturedTarget
    }

    /// Re-read the captured window's frame/pid at most every 2 s
    /// while input arrives (the window may have been moved or resized
    /// on the Mac since startCapture). Fire-and-forget: the current
    /// event uses the cached frame, the next ones get the fresh one.
    /// A vanished window keeps the cached frame — CaptureEngine's
    /// onStopped clears the target when the stream actually dies.
    private func maybeRefreshCapturedTarget() {
        lock.lock()
        guard let target = capturedTarget,
              !capturedTargetRefreshInFlight,
              capturedTargetRefreshedAt.map({
                  Date().timeIntervalSince($0) >= 2
              }) ?? true else {
            lock.unlock()
            return
        }
        capturedTargetRefreshInFlight = true
        lock.unlock()
        Task { [weak self] in
            let window = try? await WindowCatalog.window(
                withID: target.windowID)
            guard let self = self else { return }
            self.lock.withLock {
                self.capturedTargetRefreshInFlight = false
                self.capturedTargetRefreshedAt = Date()
                if let window, self.capturedTarget?.windowID == target.windowID {
                    self.capturedTarget = CapturedTarget(windowID: target.windowID,
                        pid: window.owningApplication?.processID ?? target.pid, frame: window.frame)
                }
            }
        }
    }

    /// Error receipt throttled to one per 2 s per throttle key.
    private func sendInputError(code: String, message: String,
                                throttleKey: String, to sink: ClientSink) {
        let now = Date()
        lock.lock()
        if let last = lastInputErrorAt[throttleKey],
           now.timeIntervalSince(last) < 2 {
            lock.unlock()
            return
        }
        lastInputErrorAt[throttleKey] = now
        lock.unlock()
        sendError(code: code, message: message, to: sink)
    }

    // MARK: Protocol v2.2 attachment + follow

    private func attachmentResult(_ object: [String: Any], to sink: ClientSink) {
        var reply = object
        reply["type"] = "attachment-result"
        reply["kind"] = "attachment-result"
        send(reply, to: sink)
    }

    private func handleAttachment(_ message: ClientMessage, from sink: ClientSink) {
        let attachmentId = message.attachmentId ?? ""
        do {
            switch message.type {
            case "attachment-begin":
                try attachmentStore.begin(
                    attachmentId: attachmentId, name: message.name,
                    mime: message.mime, totalBytes: message.totalBytes,
                    count: message.count, sha256: message.sha256,
                    delivery: message.delivery, caption: message.caption,
                    sessionId: message.sessionId)
                attachmentResult(["ok": true, "attachmentId": attachmentId,
                                  "phase": "begin",
                                  "count": message.count ?? 0], to: sink)
            case "attachment-chunk":
                let received = try attachmentStore.addChunk(
                    attachmentId: attachmentId, index: message.index,
                    dataBase64: message.data)
                // No per-chunk receipt: 256 receipts would flood the
                // room; the phone paces by its own send progress and
                // the complete receipt is the verdict.
                _ = received
            case "attachment-cancel":
                attachmentStore.cancel(attachmentId: attachmentId)
                attachmentResult(["ok": true, "attachmentId": attachmentId,
                                  "phase": "cancelled"], to: sink)
            case "attachment-complete":
                let stored = try attachmentStore.complete(
                    attachmentId: attachmentId)
                deliverAttachment(stored, submit: message.submit ?? false,
                                  pid: message.pid, to: sink)
            default:
                break
            }
        } catch let error as AttachmentStore.StoreError {
            attachmentResult(["ok": false, "attachmentId": attachmentId,
                              "code": error.code,
                              "message": error.description], to: sink)
        } catch {
            attachmentResult(["ok": false, "attachmentId": attachmentId,
                              "code": "attachment_failed",
                              "message": String(describing: error)], to: sink)
        }
    }

    /// Stored screenshot -> session: paste the image itself, or
    /// inject the temp-file path as text (agent reads the file).
    /// Caption rides along as text after the image / before the path.
    /// Receipt carries only the file name, never the home path.
    private func deliverAttachment(_ stored: AttachmentStore.Stored,
                                   submit: Bool, pid: Int32?,
                                   to sink: ClientSink) {
        let receipt: [String: Any] = [
            "ok": true, "attachmentId": stored.attachmentId,
            "phase": "stored", "delivery": stored.delivery,
            "fileName": stored.fileName, "totalBytes": stored.totalBytes,
        ]
        if stored.delivery == "path" {
            let text = stored.caption.map { $0 + "\n" + stored.url.path }
                ?? stored.url.path
            inject(text: text, mode: "paste", submit: submit, pid: pid) {
                [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success:
                    self.attachmentResult(receipt, to: sink)
                case .failure(let error):
                    var failed = receipt
                    failed["ok"] = false
                    failed["code"] = "injectFailed"
                    failed["message"] = error.description
                    self.attachmentResult(failed, to: sink)
                }
            }
            return
        }
        let captionEmpty = stored.caption?.isEmpty ?? true
        TextInjector.injectImage(url: stored.url,
                                 submit: captionEmpty ? submit : false,
                                 activatePID: pid) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                var failed = receipt
                failed["ok"] = false
                failed["code"] = "injectFailed"
                failed["message"] = error.description
                self.attachmentResult(failed, to: sink)
            case .success:
                guard let caption = stored.caption, !caption.isEmpty else {
                    self.attachmentResult(receipt, to: sink)
                    return
                }
                self.inject(text: caption, mode: "paste", submit: submit,
                            pid: pid) { result in
                    switch result {
                    case .success:
                        self.attachmentResult(receipt, to: sink)
                    case .failure(let error):
                        var failed = receipt
                        failed["ok"] = false
                        failed["code"] = "injectFailed"
                        failed["message"] = error.description
                        self.attachmentResult(failed, to: sink)
                    }
                }
            }
        }
    }

    private func handleFollow(_ message: ClientMessage, from sink: ClientSink) {
        let sinkID = ObjectIdentifier(sink)
        switch message.type {
        case "follow-task":
            guard let follow = followRegistry.follow(
                sink: sinkID,
                windowID: message.windowID.map(Int.init),
                sessionId: message.sessionId, title: message.title,
                categories: message.categories) else {
                sendError(code: "follow_bad_request",
                          message: "follow-task needs windowID or sessionId and known categories",
                          to: sink)
                return
            }
            _ = follow
        case "unfollow-task":
            _ = followRegistry.unfollow(
                sink: sinkID, windowID: message.windowID.map(Int.init),
                sessionId: message.sessionId)
        case "set-follow-prefs":
            guard followRegistry.setPrefs(
                sink: sinkID, muted: message.muted,
                mutedCategories: message.mutedCategories) != nil else {
                sendError(code: "follow_bad_request",
                          message: "unknown follow category", to: sink)
                return
            }
        default:
            break
        }
        let prefs = followRegistry.prefs(for: sinkID)
        send(["type": "follow-result", "kind": "follow-result", "ok": true,
              "follows": followRegistry.follows(for: sinkID)
                .map { $0.wireObject() },
              "muted": prefs.muted,
              "mutedCategories": prefs.mutedCategories.sorted()], to: sink)
    }

    // MARK: Frame broadcast

    private func broadcast(_ frame: CapturedFrame) {
        // Unified v2 frame header (bridge-protocol-v2 §二); tsMs mirrors
        // ts for pre-v2 readers.
        var header: [String: Any] = [
            "v": 2,
            "type": "frame",
            "kind": "jpeg",
            "id": "frame-\(frame.seq)",
            "windowID": Int(frame.windowID),
            "seq": Int(frame.seq),
            "width": frame.width,
            "height": frame.height,
            "ts": frame.timestampMs,
            "tsMs": frame.timestampMs,
            "quality": frame.quality,
            "fps": frame.fps,
            "bytes": frame.jpeg.count,
            "heartbeat": frame.isHeartbeat,
        ]
        header["sessionId"] = frame.sessionId
        if let displayID = frame.displayID {
            header["displayID"] = Int(displayID)
            header.removeValue(forKey: "windowID")
        }
        guard let packed = FrameEnvelope.pack(header: header, jpeg: frame.jpeg) else { return }

        lock.lock()
        guard frame.revision == captureRevision, frame.sessionId == captureSessionId, (frame.displayID != nil) == (displayOwner != nil) else {
            lock.unlock()
            return
        }
        let isFirstFrame = firstFrameAt == nil
        if isFirstFrame { firstFrameAt = Date() }
        frameBytesWindow.append(frame.jpeg.count)
        if frameBytesWindow.count > 30 { frameBytesWindow.removeFirst() }
        frameTimesWindow.append(Date())
        if frameTimesWindow.count > 30 { frameTimesWindow.removeFirst() }
        if !frame.isHeartbeat {
            encodeMsWindow.append(frame.encodeMs)
            if encodeMsWindow.count > 30 { encodeMsWindow.removeFirst() }
        }
        frameSentAt[frame.seq] = Date()
        if frameSentAt.count > 64 {
            // Keep only the newest entries; acks for older frames are useless.
            let cutoff = frame.seq > 64 ? frame.seq - 64 : 0
            frameSentAt = frameSentAt.filter { $0.key > cutoff }
        }
        let targets = sinks.compactMap { id, weakSink in
            displayOwner == nil || displayOwner == id ? weakSink.value : nil
        }
        framesSinceStats += 1
        // Stats cadence is time-based, not only frame-count-based: the
        // old every-30-frames rule meant a static window (0.5 fps
        // heartbeat) reported stats once a minute and the phone pill
        // looked frozen. First frame reports immediately so
        // firstFrameLatencyMs shows up right away.
        let statsDue = lastStatsAt.map { Date().timeIntervalSince($0) >= 1.0 } ?? true
        let sendStats = isFirstFrame || framesSinceStats >= 30 || statsDue
        if sendStats {
            framesSinceStats = 0
            lastStatsAt = Date()
        }
        lock.unlock()

        for target in targets { target.sendBinary(packed) }
        if sendStats {
            let settings = engine.currentSettings
            lock.lock()
            let window = frameBytesWindow
            let times = frameTimesWindow
            let encodes = encodeMsWindow
            let firstFrameMs = (captureStartedAt != nil && firstFrameAt != nil)
                ? firstFrameAt!.timeIntervalSince(captureStartedAt!) * 1000 : nil
            lock.unlock()
            let avgBytes = window.isEmpty ? 0 : window.reduce(0, +) / window.count
            // Delivered fps from frame timestamps, not the capture
            // setting: a static heartbeat stream delivers 0.5 fps while
            // settings.fps says 15, and the old formula overstated its
            // bitrate 30x (3596 kbps reported vs ~120 kbps actual).
            let span = (times.count > 1 && times.last != nil && times.first != nil)
                ? times.last!.timeIntervalSince(times.first!) : 0
            let actualFps = span > 0 ? Double(times.count - 1) / span : settings.fps
            let avgEncodeMs = encodes.isEmpty ? 0 : encodes.reduce(0, +) / Double(encodes.count)
            var stats: [String: Any] = ["type": "stats",
                                        "fps": settings.fps,
                                        "actualFps": actualFps,
                                        "quality": settings.quality,
                                        "scale": settings.scale,
                                        "seq": Int(frame.seq),
                                        "avgFrameBytes": avgBytes,
                                        "avgEncodeMs": avgEncodeMs,
                                        "estBitrateKbps": Double(avgBytes) * actualFps * 8 / 1000,
                                        "heartbeat": frame.isHeartbeat]
            if let firstFrameMs = firstFrameMs {
                stats["firstFrameLatencyMs"] = firstFrameMs
            }
            stats["sessionId"] = frame.sessionId
            for target in targets { send(stats, to: target) }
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

    /// Stamp the unified v2 fields onto an outbound text object while
    /// keeping the legacy top-level fields local readers already parse:
    /// {v:2, type:<legacy>, kind:<legacy>, id, ts, sessionId?, payload:{…},
    ///  …legacy fields}. The signaling bridge re-wraps this into the
    /// strict v2 type enum (status/approval/error) for the room channel.
    static func stampedV2(_ object: [String: Any]) -> [String: Any] {
        var out = object
        let kind = (object["kind"] as? String) ?? (object["type"] as? String) ?? "notice"
        out["v"] = 2
        out["kind"] = kind
        if out["id"] == nil { out["id"] = UUID().uuidString }
        if out["ts"] == nil { out["ts"] = Date().timeIntervalSince1970 * 1000 }
        if out["payload"] == nil { out["payload"] = object }
        return out
    }

    private func send(_ object: [String: Any], to sink: ClientSink) {
        if let data = JSONWire.encodeObject(Self.stampedV2(object)) {
            sink.sendText(data)
        }
    }

    private func broadcastText(_ object: [String: Any]) {
        guard let data = JSONWire.encodeObject(Self.stampedV2(object)) else { return }
        lock.lock()
        let targets = sinks.values.compactMap { $0.value }
        lock.unlock()
        for target in targets { target.sendText(data) }
    }

    private func sendError(code: String, message: String, sessionId: String? = nil, to sink: ClientSink) {
        var error: [String: Any] = ["type": "error", "code": code, "message": message]
        if let sessionId { error["sessionId"] = sessionId }
        send(error, to: sink)
    }
}
