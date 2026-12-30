import CoreMedia
import CoreVideo
import Foundation
#if canImport(WebRTC)
import WebRTC
#endif

/// One WebRTC peer connection to the guest PWA: a send-only video
/// track fed from ScreenCaptureKit pixel buffers plus a reliable
/// ordered DataChannel ("companion") carrying the same app messages
/// the signaling room carries today (hello / control / approval /
/// ack as JSON text; XI binary frame envelopes when needed).
///
/// The host is the offerer: it owns the media, so it creates the
/// track and the DataChannel and offers as soon as the guest joins
/// the room. If the PWA's fallback offer arrives first (older PWA,
/// or the host offer was lost), the host answers instead and adopts
/// the PWA-created DataChannel. Offer collision resolves in the
/// host's favour — the PWA is the polite peer and rolls back.
///
/// Signaling itself is not this class's job: outbound SDP/ICE leave
/// through `onSignal`, inbound ones arrive via `handleSignal`, and
/// SignalingClient ferries both over the existing room WebSocket.
///
/// Two implementations share this interface:
///   * `#if canImport(WebRTC)` — the real libwebrtc session, linked
///     only in `XISLAND_WEBRTC=1` builds (stasel/WebRTC binary).
///   * otherwise — an inert stub, so the default zero-dependency
///     offline build compiles and behaves exactly as before.
///
/// Privacy: logs carry connection states and ICE candidate *types*
/// only, never candidate strings (they contain IP addresses).
final class WebRTCSession: NSObject {
    /// Outbound signaling: (kind, payload) for the room relay.
    var onSignal: ((String, [String: Any]) -> Void)?
    /// JSON text received on the DataChannel (app-message channel).
    var onDataChannelText: ((String) -> Void)?
    /// DataChannel transitioned to open.
    var onDataChannelOpen: (() -> Void)?
    /// ICE connected/completed (true) vs disconnected/failed/closed.
    var onMediaStateChange: ((Bool) -> Void)?

    private(set) var isMediaConnected = false
    private(set) var isDataChannelOpen = false

    private let iceServerURLs: [String]
    private let maxWidth: Int
    private let fps: Double
    private let videoEnabled: Bool
    private let queue = DispatchQueue(label: "xisland.machost.webrtc")

    init(iceServerURLs: [String], maxWidth: Int, fps: Double, videoEnabled: Bool = true) {
        self.videoEnabled = videoEnabled
        self.iceServerURLs = iceServerURLs
        self.maxWidth = maxWidth
        self.fps = fps
        super.init()
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("[webrtc] \(message)\n".utf8))
    }

    // MARK: Public interface (both implementations)

    /// Create the peer connection (if needed) and offer. Idempotent
    /// while a negotiation is in flight or media is connected.
    func startAsOfferer() {
        #if canImport(WebRTC)
        queue.async { [weak self] in self?.offerLocked(iceRestart: false) }
        #endif
    }

    /// Inbound room signal: sdp-offer / sdp-answer / ice-candidate /
    /// ice-restart / renegotiate.
    func handleSignal(kind: String, payload: [String: Any]) {
        #if canImport(WebRTC)
        queue.async { [weak self] in
            self?.handleSignalLocked(kind: kind, payload: payload)
        }
        #else
        _ = (kind, payload)
        #endif
    }

    /// Feed one captured frame into the video track. Called on the
    /// capture encode queue; frames arriving before the peer
    /// connection exists are dropped (the next frame is 1/fps away).
    func push(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        #if canImport(WebRTC)
        pushFrame(pixelBuffer: pixelBuffer, presentationTime: presentationTime)
        #else
        _ = (pixelBuffer, presentationTime)
        #endif
    }

    @discardableResult
    func sendDataChannelText(_ text: String) -> Bool {
        #if canImport(WebRTC)
        return sendData(Data(text.utf8), isBinary: false)
        #else
        _ = text
        return false
        #endif
    }

    @discardableResult
    func sendDataChannelBinary(_ data: Data) -> Bool {
        #if canImport(WebRTC)
        return sendData(data, isBinary: true)
        #else
        _ = data
        return false
        #endif
    }

    func close() {
        #if canImport(WebRTC)
        queue.async { [weak self] in self?.closeLocked() }
        #endif
        isMediaConnected = false
        isDataChannelOpen = false
    }

    // MARK: - libwebrtc implementation

    #if canImport(WebRTC)
    private var peerConnection: RTCPeerConnection?
    private var videoSource: RTCVideoSource?
    private var capturer: PixelBufferCapturer?
    private var dataChannel: RTCDataChannel?
    private var pendingRemoteCandidates: [RTCIceCandidate] = []
    private var hasRemoteDescription = false
    private var adaptedWidth: Int32 = 0
    private var adaptedHeight: Int32 = 0
    private var iceRestartAttempted = false

    /// One factory per process: it owns encoder/decoder factories
    /// and the signaling/network threads.
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(
            encoderFactory: RTCDefaultVideoEncoderFactory(),
            decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    private static let mediaConstraints = RTCMediaConstraints(
        mandatoryConstraints: nil,
        optionalConstraints: ["DtlsSrtpKeyAgreement": "true"])

    /// Build the peer connection on first use. `createDataChannel`
    /// is true on the offerer path; on the answerer path the PWA
    /// created the channel and it arrives via didOpen.
    @discardableResult
    private func ensurePeerConnection(createDataChannel: Bool) -> RTCPeerConnection {
        if let existing = peerConnection { return existing }
        let configuration = RTCConfiguration()
        configuration.iceServers = iceServerURLs.map {
            RTCIceServer(urlStrings: [$0])
        }
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        // Zero-relay: .all still only gathers host/srflx unless the
        // operator configured their own TURN in the env list.
        configuration.iceTransportPolicy = .all
        guard let pc = Self.factory.peerConnection(
            with: configuration,
            constraints: Self.mediaConstraints,
            delegate: self) else {
            fatalError("RTCPeerConnectionFactory returned no peer connection")
        }
        peerConnection = pc

        if videoEnabled {
            let source = Self.factory.videoSource()
            videoSource = source
            capturer = PixelBufferCapturer(delegate: source)
            let track = Self.factory.videoTrack(with: source, trackId: "video0")
            track.isEnabled = true
            // Screen capture is send-only: offer `a=sendonly` instead of the
            // addTrack default `a=sendrecv` (the host never receives video).
            let transceiverInit = RTCRtpTransceiverInit()
            transceiverInit.direction = .sendOnly
            transceiverInit.streamIds = ["xisland-screen"]
            if pc.addTransceiver(with: track, init: transceiverInit) == nil {
                Self.log("failed to add send-only video transceiver")
            }
        }

        if createDataChannel {
            let channelConfig = RTCDataChannelConfiguration()
            channelConfig.isOrdered = true
            if let channel = pc.dataChannel(forLabel: "companion",
                                            configuration: channelConfig) {
                adopt(channel)
            } else {
                Self.log("failed to create companion DataChannel")
            }
        }
        Self.log("peer connection created (iceServers: \(iceServerURLs.count))")
        return pc
    }

    private func adopt(_ channel: RTCDataChannel) {
        dataChannel?.delegate = nil
        dataChannel = channel
        channel.delegate = self
        if channel.readyState == .open { noteDataChannelOpen() }
    }

    // 用同一套身份检查发布 offer/answer。已关闭的连接即使收到迟到的异步回调也不能再发 SDP。
    private func publishLocal(_ description: RTCSessionDescription, type: String, on pc: RTCPeerConnection) {
        pc.setLocalDescription(description) { [weak self, weak pc] error in
            guard let self, let pc else { return }
            self.queue.async {
                guard self.peerConnection === pc else { return }
                guard error == nil else {
                    Self.log("setLocalDescription failed")
                    return
                }
                self.onSignal?("sdp-" + type, ["type": type, "sdp": description.sdp])
            }
        }
    }

    private func offerLocked(iceRestart: Bool) {
        let pc = ensurePeerConnection(createDataChannel: true)
        guard pc.signalingState == .stable else {
            Self.log("offer skipped: signaling state is not stable")
            return
        }
        if iceRestart { pc.restartIce() }
        pc.offer(for: Self.mediaConstraints) { [weak self] description, error in
            guard let self = self else { return }
            self.queue.async {
                guard let description = description, error == nil else {
                    Self.log("createOffer failed: \(error?.localizedDescription ?? "unknown")")
                    return
                }
                // Prefer the VideoToolbox H.264 path (see WebRTCSDP).
                let munged = RTCSessionDescription(
                    type: .offer,
                    sdp: WebRTCSDP.preferringVideoCodec(description.sdp))
                self.publishLocal(munged, type: "offer", on: pc)
            }
        }
    }

    private func handleSignalLocked(kind: String, payload: [String: Any]) {
        switch kind {
        case "sdp-answer":
            guard let parsed = WebRTCSignal.sessionDescription(
                    kind: kind, payload: payload),
                  let pc = peerConnection else {
                Self.log("ignoring malformed or unexpected sdp-answer")
                return
            }
            guard pc.signalingState == .haveLocalOffer else {
                Self.log("ignoring sdp-answer outside have-local-offer")
                return
            }
            setRemote(RTCSessionDescription(type: .answer, sdp: parsed.sdp),
                      on: pc)
        case "sdp-offer":
            guard let parsed = WebRTCSignal.sessionDescription(
                    kind: kind, payload: payload) else {
                Self.log("ignoring malformed sdp-offer")
                return
            }
            if let pc = peerConnection, pc.signalingState != .stable {
                // Collision: host is impolite, PWA rolls back.
                Self.log("ignoring guest offer during host negotiation")
                return
            }
            let pc = ensurePeerConnection(createDataChannel: false)
            setRemote(RTCSessionDescription(type: .offer, sdp: parsed.sdp),
                      on: pc) { [weak self] in
                guard let self = self else { return }
                pc.answer(for: Self.mediaConstraints) { [weak self] description, error in
                    guard let self = self else { return }
                    self.queue.async {
                        guard let description = description, error == nil else {
                            Self.log("createAnswer failed: \(error?.localizedDescription ?? "unknown")")
                            return
                        }
                        let munged = RTCSessionDescription(
                            type: .answer,
                            sdp: WebRTCSDP.preferringVideoCodec(description.sdp))
                        self.publishLocal(munged, type: "answer", on: pc)
                    }
                }
            }
        case "ice-candidate":
            guard let parsed = WebRTCSignal.iceCandidate(payload: payload)
            else { return }
            let candidate = RTCIceCandidate(
                sdp: parsed.candidate,
                sdpMLineIndex: parsed.sdpMLineIndex,
                sdpMid: parsed.sdpMid)
            guard let pc = peerConnection, hasRemoteDescription else {
                pendingRemoteCandidates.append(candidate)
                return
            }
            add(candidate, to: pc)
        case "ice-restart":
            iceRestartAttempted = false
            offerLocked(iceRestart: true)
        case "renegotiate":
            offerLocked(iceRestart: false)
        default:
            Self.log("ignoring unknown signal kind \(kind)")
        }
    }

    private func setRemote(_ description: RTCSessionDescription,
                           on pc: RTCPeerConnection,
                           then: (() -> Void)? = nil) {
        pc.setRemoteDescription(description) { [weak self] error in
            guard let self = self else { return }
            self.queue.async {
                if let error = error {
                    Self.log("setRemoteDescription failed: \(error.localizedDescription)")
                    return
                }
                self.hasRemoteDescription = true
                let queued = self.pendingRemoteCandidates
                self.pendingRemoteCandidates = []
                for candidate in queued { self.add(candidate, to: pc) }
                then?()
            }
        }
    }

    private func add(_ candidate: RTCIceCandidate, to pc: RTCPeerConnection) {
        pc.add(candidate) { error in
            if let error = error {
                Self.log("addIceCandidate failed: \(error.localizedDescription)")
            }
        }
    }

    private func pushFrame(pixelBuffer: CVPixelBuffer,
                           presentationTime: CMTime) {
        guard let capturer = capturer, let source = videoSource else { return }
        let width = Int32(CVPixelBufferGetWidth(pixelBuffer))
        let height = Int32(CVPixelBufferGetHeight(pixelBuffer))
        if width != adaptedWidth || height != adaptedHeight {
            adaptedWidth = width
            adaptedHeight = height
            source.adaptOutputFormat(toWidth: width, height: height,
                                     fps: Int32(max(1, fps.rounded())))
            Self.log("video source format \(width)x\(height) @\(Int(fps))fps")
        }
        let seconds = CMTimeGetSeconds(presentationTime)
        let timestampNs = seconds.isFinite && seconds > 0
            ? Int64(seconds * 1_000_000_000)
            : Int64(Date().timeIntervalSince1970 * 1_000_000_000)
        let frame = RTCVideoFrame(
            buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer),
            rotation: ._0,
            timeStampNs: timestampNs)
        capturer.delegate?.capturer(capturer, didCapture: frame)
    }

    private func sendData(_ data: Data, isBinary: Bool) -> Bool {
        guard let channel = dataChannel, channel.readyState == .open
        else { return false }
        // Latest-frame-wins for binary: never let a slow DataChannel
        // accumulate a backlog of stale screen frames.
        if isBinary && channel.bufferedAmount > 1_048_576 { return false }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: isBinary))
    }

    private func noteDataChannelOpen() {
        guard !isDataChannelOpen else { return }
        isDataChannelOpen = true
        Self.log("DataChannel open")
        onDataChannelOpen?()
    }

    private func noteMediaConnected(_ connected: Bool) {
        guard isMediaConnected != connected else { return }
        isMediaConnected = connected
        onMediaStateChange?(connected)
    }

    private func closeLocked() {
        dataChannel?.delegate = nil
        dataChannel?.close()
        dataChannel = nil
        peerConnection?.delegate = nil
        peerConnection?.close()
        peerConnection = nil
        videoSource = nil
        capturer = nil
        pendingRemoteCandidates = []
        hasRemoteDescription = false
        adaptedWidth = 0
        adaptedHeight = 0
        iceRestartAttempted = false
        isDataChannelOpen = false
        noteMediaConnected(false)
    }
    #endif
}

#if canImport(WebRTC)
/// Minimal RTCVideoCapturer whose frames are pushed by CaptureEngine
/// instead of a camera. The delegate is the RTCVideoSource.
private final class PixelBufferCapturer: RTCVideoCapturer {
    override init(delegate: RTCVideoCapturerDelegate) {
        super.init(delegate: delegate)
    }
}

extension WebRTCSession: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange stateChanged: RTCSignalingState) {}

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didAdd stream: RTCMediaStream) {}

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didRemove stream: RTCMediaStream) {}

    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange newState: RTCIceConnectionState) {
        queue.async { [weak self] in
            guard let self, self.peerConnection === peerConnection else { return }
            switch newState {
            case .connected, .completed:
                Self.log("ICE connected")
                self.iceRestartAttempted = false
                self.noteMediaConnected(true)
            case .disconnected:
                Self.log("ICE disconnected (frame-chunk fallback resumes)")
                self.noteMediaConnected(false)
            case .failed:
                Self.log("ICE failed (direct path unavailable; frame-chunk fallback)")
                self.noteMediaConnected(false)
                // One automatic restart attempt per failure episode;
                // after that the PWA retry button drives renegotiation.
                if !self.iceRestartAttempted,
                   peerConnection.signalingState == .stable {
                    self.iceRestartAttempted = true
                    self.offerLocked(iceRestart: true)
                }
            case .closed:
                self.noteMediaConnected(false)
            default:
                break
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didChange newState: RTCIceGatheringState) {}

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didGenerate candidate: RTCIceCandidate) {
        // Type only in logs — the candidate string carries addresses.
        let type = WebRTCSignal.candidateType(fromSDP: candidate.sdp)
            ?? "unknown"
        Self.log("local ICE candidate (\(type))")
        var payload: [String: Any] = [
            "candidate": candidate.sdp,
            "sdpMLineIndex": Int(candidate.sdpMLineIndex),
        ]
        if let mid = candidate.sdpMid { payload["sdpMid"] = mid }
        onSignal?("ice-candidate", payload)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didRemove candidates: [RTCIceCandidate]) {}

    func peerConnection(_ peerConnection: RTCPeerConnection,
                        didOpen dataChannel: RTCDataChannel) {
        queue.async { [weak self] in
            guard let self, self.peerConnection === peerConnection else { return }
            Self.log("guest DataChannel received")
            self.adopt(dataChannel)
        }
    }
}

extension WebRTCSession: RTCDataChannelDelegate {
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        queue.async { [weak self] in
            guard let self, self.dataChannel === dataChannel else { return }
            switch dataChannel.readyState {
            case .open:
                self.noteDataChannelOpen()
            case .closed, .closing:
                self.isDataChannelOpen = false
                Self.log("DataChannel closed")
            default:
                break
            }
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel,
                     didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary,
              let text = String(data: buffer.data, encoding: .utf8),
              text.count <= 64 * 1024 else { return }
        queue.async { [weak self] in
            guard let self, self.dataChannel === dataChannel, dataChannel.readyState == .open else { return }
            self.onDataChannelText?(text)
        }
    }
}
#endif
