import XCTest
@testable import XIslandMacHost

/// Zero-dependency layer of the WebRTC media track: gates, ICE server
/// parsing, signaling wire shapes and SDP codec preference. These run
/// in the default offline build — the libwebrtc session itself is only
/// compiled with XISLAND_WEBRTC=1 and verified on a Mac.
final class WebRTCSupportTests: XCTestCase {
    // MARK: Gates

    func testRuntimeGateDefaultsOff() {
        XCTAssertFalse(WebRTCGate.runtimeEnabled(environment: [:]))
        XCTAssertFalse(WebRTCGate.runtimeEnabled(
            environment: ["XISLAND_WEBRTC": "0"]))
        XCTAssertFalse(WebRTCGate.runtimeEnabled(
            environment: ["XISLAND_WEBRTC": ""]))
        XCTAssertTrue(WebRTCGate.runtimeEnabled(
            environment: ["XISLAND_WEBRTC": "1"]))
        XCTAssertTrue(WebRTCGate.runtimeEnabled(
            environment: ["XISLAND_WEBRTC": " true "]))
        XCTAssertTrue(WebRTCGate.runtimeEnabled(
            environment: ["XISLAND_WEBRTC": "YES"]))
    }

    func testHelloObjectReportsGate() {
        let object = WebRTCGate.helloObject()
        XCTAssertEqual(object["compiledIn"] as? Bool,
                       WebRTCGate.compiledIn)
        XCTAssertEqual(object["enabled"] as? Bool, WebRTCGate.isEnabled)
        // Without the runtime opt-in the media track is never on,
        // whatever the build linked.
        if ProcessInfo.processInfo.environment["XISLAND_WEBRTC"] == nil {
            XCTAssertEqual(object["enabled"] as? Bool, false)
        }
    }

    // MARK: ICE servers

    func testICEServerDefaultsToStunOnly() {
        // Zero-relay: the default is address discovery only.
        XCTAssertEqual(WebRTCGate.iceServerURLs(environment: [:]),
                       ["stun:stun.l.google.com:19302"])
    }

    func testICEServerParsing() {
        XCTAssertEqual(WebRTCGate.iceServerURLs(
            environment: ["XISLAND_WEBRTC_ICE_SERVERS": "none"]), [])
        XCTAssertEqual(WebRTCGate.iceServerURLs(
            environment: ["XISLAND_WEBRTC_ICE_SERVERS": ""]), [])
        XCTAssertEqual(
            WebRTCGate.iceServerURLs(environment: [
                "XISLAND_WEBRTC_ICE_SERVERS":
                    "stun:a.example:3478, turns:b.example:5349, https://nope",
            ]),
            ["stun:a.example:3478", "turns:b.example:5349"])
    }

    // MARK: Signaling shapes

    func testSignalEnvelopeShape() {
        let envelope = WebRTCSignal.envelope(
            kind: "sdp-offer",
            payload: ["type": "offer", "sdp": "v=0"],
            id: "offer-1")
        XCTAssertEqual(envelope["type"] as? String, "signal")
        XCTAssertEqual(envelope["kind"] as? String, "sdp-offer")
        XCTAssertEqual(envelope["id"] as? String, "offer-1")
        XCTAssertNotNil(envelope["payload"] as? [String: Any])
    }

    func testSessionDescriptionParsing() {
        let offer = WebRTCSignal.sessionDescription(
            kind: "sdp-offer",
            payload: ["type": "offer", "sdp": "v=0\r\n"])
        XCTAssertEqual(offer?.type, "offer")
        // Type implied by kind when the payload omits it.
        let answer = WebRTCSignal.sessionDescription(
            kind: "sdp-answer", payload: ["sdp": "v=0\r\n"])
        XCTAssertEqual(answer?.type, "answer")
        // Mismatched declared type and non-SDP payloads are rejected.
        XCTAssertNil(WebRTCSignal.sessionDescription(
            kind: "sdp-offer",
            payload: ["type": "answer", "sdp": "v=0\r\n"]))
        XCTAssertNil(WebRTCSignal.sessionDescription(
            kind: "sdp-offer", payload: ["sdp": "not sdp"]))
        XCTAssertNil(WebRTCSignal.sessionDescription(
            kind: "sdp-offer", payload: [:]))
    }

    func testIceCandidateParsing() {
        let parsed = WebRTCSignal.iceCandidate(payload: [
            "candidate": "candidate:1 1 udp 1 192.0.2.1 9 typ host",
            "sdpMid": "0",
            "sdpMLineIndex": 0,
        ])
        XCTAssertEqual(parsed?.sdpMid, "0")
        XCTAssertEqual(parsed?.sdpMLineIndex, 0)
        // End-of-candidates and junk are dropped, never crash.
        XCTAssertNil(WebRTCSignal.iceCandidate(payload: ["candidate": ""]))
        XCTAssertNil(WebRTCSignal.iceCandidate(payload: [:]))
    }

    func testCandidateTypeExtractionLeaksNoAddress() {
        XCTAssertEqual(WebRTCSignal.candidateType(
            fromSDP: "candidate:1 1 udp 2122260223 192.168.1.8 54321 typ host"),
            "host")
        XCTAssertEqual(WebRTCSignal.candidateType(
            fromSDP: "candidate:2 1 udp 1686052607 203.0.113.9 3478 typ srflx raddr 192.168.1.8 rport 54321"),
            "srflx")
        XCTAssertNil(WebRTCSignal.candidateType(fromSDP: "garbage"))
    }

    // MARK: SDP codec preference

    func testPreferH264MovesPayloadTypesToFront() {
        let sdp = [
            "v=0",
            "m=video 9 UDP/TLS/RTP/SAVPF 96 97 102 103",
            "a=rtpmap:96 VP8/90000",
            "a=rtpmap:97 rtx/90000",
            "a=fmtp:97 apt=96",
            "a=rtpmap:102 H264/90000",
            "a=rtpmap:103 rtx/90000",
            "a=fmtp:103 apt=102",
            "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
        ].joined(separator: "\r\n") + "\r\n"
        let munged = WebRTCSDP.preferringVideoCodec(sdp)
        XCTAssertTrue(munged.contains(
            "m=video 9 UDP/TLS/RTP/SAVPF 102 96 97 103\r\n"))
        // Nothing added or removed, other m-lines untouched.
        XCTAssertEqual(munged.components(separatedBy: "\r\n").count,
                       sdp.components(separatedBy: "\r\n").count)
        XCTAssertTrue(munged.contains("m=application 9"))
    }

    func testPreferH264NoOpsWithoutH264OrWhenAlreadyFirst() {
        let vp8Only = "v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n"
            + "a=rtpmap:96 VP8/90000\r\n"
        XCTAssertEqual(WebRTCSDP.preferringVideoCodec(vp8Only), vp8Only)
        let h264First = "v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 102 96\r\n"
            + "a=rtpmap:102 H264/90000\r\na=rtpmap:96 VP8/90000\r\n"
        XCTAssertEqual(WebRTCSDP.preferringVideoCodec(h264First), h264First)
    }
}
