import Foundation

/// WebRTC media track — zero-dependency support layer.
///
/// Everything in this file compiles and is unit-tested in the default
/// (offline, zero third-party dependency) build. The actual peer
/// connection lives in WebRTCSession.swift behind
/// `#if canImport(WebRTC)`; it is only linked when the operator builds
/// with `XISLAND_WEBRTC=1` (see Package.swift), and only *runs* when
/// the same variable is set at launch. Two independent gates, both
/// default off:
///
///   build gate    XISLAND_WEBRTC=1 swift build   (fetches stasel/WebRTC)
///   runtime gate  XISLAND_WEBRTC=1 ./XIslandMacHost --signaling …
///
/// With either gate off the host behaves exactly as before: frames ride
/// the signaling room as frame-chunk and SDP/ICE get a
/// `webrtc-unsupported` notice.
///
/// Zero-relay policy: no TURN server is bundled, defaulted or
/// provisioned by this code. The only default ICE server is a public
/// STUN endpoint (address discovery only, no media passes through it).
/// Operators may point `XISLAND_WEBRTC_ICE_SERVERS` at their own
/// STUN/TURN; when direct connectivity fails the frame-chunk fallback
/// remains the relay of last resort, exactly as today.
enum WebRTCGate {
    /// True only when the WebRTC binary was linked at build time.
    static var compiledIn: Bool {
        #if canImport(WebRTC)
        return true
        #else
        return false
        #endif
    }

    /// Runtime opt-in. Accepts "1" / "true" / "yes" (case-insensitive);
    /// anything else — including unset — is off.
    static func runtimeEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let raw = environment["XISLAND_WEBRTC"] else { return false }
        return ["1", "true", "yes"].contains(
            raw.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// Both gates must pass before any peer connection is created.
    static var isEnabled: Bool { compiledIn && runtimeEnabled() }

    /// ICE server URLs for the host peer connection.
    ///
    /// `XISLAND_WEBRTC_ICE_SERVERS` is a comma-separated list of
    /// stun:/turn:/turns: URLs (credentials, if an operator insists on
    /// their own TURN, belong in a future structured config — URL
    /// userinfo is deliberately not parsed here so secrets never ride
    /// in a value we might log). The literal value `none` disables ICE
    /// servers entirely (host candidates only — same-LAN direct).
    /// Unset means one public STUN server for srflx discovery.
    static func iceServerURLs(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        guard let raw = environment["XISLAND_WEBRTC_ICE_SERVERS"] else {
            return ["stun:stun.l.google.com:19302"]
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.lowercased() == "none" { return [] }
        return trimmed.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { url in
                ["stun:", "turn:", "turns:"].contains {
                    url.lowercased().hasPrefix($0)
                }
            }
    }

    /// Capability block stamped into the hello message so the PWA can
    /// decide whether to wait for a host offer or go straight to the
    /// frame-chunk fallback instead of offering into the void.
    static func helloObject() -> [String: Any] {
        ["enabled": isEnabled, "compiledIn": compiledIn]
    }
}

/// Signaling-room wire shapes for SDP/ICE (signaling/server.mjs
/// whitelist: type "signal", kinds sdp-offer / sdp-answer /
/// ice-candidate / ice-restart / renegotiate). Signal payloads are
/// exempt from the 8 KB status cap on the room service, so a full
/// libwebrtc SDP fits without chunking.
enum WebRTCSignal {
    static let kinds: Set<String> = [
        "sdp-offer", "sdp-answer", "ice-candidate",
        "ice-restart", "renegotiate",
    ]

    /// Outbound room envelope for one signal message.
    static func envelope(kind: String, payload: [String: Any],
                         id: String = UUID().uuidString) -> [String: Any] {
        ["type": "signal", "kind": kind, "id": id, "payload": payload]
    }

    /// Extract (type, sdp) from an sdp-offer / sdp-answer payload.
    /// The PWA sends `{type:"offer"|"answer", sdp:"v=0…"}`; a bare
    /// `{sdp:"…"}` is accepted with the type implied by the kind.
    static func sessionDescription(kind: String,
                                   payload: [String: Any]) -> (type: String, sdp: String)? {
        guard let sdp = payload["sdp"] as? String,
              sdp.hasPrefix("v="), sdp.count <= 64 * 1024 else { return nil }
        let declared = (payload["type"] as? String)?.lowercased()
        let implied = kind == "sdp-offer" ? "offer" : "answer"
        guard declared == nil || declared == implied else { return nil }
        return (implied, sdp)
    }

    /// Extract a remote ICE candidate from an ice-candidate payload
    /// (RTCIceCandidateInit shape). End-of-candidates (empty candidate
    /// string) returns nil — trickle simply stops.
    static func iceCandidate(
        payload: [String: Any]
    ) -> (candidate: String, sdpMid: String?, sdpMLineIndex: Int32)? {
        guard let candidate = payload["candidate"] as? String,
              candidate.hasPrefix("candidate:"),
              candidate.count <= 1024 else { return nil }
        let mid = payload["sdpMid"] as? String
        let index = (payload["sdpMLineIndex"] as? NSNumber)?.int32Value ?? 0
        return (candidate, mid, index)
    }

    /// Candidate type ("host" / "srflx" / "relay" / "prflx") for
    /// logging and path reporting. Deliberately returns nothing else:
    /// candidate strings contain IP addresses, which never enter logs.
    static func candidateType(fromSDP candidate: String) -> String? {
        let parts = candidate.split(separator: " ").map(String.init)
        guard let typIndex = parts.firstIndex(of: "typ"),
              typIndex + 1 < parts.count else { return nil }
        let type = parts[typIndex + 1]
        return ["host", "srflx", "prflx", "relay"].contains(type) ? type : nil
    }
}

/// SDP codec preference.
///
/// libwebrtc on macOS encodes H.264 through VideoToolbox (hardware)
/// and VP8/VP9/AV1 in software. For a screen-share sender the
/// hardware path matters more than codec efficiency, and Safari's
/// WebRTC receiver is happiest with H.264, so the host moves H.264
/// payload types to the front of the m=video line in its offer (and
/// in its answer when the PWA offered first). This is legal SDP:
/// payload order expresses preference, nothing is added or removed,
/// and the identical munged SDP is what gets set as the local
/// description, so both sides agree on the same document.
enum WebRTCSDP {
    static func preferringVideoCodec(_ sdp: String,
                                     codec: String = "H264") -> String {
        let separator = sdp.contains("\r\n") ? "\r\n" : "\n"
        var lines = sdp.components(separatedBy: separator)
        // Payload types whose rtpmap names the preferred codec.
        var preferred: [String] = []
        for line in lines where line.hasPrefix("a=rtpmap:") {
            let rest = line.dropFirst("a=rtpmap:".count)
            let fields = rest.split(separator: " ", maxSplits: 1)
            guard fields.count == 2 else { continue }
            let encoding = fields[1].split(separator: "/").first
                .map(String.init) ?? ""
            if encoding.caseInsensitiveCompare(codec) == .orderedSame {
                preferred.append(String(fields[0]))
            }
        }
        guard !preferred.isEmpty else { return sdp }
        for index in lines.indices where lines[index].hasPrefix("m=video ") {
            let fields = lines[index].split(separator: " ").map(String.init)
            // m=video <port> <proto> <pt> [<pt> …]
            guard fields.count > 3 else { continue }
            let payloads = Array(fields[3...])
            let front = preferred.filter { payloads.contains($0) }
            guard !front.isEmpty, front != Array(payloads.prefix(front.count))
            else { continue }
            let rest = payloads.filter { !front.contains($0) }
            lines[index] = (Array(fields[0..<3]) + front + rest)
                .joined(separator: " ")
        }
        return lines.joined(separator: separator)
    }
}
