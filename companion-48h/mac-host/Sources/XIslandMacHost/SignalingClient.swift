import Foundation

/// Signaling bridge (bridge-protocol-v2 §四): joins the pairing room on
/// the signaling service as host and ferries the three message classes
/// between the guest PWA and HostCore:
///
///   guest -> host   control (listWindows/startCapture/stopCapture/
///                   injectText/…), signed approval decisions, frame acks
///   host -> guest   window list / status / approval receipts (text sink),
///                   captured frames re-chunked as frame-chunk (binary sink)
///
/// Room convention (signaling/server.mjs): WS /v1/rooms/<roomId>/ws with
/// `Authorization: Bearer <hostToken>`; the service answers `welcome`,
/// relays `peer-joined`/`peer-left`, acks deliveries, and closes with
/// 4001 (replaced) / 4002 (session expired) / 4003 (pairing cancelled).
///
/// Wire shape is the unified v2 envelope. The currently deployed room
/// service only relays {type:"signal"|"status", kind:<whitelist>} and
/// rejects v2 types with invalid_message/invalid_kind; when that happens
/// this client switches to wrapping the same v2 envelope as the payload
/// of a whitelisted outer message (frame-chunk rides signal/renegotiate,
/// the only channel whose 64KB cap fits a chunk) and resends the rejected
/// message once. Once the service whitelists v2 kinds, no wrapping occurs.
final class SignalingClient: NSObject {
    /// Raw JPEG bytes per chunk: base64 of 32KB is ~43.7KB, so the whole
    /// JSON message stays under the 48KB single-chunk budget and the
    /// room service's 64KB WebSocket cap.
    static let chunkRawBytes = 32 * 1024
    static let maxChunkMessageBytes = 48 * 1024
    /// Degraded-channel frame pacing is ack-driven (see AckPacer):
    /// starts at 5 fps, tightens toward 10 fps on fast acks, backs
    /// off to the old 2.5 fps trickle on slow/lost acks, and always
    /// respects the 25 chunks/s budget under the room bucket.

    private let config: HostConfig
    private let core: HostCore
    private let approvalVerifier: ApprovalDecisionVerifier?
    /// Pairing-bound keys: HS256 derived from the QR token at startup;
    /// the Ed25519 device key is registered here once pairing status /
    /// welcome reveals it.
    private let pairingKeyProvider: PairingApprovalKeyProvider?
    private let queue = DispatchQueue(label: "xisland.machost.signaling")
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var generation = 0
    private var disconnectHandledGeneration = -1
    private var stopped = false
    private var fatal = false
    private var connected = false
    private var peerPresent = false
    private var reconnectAttempt = 0
    private var legacyWrap = false
    private var webrtcNoticeSent = false
    private var scopeFrameNoticeSent = false
    /// Guest scope grant reported by the signaling server (welcome /
    /// peer-joined / pairing status / server-stamped relay envelope).
    /// Nil until known; effectiveGuestScopes downgrades unknown to
    /// view-only (protocol v2.1 legacy rule).
    private var serverGuestScopes: GuestScopes?

    /// Scopes enforced for this room's guest: server grant intersected
    /// with the operator --guest-scopes cap; cap alone restores scopes
    /// against a pre-v2.1 server; neither known = view-only.
    var effectiveGuestScopes: GuestScopes {
        switch (serverGuestScopes, config.guestScopeCap) {
        case let (server?, cap?): return server.intersection(cap)
        case let (server?, nil): return server
        case let (nil, cap?): return cap
        case (nil, nil): return .legacyMinimal
        }
    }

    /// Record a server-reported grant. Only ever called with objects
    /// that came from the signaling server itself (welcome, peer-joined,
    /// pairing status, or the outermost relay envelope whose
    /// guestScopes stamp the server overwrites) — never with
    /// guest-controlled payload, where the field could be forged.
    private func noteGuestScopes(from object: [String: Any]) {
        guard let parsed = GuestScopes.parse(wire: object["guestScopes"]) else { return }
        if serverGuestScopes != parsed {
            serverGuestScopes = parsed
            Self.log("guest scopes: \(effectiveGuestScopes.description) "
                     + "(server grant \(parsed.description))")
        }
    }

    /// Scope gate with audit trail: denial is logged (action + required
    /// + granted, never payload/token) and answered with
    /// forbidden_scope so the guest UI can explain, not silently dropped.
    private func scopeAllowed(_ required: GuestScopes, action: String,
                              sessionId: String?) -> Bool {
        let granted = effectiveGuestScopes
        if granted.isSuperset(of: required) { return true }
        Self.log("scope_denied action=\(action) "
                 + "required=\(required.description) granted=\(granted.description)")
        sendError(code: "forbidden_scope",
                  message: "\(action) requires guest scope \(required.description) "
                      + "(granted: \(granted.description))",
                  sessionId: sessionId)
        return false
    }
    /// Ack-driven pacing state for the frame-chunk path. Only ever
    /// touched on `queue` (sendBinary / ack routing / lifecycle).
    private var ackPacer = AckPacer()
    /// Pacing-log throttle: last interval actually logged and when
    /// (monotonic seconds), so interval drift logs at most ~1/5 s.
    private var lastLoggedPacerInterval: Double?
    private var lastPacerLogAt: Double = 0
    private var pendingChunkSends = 0
    private var pacedSession: String?
    private var recentOutbound: [String: [String: Any]] = [:]
    private var recentOutboundOrder: [String] = []
    /// Optional WebRTC media session. Non-nil only when WebRTC was
    /// compiled in (XISLAND_WEBRTC=1 build) *and* enabled at runtime
    /// (same variable at launch); otherwise SDP/ICE keep getting the
    /// webrtc-unsupported notice and frames ride frame-chunk.
    private var webrtc: WebRTCSession?
    private var guestConnection: String?
    private var peerRevision = 0
    private var lastDataChannelFrameAt: Date?

    init(config: HostConfig, core: HostCore,
         approvalVerifier: ApprovalDecisionVerifier?,
         pairingKeyProvider: PairingApprovalKeyProvider? = nil) {
        self.config = config
        self.core = core
        self.approvalVerifier = approvalVerifier
        self.pairingKeyProvider = pairingKeyProvider
        super.init()
        // Device registry (v2.2): signaling owns pairings, this host
        // authenticates with its host token. Installed even before
        // the room connects; fetches fail honestly when unreachable.
        core.deviceListProvider = { [weak self] completion in
            guard let self = self else { completion(nil); return }
            self.fetchDevices(completion: completion)
        }
        core.deviceRevokeProvider = { [weak self] pairingId, selfOnly, completion in
            guard let self = self else { completion(nil); return }
            self.revokeDevice(pairingId: pairingId, selfOnly: selfOnly,
                              completion: completion)
        }
    }

    // 配对的同一设备也可以打开第二个页面。新页面必须重新选择整屏。
    private func detachGuest() {
        peerPresent = false
        peerRevision &+= 1
        guestConnection = nil
        core.endDisplay(for: self)
        core.onCapturedPixelBuffer = nil
        ackPacer.reset()
        pacedSession = nil
        pendingChunkSends = 0
        lastDataChannelFrameAt = nil
        recentOutbound.removeAll()
        recentOutboundOrder.removeAll()
        webrtc?.close()
        webrtc = nil
    }

    private func attachGuest(_ info: [String: Any]) {
        detachGuest()
        peerPresent = true
        guestConnection = info["guestConnection"] as? String
        guard WebRTCGate.isEnabled, effectiveGuestScopes.contains(.view) else { return }
        // 开启整屏的进程使用带会话的帧，不能在无标识的视频轨上残留上一屏。
        let rtc = WebRTCSession(iceServerURLs: WebRTCGate.iceServerURLs(), maxWidth: config.maxWidth,
                                fps: config.initialFPS, videoEnabled: config.sharedDisplayID == nil)
        webrtc = rtc
        wireWebRTC(rtc)
        if config.sharedDisplayID == nil {
            core.onCapturedPixelBuffer = { [weak self, weak rtc] buffer, pts, session in
                guard let self, self.core.allowsFrame(session: session, for: self) else { return }
                rtc?.push(pixelBuffer: buffer, presentationTime: pts)
            }
        }
        rtc.startAsOfferer()
    }

    private func wireWebRTC(_ webrtc: WebRTCSession) {
        let revision = peerRevision
        Self.log("WebRTC media enabled (direct only, no relay provisioned; "
                 + "frame-chunk remains the fallback)")
        webrtc.onSignal = { [weak self] kind, payload in
            guard let self = self else { return }
            self.queue.async {
                guard self.peerPresent, self.peerRevision == revision else { return }
                self.sendRoomSignal(kind: kind, payload: payload)
            }
        }
        webrtc.onDataChannelText = { [weak self] text in
            guard let self = self else { return }
            self.queue.async {
                guard self.peerPresent, self.connected, self.peerRevision == revision else { return }
                self.handleDataChannelText(text)
            }
        }
        webrtc.onDataChannelOpen = { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                guard self.peerPresent, self.connected, self.peerRevision == revision else { return }
                // Hello over the DataChannel itself so the PWA sees
                // the direct path carry app traffic, not just media.
                if let data = JSONWire.encodeObject(
                        HostCore.stampedV2(self.core.helloObject())),
                   let text = String(data: data, encoding: .utf8) {
                    _ = self.webrtc?.sendDataChannelText(text)
                }
                self.core.replayPendingApprovals(to: self)
            }
        }
        webrtc.onMediaStateChange = { connected in
            Self.log(connected
                ? "WebRTC media connected; frame-chunk relay paused"
                : "WebRTC media down; frame-chunk relay resumed")
        }
    }

    /// Outbound SDP/ICE over the room relay. Signal messages are
    /// never wrapped, queued or cached: a stale offer is worse than
    /// none, and a fresh one is sent on the next peer-joined.
    private func sendRoomSignal(kind: String, payload: [String: Any]) {
        guard connected, peerPresent, let task = task,
              let data = JSONWire.encodeObject(
                WebRTCSignal.envelope(kind: kind, payload: payload)),
              let text = String(data: data, encoding: .utf8) else {
            Self.log("dropping outbound \(kind): guest not in room")
            return
        }
        task.send(.string(text)) { error in
            if let error = error {
                Self.log("signal send failed: \(error.localizedDescription)")
            }
        }
    }

    /// App messages arriving on the DataChannel go through the exact
    /// same routing — and the same approval signature verification —
    /// as room messages. Room-lifecycle types are not accepted here:
    /// a DataChannel peer cannot fake welcome/peer-joined/signal.
    private func handleDataChannelText(_ text: String) {
        guard let object = (try? JSONSerialization.jsonObject(
                with: Data(text.utf8))) as? [String: Any] else {
            Self.log("dropping non-JSON DataChannel message")
            return
        }
        let type = object["type"] as? String ?? ""
        guard !["welcome", "peer-joined", "peer-left", "signal",
                "pong"].contains(type) else {
            Self.log("dropping room-lifecycle type \(type) from DataChannel")
            return
        }
        // DataChannel traffic is guest-controlled end to end: a
        // guestScopes field here is a claim, not a server stamp, and
        // must never widen the grant (see noteGuestScopes).
        route(object, transport: .dataChannel)
    }

    // MARK: Lifecycle

    func start() {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard self.config.signalingEnabled else {
                Self.log("signaling not configured; bridge disabled")
                return
            }
            if let cap = self.config.guestScopeCap {
                Self.log("guest scope cap from --guest-scopes: \(cap.description) "
                         + "(intersects with the signaling grant)")
            } else {
                Self.log("guest scopes from signaling grant; unknown grant "
                         + "downgrades to \(GuestScopes.legacyMinimal.description)")
            }
            self.core.register(self)
            self.connect()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.stopped = true
            self.webrtc?.close()
            self.core.onCapturedPixelBuffer = nil
            self.generation += 1
            self.task?.cancel(with: .goingAway, reason: nil)
            self.task = nil
            self.session?.invalidateAndCancel()
            self.session = nil
            self.connected = false
            self.peerPresent = false
            self.ackPacer.reset()
            self.core.unregister(self)
        }
    }

    private func connect() {
        guard !stopped, !fatal else { return }
        guard let base = config.signalingURL, let roomID = config.roomID,
              let hostToken = config.hostToken,
              let url = Self.roomURL(base: base, roomID: roomID) else {
            Self.log("invalid signaling configuration; bridge disabled")
            fatal = true
            return
        }
        generation += 1
        let gen = generation
        var request = URLRequest(url: url)
        // Header auth (the service also accepts ?token= for browsers);
        // keeping the token out of the URL keeps it out of logs.
        request.setValue("Bearer \(hostToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        let session = URLSession(configuration: .default,
                                 delegate: self, delegateQueue: delegateQueue)
        self.session = session
        let task = session.webSocketTask(with: request)
        self.task = task
        connected = false
        peerPresent = false
        webrtcNoticeSent = false
        Self.log("joining signaling room \(roomID) at \(url.scheme ?? "?")://\(url.host ?? "?")")
        task.resume()
        receiveLoop(task: task, generation: gen)
        schedulePing(task: task, generation: gen)
    }

    private func receiveLoop(task: URLSessionWebSocketTask, generation gen: Int) {
        task.receive { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                guard self.task === task, gen == self.generation,
                      self.disconnectHandledGeneration != gen, !self.stopped else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self.handleIncoming(Data(text.utf8))
                    case .data(let data):
                        self.handleIncoming(data)
                    @unknown default:
                        break
                    }
                    self.receiveLoop(task: task, generation: gen)
                case .failure(let error):
                    self.handleDisconnect(generation: gen,
                                          reason: "receive failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func schedulePing(task: URLSessionWebSocketTask, generation gen: Int) {
        queue.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self = self, gen == self.generation, !self.stopped,
                  self.task === task else { return }
            task.sendPing { [weak self] error in
                guard let self = self, let error = error else { return }
                self.queue.async {
                    self.handleDisconnect(generation: gen,
                                          reason: "ping failed: \(error.localizedDescription)")
                }
            }
            self.schedulePing(task: task, generation: gen)
        }
    }

    /// Idempotent per connection generation: receive failure, ping
    /// failure and the delegate close callback can all fire for one drop.
    private func handleDisconnect(generation gen: Int, reason: String) {
        guard gen == generation, disconnectHandledGeneration != gen else { return }
        disconnectHandledGeneration = gen
        connected = false
        detachGuest()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        if stopped || fatal {
            Self.log("signaling disconnected (\(reason)); not reconnecting")
            return
        }
        let delay = min(30.0, pow(2.0, Double(reconnectAttempt)))
            + Double.random(in: 0...0.5)
        reconnectAttempt += 1
        Self.log("signaling disconnected (\(reason)); reconnecting in \(String(format: "%.1f", delay))s")
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, !self.stopped, !self.fatal,
                  gen == self.generation else { return }
            self.connect()
        }
    }

    // MARK: Room URL

    /// Normalize --signaling into the room WebSocket URL: http->ws,
    /// https->wss, and append /v1/rooms/<room>/ws unless the operator
    /// already pasted a full room path.
    static func roomURL(base: String, roomID: String) -> URL? {
        guard var components = URLComponents(string: base),
              let scheme = components.scheme?.lowercased(),
              components.host != nil else { return nil }
        switch scheme {
        case "http": components.scheme = "ws"
        case "https": components.scheme = "wss"
        case "ws", "wss": break
        default: return nil
        }
        let path = components.percentEncodedPath
        if !path.contains("/v1/rooms/") {
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            let room = roomID.addingPercentEncoding(
                withAllowedCharacters: CharacterSet.urlPathAllowed
                    .subtracting(CharacterSet(charactersIn: "/"))) ?? roomID
            components.percentEncodedPath = trimmed + "/v1/rooms/" + room + "/ws"
        }
        components.query = nil
        return components.url
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("[signaling] \(message)\n".utf8))
    }

    /// Monotonic seconds for AckPacer's injected clock; wall-clock
    /// jumps must not stretch or compress pacing intervals.
    private static func monotonicNow() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    /// Log pacing-interval drift, throttled: only when the interval
    /// moved at least 25 ms from the last logged value and at least
    /// 5 s passed since that log. Unlogged drift keeps accumulating
    /// against the last logged value, so slow ramps still surface.
    private func logPacerIntervalIfNeeded(now: Double) {
        let interval = ackPacer.interval
        if let logged = lastLoggedPacerInterval {
            guard abs(interval - logged) >= 0.025,
                  now - lastPacerLogAt >= 5 else { return }
        }
        lastLoggedPacerInterval = interval
        lastPacerLogAt = now
        let rtt = ackPacer.rttEWMA.map {
            String(format: "%.0f", $0 * 1000)
        } ?? "n/a"
        Self.log("frame pacing interval \(String(format: "%.0f", interval * 1000))ms "
                 + "(~\(String(format: "%.1f", 1.0 / interval))fps, "
                 + "ack RTT EWMA \(rtt)ms, inFlight \(ackPacer.inFlightCount))")
    }
}

// MARK: - URLSessionWebSocketDelegate

extension SignalingClient: URLSessionWebSocketDelegate {
    func urlSession(_ session: URLSession,
                    webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        queue.async { [weak self] in
            guard let self = self, self.task === webSocketTask else { return }
            self.connected = true
            Self.log("signaling socket open; waiting for welcome")
        }
    }

    func urlSession(_ session: URLSession,
                    webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
                    reason: Data?) {
        queue.async { [weak self] in
            guard let self = self, self.task === webSocketTask else { return }
            let code = closeCode.rawValue
            // 4001 replaced by a newer host connection (reconnecting
            // would fight it), 4002 session expired, 4003 pairing
            // cancelled: all need a fresh pairing, not a retry loop.
            if code == 4001 || code == 4002 || code == 4003 {
                self.fatal = true
            }
            self.handleDisconnect(generation: self.generation,
                                  reason: "closed with code \(code)")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        queue.async { [weak self] in
            guard let self = self, self.task === task else { return }
            if let http = task.response as? HTTPURLResponse,
               [401, 404, 410].contains(http.statusCode) {
                // Bad host token / unknown room / expired session:
                // retrying with the same credentials cannot succeed.
                self.fatal = true
                self.handleDisconnect(generation: self.generation,
                                      reason: "upgrade rejected HTTP \(http.statusCode)")
                return
            }
            if let error = error {
                self.handleDisconnect(generation: self.generation,
                                      reason: "task failed: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Inbound routing (guest -> host)

extension SignalingClient {
    /// Which wire a guest message arrived on. Only the room relay
    /// carries a server-asserted guestScopes stamp; DataChannel
    /// messages are guest-controlled and their scope fields are ignored.
    enum Transport {
        case room
        case dataChannel
    }

    private func handleIncoming(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data))
                as? [String: Any] else {
            Self.log("dropping non-JSON signaling message")
            return
        }
        route(object, transport: .room)
    }

    private func route(_ object: [String: Any], transport: Transport,
                       outermost: Bool = true) {
        let type = object["type"] as? String ?? ""
        let kind = object["kind"] as? String ?? ""
        let payload = object["payload"] as? [String: Any]
        // Server-asserted scope stamp: outermost room envelope only.
        // A wrapped v2 payload is guest-controlled; its guestScopes
        // field (if any) is forged by construction and ignored.
        if transport == .room && outermost {
            noteGuestScopes(from: object)
        }

        switch type {
        case "welcome":
            connected = true
            reconnectAttempt = 0
            peerPresent = (object["peerPresent"] as? Bool) ?? false
            Self.log("in room as host; guest \(peerPresent ? "present" : "not present yet")")
            registerDevice(from: object)
            fetchPairingStatus()
            if peerPresent {
                attachGuest(object)
                core.sendHello(to: self)
                core.replayPendingApprovals(to: self)
            }
            return
        case "peer-joined":
            registerDevice(from: object)
            fetchPairingStatus()
            attachGuest(object)
            core.sendHello(to: self)
            core.replayPendingApprovals(to: self)
            return
        case "peer-left":
            detachGuest()
            return
        case "pong":
            return
        case "error":
            handleServerError(object)
            return
        case "ack":
            // Frame ack (v2 or legacy) drives RTT adaptation; the room
            // service's delivery ack {delivered,queued,id} has no seq
            // and is not a frame ack.
            if let seq = Self.ackSeq(from: object),
               (object["sessionId"] as? String).map({ core.allowsFrame(session: $0, for: self) }) ?? true,
               scopeAllowed(.view, action: "ack/frame",
                            sessionId: object["sessionId"] as? String) {
                // Feed the pacer first (unknown seqs — DataChannel
                // frames, pruned timeouts — are ignored there), then
                // HostCore's RTT adaptation as before.
                let now = Self.monotonicNow()
                if ackPacer.recordAck(seq: seq, now: now) {
                    logPacerIntervalIfNeeded(now: now)
                }
                core.handle(ClientMessage(type: "ack", sessionId: object["sessionId"] as? String, seq: seq), from: self)
            }
            return
        case "signal":
            if let payload = payload, (payload["v"] as? NSNumber)?.intValue == 2 {
                route(payload, transport: transport, outermost: false) // wrapped v2 envelope
            } else if !scopeAllowed(.view, action: "signal/\(kind)",
                                    sessionId: object["sessionId"] as? String) {
                return
            } else if let webrtc = webrtc, WebRTCSignal.kinds.contains(kind) {
                webrtc.handleSignal(kind: kind, payload: payload ?? [:])
            } else {
                noteWebRTCUnsupported(kind: kind)
            }
            return
        case "status":
            if let payload = payload {
                if (payload["v"] as? NSNumber)?.intValue == 2 {
                    route(payload, transport: transport, outermost: false)
                } else if kind == "approval-result" {
                    handleApprovalPayload(payload,
                                          outerSessionId: object["sessionId"] as? String)
                } else {
                    routeAppMessage(payload)
                }
            }
            return
        case "control":
            // Fields live in payload normally, but the PWA room-degraded
            // form puts them on the envelope itself; merge both.
            var fields = object
            if let payload = payload {
                for (key, value) in payload { fields[key] = value }
            }
            handleControl(kind: kind, payload: fields,
                          sessionId: object["sessionId"] as? String)
            return
        case "approval":
            if let payload = payload {
                handleApprovalPayload(payload,
                                      outerSessionId: object["sessionId"] as? String)
            } else {
                sendError(code: "approval_malformed",
                          message: "approval message needs a signed-envelope payload",
                          sessionId: object["sessionId"] as? String)
            }
            return
        default:
            // Legacy direct shapes: {type:"listWindows",…},
            // {type:"approval-decision",…}, app messages {kind:"text",…}.
            if type == "approval-decision" || kind == "approval-decision" {
                handleApprovalPayload(object,
                                      outerSessionId: object["sessionId"] as? String)
            } else if !kind.isEmpty, type.isEmpty || type == kind {
                routeAppMessage(object)
            } else if let data = JSONWire.encodeObject(object),
                      let message = JSONWire.decodeControlMessage(data) {
                if scopeAllowed(GuestScopes.required(forControlKind: message.type),
                                action: "control/\(message.type)",
                                sessionId: object["sessionId"] as? String) {
                    core.handle(message, from: self)
                }
            } else {
                sendError(code: "unknown_message",
                          message: "unrecognized signaling message type: \(type)",
                          sessionId: object["sessionId"] as? String)
            }
        }
    }

    /// Frame-ack seq from either shape; nil for delivery acks.
    static func ackSeq(from object: [String: Any]) -> UInt64? {
        if object["delivered"] != nil || object["queued"] != nil { return nil }
        if let seq = (object["seq"] as? NSNumber)?.uint64Value { return seq }
        if let payload = object["payload"] as? [String: Any],
           let seq = (payload["seq"] as? NSNumber)?.uint64Value { return seq }
        return nil
    }

    private func handleServerError(_ object: [String: Any]) {
        let code = object["code"] as? String ?? "unknown"
        let message = object["message"] as? String ?? ""
        switch code {
        case "invalid_message", "invalid_kind":
            // Deployed room service does not whitelist v2 yet: wrap from
            // now on and resend the rejected message once, wrapped.
            if !legacyWrap {
                legacyWrap = true
                Self.log("room service rejected v2 envelope (\(code)); switching to wrapped transport")
            }
            if let id = object["id"] as? String,
               let envelope = recentOutbound[id] {
                sendEnvelope(envelope, alreadyWrappedRetry: true)
            }
        case "peer_offline":
            detachGuest()
            Self.log("guest offline; dropping outbound until peer-joined")
        case "rate_limited":
            // Explicit bucket signal: jump pacing to its slowest
            // interval now; acks walk it back down if warranted.
            ackPacer.noteRateLimited()
            logPacerIntervalIfNeeded(now: Self.monotonicNow())
            Self.log("room service rate limit hit; frame pacing backed off to cap")
        default:
            Self.log("room service error \(code): \(message)")
        }
    }

    /// Register device public key / fingerprint when a message carries
    /// them (welcome may grow a device field; pairing status has it now).
    private func registerDevice(from object: [String: Any]) {
        // Scope grant rides the same server objects (welcome /
        // peer-joined / pairing status); record it even when no
        // approval key provider is configured.
        noteGuestScopes(from: object)
        guard let provider = pairingKeyProvider,
              let device = object["device"] as? [String: Any] else { return }
        let registered = provider.registerDevice(
            publicKey: device["publicKey"] as? String,
            fingerprint: device["fingerprint"] as? String)
        Self.log(registered
            ? "device Ed25519 public key registered for approval verification"
            : "device public key present but not parseable as Ed25519 (HS256 path still available)")
    }

    /// GET /v1/pairings/<id> with the host token: the redeemed device's
    /// publicKey + fingerprint live there. Best-effort and idempotent;
    /// failure only means Ed25519 decisions cannot verify yet.
    private func fetchPairingStatus() {
        guard pairingKeyProvider != nil,
              let base = config.signalingURL,
              let pairingID = config.pairingID,
              let hostToken = config.hostToken,
              let url = Self.pairingStatusURL(base: base, pairingID: pairingID)
        else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(hostToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                Self.log("pairing status fetch failed: \(error.localizedDescription)")
                return
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data = data,
                  let object = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any] else {
                Self.log("pairing status fetch returned no usable device info")
                return
            }
            self.queue.async { self.registerDevice(from: object) }
        }.resume()
    }

    /// http(s) counterpart of roomURL for the pairing-status endpoint.
    static func pairingStatusURL(base: String, pairingID: String) -> URL? {
        guard var components = URLComponents(string: base),
              let scheme = components.scheme?.lowercased(),
              components.host != nil else { return nil }
        switch scheme {
        case "ws": components.scheme = "http"
        case "wss": components.scheme = "https"
        case "http", "https": break
        default: return nil
        }
        var path = components.percentEncodedPath
        if let roomRange = path.range(of: "/v1/rooms/") {
            path = String(path[..<roomRange.lowerBound])
        }
        if path.hasSuffix("/") { path = String(path.dropLast()) }
        let id = pairingID.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.urlPathAllowed
                .subtracting(CharacterSet(charactersIn: "/"))) ?? pairingID
        components.percentEncodedPath = path + "/v1/pairings/" + id
        components.query = nil
        return components.url
    }

    /// Signaling HTTP API URL for a path under the service root
    /// (same base derivation as pairingStatusURL).
    static func signalingAPIURL(base: String, path: String) -> URL? {
        guard var components = URLComponents(string: base),
              let scheme = components.scheme?.lowercased(),
              components.host != nil else { return nil }
        switch scheme {
        case "ws": components.scheme = "http"
        case "wss": components.scheme = "https"
        case "http", "https": break
        default: return nil
        }
        var root = components.percentEncodedPath
        if let roomRange = root.range(of: "/v1/rooms/") {
            root = String(root[..<roomRange.lowerBound])
        }
        if root.hasSuffix("/") { root = String(root.dropLast()) }
        components.percentEncodedPath = root + path
        components.query = nil
        return components.url
    }

    private func signalingRequest(path: String, method: String) -> URLRequest? {
        guard let base = config.signalingURL, let hostToken = config.hostToken,
              let url = Self.signalingAPIURL(base: base, path: path)
        else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(hostToken)",
                         forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        return request
    }

    /// GET /v1/devices with the host token; marks this host's own
    /// pairing as current for the phone UI. Completion on `queue`.
    func fetchDevices(completion: @escaping ([String: Any]?) -> Void) {
        guard let request = signalingRequest(path: "/v1/devices",
                                             method: "GET") else {
            completion(nil)
            return
        }
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            guard let self = self else { completion(nil); return }
            self.queue.async {
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 200, let data = data,
                      var object = (try? JSONSerialization.jsonObject(with: data))
                        as? [String: Any] else {
                    completion(nil)
                    return
                }
                if var devices = object["devices"] as? [[String: Any]] {
                    for index in devices.indices {
                        devices[index]["isCurrent"] =
                            (devices[index]["pairingId"] as? String)
                                == self.config.pairingID
                    }
                    object["devices"] = devices
                }
                completion(object)
            }
        }.resume()
    }

    /// POST /v1/devices/<id>/revoke. selfOnly (phone-originated)
    /// refuses any target but this pairing; the local HTTP API
    /// passes selfOnly=false and may revoke any device of this host.
    func revokeDevice(pairingId: String, selfOnly: Bool,
                      completion: @escaping ([String: Any]?) -> Void) {
        if selfOnly && pairingId != config.pairingID {
            completion(["error": "forbidden_device_revoke",
                        "message": "phone can only revoke itself; revoke other devices on the Mac"])
            return
        }
        let id = pairingId.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.urlPathAllowed
                .subtracting(CharacterSet(charactersIn: "/"))) ?? pairingId
        guard let request = signalingRequest(
            path: "/v1/devices/" + id + "/revoke", method: "POST") else {
            completion(nil)
            return
        }
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            guard let self = self else { completion(nil); return }
            self.queue.async {
                guard let http = response as? HTTPURLResponse,
                      let data = data,
                      let object = (try? JSONSerialization.jsonObject(with: data))
                        as? [String: Any] else {
                    completion(nil)
                    return
                }
                if http.statusCode == 200 {
                    completion(object)
                } else if http.statusCode == 404 {
                    completion(["error": "device_not_found",
                                "message": "device not found for this host"])
                } else {
                    completion(nil)
                }
            }
        }.resume()
    }

    private func noteWebRTCUnsupported(kind: String) {
        Self.log("ignoring WebRTC signaling kind \(kind): WebRTC disabled "
                 + "(build and launch with XISLAND_WEBRTC=1 to enable)")
        guard !webrtcNoticeSent else { return }
        webrtcNoticeSent = true
        sendEnvelope(Self.envelope(type: "status", kind: "notice",
                                   sessionId: core.currentCaptureSessionId(),
                                   payload: ["kind": "webrtc-unsupported",
                                             "message": "host WebRTC is disabled; streaming frame-chunk"]))
    }

    /// Guest control kinds from bridge-protocol-v2 §四 plus the PWA's
    /// app-level kinds. Unknown kinds get an error, never silent drops.
    /// Scope gate first (v2.1): view for window/capture/hello kinds,
    /// inject for text kinds, inject for anything unrecognized.
    private func handleControl(kind: String, payload: [String: Any],
                               sessionId: String?) {
        guard scopeAllowed(GuestScopes.required(forControlKind: kind),
                           action: "control/\(kind)", sessionId: sessionId) else {
            return
        }
        switch kind {
        case "hello", "request-status":
            core.sendHello(to: self)
            core.handle(ClientMessage(type: "listWindows", sessionId: sessionId),
                        from: self)
        case "request-snapshot":
            core.sendHello(to: self)
            core.handle(ClientMessage(type: "listWindows", sessionId: sessionId),
                        from: self)
        case "request-media":
            core.sendHello(to: self)
            core.handle(ClientMessage(type: "listWindows", sessionId: sessionId),
                        from: self)
            // PWA "retry picture": re-offer from the host side,
            // with an ICE restart when media is currently down.
            if let webrtc = webrtc {
                if webrtc.isMediaConnected {
                    webrtc.startAsOfferer()
                } else {
                    webrtc.handleSignal(kind: "ice-restart", payload: [:])
                }
            }
        case "text":
            var merged = payload
            merged["type"] = "injectText"
            if merged["submit"] == nil { merged["submit"] = true }
            forwardControl(merged, sessionId: sessionId)
        case "listWindows", "startCapture", "stopCapture", "setQuality",
             "injectText", "injectKey", "pointer", "permissions", "ping",
             // Protocol v2.2 guest controls (scope table in
             // GuestScopes already gated them above).
             "attachment-begin", "attachment-chunk", "attachment-complete",
             "attachment-cancel", "follow-task", "unfollow-task",
             "set-follow-prefs", "listDevices", "revokeDevice":
            var merged = payload
            merged["type"] = kind
            forwardControl(merged, sessionId: sessionId)
        default:
            sendError(code: "unknown_control",
                      message: "unknown control kind: \(kind)",
                      sessionId: sessionId)
        }
    }

    /// Room relay envelopes add transport-only hop fields: `from`,
    /// `replayed`, and an ISO-8601 *string* `ts` (signaling/server.mjs
    /// stamps `ts: iso(now())`). None are control fields, but
    /// ClientMessage.ts is numeric epoch ms, so a relayed string ts makes
    /// JSONDecoder reject the whole control ("bad_control"). Strip the hop
    /// fields before decoding; a numeric guest-supplied ts is kept.
    static func sanitizedRelayedControl(_ object: [String: Any]) -> [String: Any] {
        var out = object
        out.removeValue(forKey: "from")
        out.removeValue(forKey: "replayed")
        if out["ts"] != nil, !(out["ts"] is NSNumber) {
            out.removeValue(forKey: "ts")
        }
        return out
    }

    private func forwardControl(_ object: [String: Any], sessionId: String?) {
        var object = Self.sanitizedRelayedControl(object)
        if object["sessionId"] == nil, let sessionId = sessionId {
            object["sessionId"] = sessionId
        }
        guard let data = JSONWire.encodeObject(object),
              let message = JSONWire.decodeControlMessage(data) else {
            sendError(code: "bad_control", message: "control payload is not decodable",
                      sessionId: sessionId)
            return
        }
        core.handle(message, from: self)
    }

    /// Legacy app messages ({kind:"hello"|"text"|…}) from the current PWA
    /// status channel, and approval decisions smuggled the same way.
    private func routeAppMessage(_ object: [String: Any]) {
        let kind = (object["kind"] as? String) ?? (object["type"] as? String) ?? ""
        if kind == "approval-decision" {
            handleApprovalPayload(object,
                                  outerSessionId: object["sessionId"] as? String)
            return
        }
        handleControl(kind: kind, payload: object,
                      sessionId: object["sessionId"] as? String)
    }

    /// Approval decisions must arrive as a signed envelope, either as the
    /// payload itself or under payload.envelope. Unsigned decisions
    /// (the pre-v2 PWA shape) are rejected, never executed.
    private func handleApprovalPayload(_ payload: [String: Any],
                                       outerSessionId: String?) {
        let envelope = (payload["envelope"] as? [String: Any])
            ?? (payload["decisionEnvelope"] as? [String: Any])
            ?? payload
        // Scope gate before signature work (v2.1): a guest without
        // approve cannot decide at all, and denying here does not burn
        // the decision nonce. Text-carrying decisions additionally
        // need inject for the injection side effect (handled below:
        // the decision is recorded, the text is not typed).
        guard scopeAllowed(.approve, action: "approval-decision",
                           sessionId: outerSessionId
                               ?? (payload["sessionId"] as? String)) else {
            return
        }
        guard envelope["sig"] is String, envelope["alg"] is String else {
            sendError(code: "approval_unsigned",
                      message: "approval decision must carry a signed envelope",
                      sessionId: outerSessionId
                          ?? (payload["sessionId"] as? String))
            return
        }
        guard let verifier = approvalVerifier else {
            sendError(code: "approval_unverifiable",
                      message: "no approval verification key configured on host",
                      sessionId: outerSessionId)
            return
        }
        switch verifier.verify(envelope: envelope,
                               expectedSessionId: outerSessionId) {
        case .success(let decision):
            Self.log("verified approval decision \(decision.kind) for request \(decision.requestId)")
            let decisionText = (decision.payload["text"] as? String)
                ?? ((decision.payload["params"] as? [String: Any])?["text"] as? String)
            let required = GuestScopes.required(forDecisionKind: decision.kind,
                                                text: decisionText)
            let allowTextInjection = effectiveGuestScopes.isSuperset(of: required)
            if !allowTextInjection {
                Self.log("scope_denied action=approval-decision-text "
                         + "required=\(required.description) "
                         + "granted=\(effectiveGuestScopes.description) "
                         + "(decision recorded, text not injected)")
            }
            core.applyApprovalDecision(decision, from: self,
                                       allowTextInjection: allowTextInjection)
        case .failure(let error):
            Self.log("rejected approval decision: \(error.description)")
            let inner = envelope["payload"] as? [String: Any]
            sendError(code: error.code, message: error.description,
                      sessionId: outerSessionId
                          ?? (inner?["sessionId"] as? String),
                      requestId: inner?["requestId"] as? String)
        }
    }
}

// MARK: - Outbound (host -> guest), ClientSink

extension SignalingClient: ClientSink {
    /// HostCore text output (dual-shape v2 object) re-wrapped into the
    /// strict v2 envelope for the room channel.
    func sendText(_ data: Data) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let object = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any] else { return }
            let legacyKind = (object["kind"] as? String)
                ?? (object["type"] as? String) ?? "notice"
            // Outbound scope gate (v2.1), before either transport:
            // frames/windows need view, approval cards need approve,
            // inject receipts need inject. The signaling relay checks
            // the same table; this copy covers the DataChannel path.
            let payloadCategory = ((object["payload"] as? [String: Any])?["category"]
                as? String) ?? (object["category"] as? String)
            if let required = GuestScopes.requiredToReceive(
                kind: legacyKind, category: payloadCategory),
               !self.effectiveGuestScopes.isSuperset(of: required) {
                Self.log("scope_denied action=send/\(legacyKind) "
                         + "required=\(required.description) "
                         + "granted=\(self.effectiveGuestScopes.description)")
                return
            }
            // Direct path first: when the DataChannel is open, app
            // messages (hello/windows/approval/stats) ride it as the
            // native v2 object the PWA already parses there. The
            // room relay stays the fallback for everything else.
            if let webrtc = self.webrtc, webrtc.isDataChannelOpen,
               let text = String(data: data, encoding: .utf8),
               webrtc.sendDataChannelText(text) {
                return
            }
            guard self.connected, self.peerPresent else { return }
            var payload = (object["payload"] as? [String: Any]) ?? object
            // Payload mirrors kind/type/sessionId: receivers route on
            // payload.kind, and the relay may strip top-level fields.
            payload["kind"] = legacyKind
            payload["type"] = legacyKind
            if payload["sessionId"] == nil, let sessionId = object["sessionId"] {
                payload["sessionId"] = sessionId
            }
            // Primary shapes stay inside the room service whitelist
            // (signal/status/control/ack/frame kinds); the v2 fields
            // ride on the envelope and in the payload mirrors.
            let type: String
            let kind: String
            switch legacyKind {
            case "windows", "injected", "attachment-result",
                 "follow-result", "device-list":
                type = "control"; kind = legacyKind
            case "approval-result", "approval-request", "approval-resolved",
                 "task-event":
                type = "status"; kind = legacyKind
            case "error":
                type = "status"; kind = "notice"
            default:
                type = "status"; kind = "state"
            }
            self.sendEnvelope(Self.envelope(
                type: type, kind: kind,
                id: object["id"] as? String,
                sessionId: object["sessionId"] as? String,
                payload: payload))
        }
    }

    /// Captured frame -> frame-chunk messages, latest-frame-wins with
    /// ack-driven pacing (see AckPacer). Frames are dropped, never
    /// queued, while the guest is absent, a previous frame is still
    /// sending, or the pacer defers (interval / in-flight window).
    func sendBinary(_ data: Data) {
        queue.async { [weak self] in
            guard let self = self else { return }
            // 在信令队列上再次确认这一帧没有在排队期间被撤回或切到其他窗口。
            guard self.connected, self.peerPresent, let (header, jpeg) = FrameEnvelope.unpack(data),
                  let session = header["sessionId"] as? String, !jpeg.isEmpty,
                  self.core.allowsFrame(session: session, for: self) else { return }
            // 新窗口的序号从头开始。前一个窗口的限速时间和发送回调不能吞掉它的首帧。
            if self.pacedSession != session {
                self.pacedSession = session
                self.pendingChunkSends = 0
                self.lastDataChannelFrameAt = nil
                self.ackPacer.reset()
            }
            // Frames are view-scope traffic on every transport
            // (video track, DataChannel binary, frame-chunk relay).
            guard self.effectiveGuestScopes.contains(.view) else {
                if !self.scopeFrameNoticeSent {
                    self.scopeFrameNoticeSent = true
                    Self.log("scope_denied action=send/frame required=view "
                             + "granted=\(self.effectiveGuestScopes.description)")
                }
                return
            }
            if let webrtc = self.webrtc {
                // Video track is carrying the picture: relaying JPEG
                // chunks as well would double the bandwidth for a
                // fallback nobody is watching. Chunks resume the
                // moment ICE drops (see onMediaStateChange).
                // ICE 连接并不能证明采集端送出了有效视频。第一帧和静帧心跳仍可走 JPEG。
                let initial = ((header["seq"] as? NSNumber)?.intValue ?? 0) <= 1
                let heartbeat = header["heartbeat"] as? Bool == true
                if self.config.sharedDisplayID == nil && webrtc.isMediaConnected && !initial && !heartbeat { return }
                // DataChannel up but media not (yet): the XI binary
                // envelope rides SCTP directly — no base64, no room
                // rate limit — paced to 10 fps, latest-frame-wins.
                if webrtc.isDataChannelOpen {
                    let now = Date()
                    if let last = self.lastDataChannelFrameAt,
                       now.timeIntervalSince(last) < 0.1 { return }
                    if webrtc.sendDataChannelBinary(data) {
                        self.lastDataChannelFrameAt = now
                        return
                    }
                }
            }
            guard self.pendingChunkSends == 0 else { return }
            let seq = (header["seq"] as? NSNumber)?.uint64Value ?? 0
            let chunkCount = (jpeg.count + Self.chunkRawBytes - 1)
                / Self.chunkRawBytes
            let now = Self.monotonicNow()
            let intervalBefore = self.ackPacer.interval
            let admitted = self.ackPacer.tryAcquire(
                seq: seq, chunkCount: chunkCount, now: now)
            if self.ackPacer.interval != intervalBefore {
                // Ack-timeout backoff fired inside tryAcquire.
                self.logPacerIntervalIfNeeded(now: now)
            }
            guard admitted else { return }
            let chunks = Self.frameChunkEnvelopes(header: header, jpeg: jpeg)
            guard !chunks.isEmpty else { return }
            let revision = self.peerRevision
            for var chunk in chunks {
                if header["displayID"] != nil {
                    guard let guest = self.guestConnection else { return }
                    chunk["guestConnection"] = guest
                }
                self.pendingChunkSends += 1
                self.sendEnvelope(chunk) { [weak self] in
                    self?.queue.async {
                        guard let self, self.peerRevision == revision, self.pacedSession == session else { return }
                        self.pendingChunkSends = max(0, self.pendingChunkSends - 1)
                    }
                }
            }
        }
    }

    /// Split one JPEG into v2 frame-chunk envelopes. Each message's
    /// base64 payload is <= 48KB (see chunkRawBytes); the guest
    /// reassembles by (seq, index, count) and discards on timeout.
    static func frameChunkEnvelopes(header: [String: Any],
                                    jpeg: Data) -> [[String: Any]] {
        guard !jpeg.isEmpty else { return [] }
        let seq = (header["seq"] as? NSNumber)?.uint64Value ?? 0
        let sessionId = header["sessionId"] as? String
        let ts = (header["ts"] as? NSNumber)?.doubleValue
            ?? (header["tsMs"] as? NSNumber)?.doubleValue
            ?? Date().timeIntervalSince1970 * 1000
        let count = (jpeg.count + chunkRawBytes - 1) / chunkRawBytes
        var envelopes: [[String: Any]] = []
        envelopes.reserveCapacity(count)
        for index in 0..<count {
            let start = index * chunkRawBytes
            let end = min(start + chunkRawBytes, jpeg.count)
            let slice = jpeg.subdata(in: start..<end)
            var payload: [String: Any] = [
                "seq": Int(seq),
                "index": index,
                "count": count,
                "data": slice.base64EncodedString(),
                "mime": "image/jpeg",
            ]
            for key in ["windowID", "displayID", "width", "height", "quality", "fps"] {
                if let value = header[key] { payload[key] = value }
            }
            if let sessionId = sessionId { payload["sessionId"] = sessionId }
            var envelope = Self.envelope(
                type: "frame", kind: "frame-chunk",
                id: "frame-\(seq)-\(index)",
                sessionId: sessionId, payload: payload)
            envelope["seq"] = Int(seq)
            envelope["ts"] = ts
            envelopes.append(envelope)
        }
        return envelopes
    }

    static func envelope(type: String, kind: String, id: String? = nil,
                         sessionId: String? = nil,
                         payload: [String: Any]) -> [String: Any] {
        var envelope: [String: Any] = [
            "v": 2,
            "type": type,
            "kind": kind,
            "id": id ?? UUID().uuidString,
            "ts": Date().timeIntervalSince1970 * 1000,
            "payload": payload,
        ]
        if let sessionId = sessionId { envelope["sessionId"] = sessionId }
        return envelope
    }

    private func sendError(code: String, message: String,
                           sessionId: String?, requestId: String? = nil) {
        // The room service has no "error" type whitelist entry, so the
        // v2 error envelope rides as a status/notice payload with
        // code/message mirrored at payload level for simple readers.
        var payload: [String: Any] = [
            "v": 2, "type": "error", "kind": "error",
            "code": code, "message": message,
            "payload": ["code": code, "message": message],
        ]
        if let requestId = requestId { payload["requestId"] = requestId }
        if let sessionId = sessionId { payload["sessionId"] = sessionId }
        // Direct path first (same as sendText): a scope denial for a
        // DataChannel command must reach the guest even if the room
        // socket is momentarily down.
        if let webrtc = webrtc, webrtc.isDataChannelOpen,
           let data = JSONWire.encodeObject(payload),
           let text = String(data: data, encoding: .utf8),
           webrtc.sendDataChannelText(text) {
            return
        }
        sendEnvelope(Self.envelope(type: "status", kind: "notice",
                                   sessionId: sessionId, payload: payload))
    }

    /// Send one v2 envelope, wrapping it for the deployed room service
    /// when legacyWrap is on. Non-frame envelopes are cached briefly so
    /// an invalid_message rejection can resend the exact message wrapped.
    private func sendEnvelope(_ envelope: [String: Any],
                              alreadyWrappedRetry: Bool = false,
                              completion: (() -> Void)? = nil) {
        guard connected, let task = task else { completion?(); return }
        let isFrame = (envelope["type"] as? String) == "frame"
        if !isFrame, let id = envelope["id"] as? String {
            if recentOutbound[id] == nil { recentOutboundOrder.append(id) }
            recentOutbound[id] = envelope
            while recentOutboundOrder.count > 32 {
                recentOutbound.removeValue(forKey: recentOutboundOrder.removeFirst())
            }
        }
        let wire = (legacyWrap || alreadyWrappedRetry)
            ? Self.wrapForLegacyRoomService(envelope) : envelope
        guard let data = JSONWire.encodeObject(wire),
              let text = String(data: data, encoding: .utf8) else {
            completion?()
            return
        }
        if isFrame, data.count > Self.maxChunkMessageBytes {
            Self.log("dropping oversized frame-chunk (\(data.count) bytes)")
            completion?()
            return
        }
        let sentGeneration = generation
        task.send(.string(text)) { [weak self] error in
            if let error = error {
                Self.log("signaling send failed: \(error.localizedDescription)")
                self?.queue.async {
                    guard let self, self.task === task else { return }
                    self.handleDisconnect(generation: sentGeneration, reason: "send failed")
                }
            }
            completion?()
        }
    }

    /// Map a v2 envelope onto an older room service's whitelisted outer
    /// shape (fallback only; current service accepts the primary forms).
    /// The payload carries the routing fields itself, so receivers that
    /// only see the payload still route correctly.
    static func wrapForLegacyRoomService(_ envelope: [String: Any]) -> [String: Any] {
        let type = envelope["type"] as? String ?? "status"
        let kind = envelope["kind"] as? String ?? "notice"
        var payload = (envelope["payload"] as? [String: Any]) ?? [:]
        if payload["kind"] == nil { payload["kind"] = kind }
        if payload["sessionId"] == nil, let sessionId = envelope["sessionId"] {
            payload["sessionId"] = sessionId
        }
        let outerType: String
        let outerKind: String
        switch (type, kind) {
        case ("frame", _):
            outerType = "status"; outerKind = "frame-chunk"
        case ("approval", "approval-request"):
            outerType = "status"; outerKind = "approval-request"
        case ("approval", _):
            outerType = "status"; outerKind = "approval-result"
        case ("control", "windows"), ("control", "injected"):
            outerType = "control"; outerKind = kind
        case ("status", "task-event"), ("control", "attachment-result"),
             ("control", "follow-result"), ("control", "device-list"):
            // Pre-v2.2 relay does not whitelist these kinds; the
            // payload mirrors kind so the PWA still routes them.
            outerType = "status"; outerKind = "notice"
        case ("status", "progress"):
            outerType = "status"; outerKind = "progress"
        case ("status", "state"):
            outerType = "status"; outerKind = "state"
        default:
            outerType = "status"; outerKind = "notice"
        }
        var wrapped: [String: Any] = [
            "v": 2,
            "type": outerType,
            "kind": outerKind,
            "payload": payload,
        ]
        if let id = envelope["id"] as? String { wrapped["id"] = id }
        if let sessionId = envelope["sessionId"] { wrapped["sessionId"] = sessionId }
        if let seq = envelope["seq"] { wrapped["seq"] = seq }
        return wrapped
    }
}
