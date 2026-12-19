import XCTest
@testable import XIslandMacHost

final class SignalingTests: XCTestCase {
    // MARK: Room URL

    func testRoomURLNormalization() {
        XCTAssertEqual(
            SignalingClient.roomURL(base: "https://signal.example.com",
                                    roomID: "room-1")?.absoluteString,
            "wss://signal.example.com/v1/rooms/room-1/ws")
        XCTAssertEqual(
            SignalingClient.roomURL(base: "http://127.0.0.1:8787/",
                                    roomID: "room-1")?.absoluteString,
            "ws://127.0.0.1:8787/v1/rooms/room-1/ws")
        XCTAssertEqual(
            SignalingClient.roomURL(base: "wss://signal.example.com/v1/rooms/room-1/ws",
                                    roomID: "room-1")?.absoluteString,
            "wss://signal.example.com/v1/rooms/room-1/ws")
        XCTAssertNil(SignalingClient.roomURL(base: "ftp://example.com",
                                             roomID: "room-1"))
        XCTAssertNil(SignalingClient.roomURL(base: "not a url", roomID: "room-1"))
    }

    // MARK: Frame chunks

    func testFrameChunkingReassemblesAndStaysUnderBudget() throws {
        let jpeg = Data((0..<100_000).map { UInt8($0 % 251) })
        let header: [String: Any] = [
            "v": 2, "type": "frame", "kind": "jpeg", "id": "frame-7",
            "sessionId": "sess-1", "seq": 7, "windowID": 42,
            "width": 1280, "height": 800, "ts": 1_730_000_000_000.0,
            "quality": 0.62, "fps": 15.0,
        ]
        let chunks = SignalingClient.frameChunkEnvelopes(header: header, jpeg: jpeg)
        XCTAssertEqual(chunks.count, 4) // ceil(100000 / 32768)
        var reassembled = Data()
        for (index, chunk) in chunks.enumerated() {
            XCTAssertEqual(chunk["v"] as? Int, 2)
            XCTAssertEqual(chunk["type"] as? String, "frame")
            XCTAssertEqual(chunk["kind"] as? String, "frame-chunk")
            XCTAssertEqual(chunk["sessionId"] as? String, "sess-1")
            XCTAssertEqual(chunk["seq"] as? Int, 7)
            let payload = try XCTUnwrap(chunk["payload"] as? [String: Any])
            XCTAssertEqual(payload["index"] as? Int, index)
            XCTAssertEqual(payload["count"] as? Int, chunks.count)
            let data = try XCTUnwrap(payload["data"] as? String)
            XCTAssertLessThanOrEqual(data.count, 48 * 1024)
            let wire = try XCTUnwrap(JSONWire.encodeObject(chunk))
            XCTAssertLessThanOrEqual(wire.count, SignalingClient.maxChunkMessageBytes)
            reassembled.append(try XCTUnwrap(Data(base64Encoded: data)))
        }
        XCTAssertEqual(reassembled, jpeg)
        XCTAssertTrue(SignalingClient.frameChunkEnvelopes(header: header,
                                                          jpeg: Data()).isEmpty)
    }

    func testLegacyWrapMapping() {
        let frame = SignalingClient.envelope(
            type: "frame", kind: "frame-chunk", id: "f1",
            sessionId: "s1", payload: ["seq": 1])
        let wrappedFrame = SignalingClient.wrapForLegacyRoomService(frame)
        XCTAssertEqual(wrappedFrame["type"] as? String, "status")
        XCTAssertEqual(wrappedFrame["kind"] as? String, "frame-chunk")
        XCTAssertEqual(wrappedFrame["id"] as? String, "f1")
        XCTAssertEqual((wrappedFrame["payload"] as? [String: Any])?["kind"] as? String,
                       "frame-chunk")
        XCTAssertEqual((wrappedFrame["payload"] as? [String: Any])?["seq"] as? Int, 1)

        let windows = SignalingClient.envelope(
            type: "control", kind: "windows", id: "w1", payload: ["windows": []])
        let wrappedWindows = SignalingClient.wrapForLegacyRoomService(windows)
        XCTAssertEqual(wrappedWindows["type"] as? String, "control")
        XCTAssertEqual(wrappedWindows["kind"] as? String, "windows")
    }

    // MARK: Ack shapes

    // MARK: Relayed guest control

    func testRelayedGuestControlStripsStringTsAndDecodes() throws {
        // The room relay forwards guest controls with transport hop fields
        // (from, replayed, ISO-8601 string ts); decoding must not fail.
        let relayed: [String: Any] = [
            "type": "control", "from": "guest", "kind": "injectText",
            "id": "c-1", "v": 2, "sessionId": "sess-1",
            "ts": "2026-12-17T18:19:47.500Z", "replayed": false,
            "payload": ["text": "hello", "submit": true, "mode": "paste"],
        ]
        let sanitized = SignalingClient.sanitizedRelayedControl(relayed)
        XCTAssertNil(sanitized["from"])
        XCTAssertNil(sanitized["replayed"])
        XCTAssertNil(sanitized["ts"])

        var merged = sanitized
        merged["type"] = "injectText"
        let data = try XCTUnwrap(JSONWire.encodeObject(merged))
        let message = try XCTUnwrap(JSONWire.decodeControlMessage(data))
        XCTAssertEqual(message.type, "injectText")
        XCTAssertEqual(message.text, "hello")
        XCTAssertEqual(message.submit, true)
        XCTAssertEqual(message.mode, "paste")
        XCTAssertEqual(message.sessionId, "sess-1")

        // A numeric guest ts (epoch ms) is a real control field and stays.
        var withNumeric = relayed
        withNumeric["ts"] = 1_730_000_000_000.0
        let kept = SignalingClient.sanitizedRelayedControl(withNumeric)
        XCTAssertEqual((kept["ts"] as? NSNumber)?.doubleValue, 1_730_000_000_000.0)
    }

    func testAckSeqAcceptsV2AndLegacyRejectsDeliveryAck() {
        XCTAssertEqual(SignalingClient.ackSeq(from: ["type": "ack", "seq": 42]), 42)
        XCTAssertEqual(SignalingClient.ackSeq(from: [
            "v": 2, "type": "ack", "kind": "frame", "id": "a1",
            "sessionId": "s1", "seq": 43, "ts": 1_730_000_000_000.0,
        ]), 43)
        XCTAssertEqual(SignalingClient.ackSeq(from: [
            "v": 2, "type": "ack", "kind": "frame",
            "payload": ["seq": 44],
        ]), 44)
        XCTAssertNil(SignalingClient.ackSeq(from: [
            "type": "ack", "delivered": true, "queued": false, "id": "m1",
        ]))
    }

    // MARK: Approval verification (vector generated by approval/signing.mjs)

    private func signedEnvelope() -> [String: Any] {
        [
            "v": 1, "alg": "HS256", "kid": "kid-1",
            "iat": 1_730_000_000, "exp": 1_730_000_300,
            "nonce": "nonce-000000000001",
            "payload": ["requestId": "req-1", "sessionId": "sess-1",
                        "kind": "approve"],
            "sig": "5tLYiGwQZPc9D3LzZNekE6KtHZodCDBZN9gca8Cw41E",
        ]
    }

    private func verifier() -> ApprovalDecisionVerifier {
        ApprovalDecisionVerifier(keyProvider: StaticApprovalKeyProvider(
            keysByKid: ["kid-1": .hmac(Data("test-secret".utf8))]))
    }

    func testCanonicalJSONMatchesSigningModule() {
        var unsigned = signedEnvelope()
        unsigned.removeValue(forKey: "sig")
        XCTAssertEqual(
            CanonicalJSON.encode(unsigned),
            "{\"alg\":\"HS256\",\"exp\":1730000300,\"iat\":1730000000,"
                + "\"kid\":\"kid-1\",\"nonce\":\"nonce-000000000001\","
                + "\"payload\":{\"kind\":\"approve\",\"requestId\":\"req-1\","
                + "\"sessionId\":\"sess-1\"},\"v\":1}")
    }

    func testHS256DecisionVerifiesOnceAndRejectsReplay() {
        let verifier = verifier()
        let now = Date(timeIntervalSince1970: 1_730_000_100)
        guard case .success(let decision) = verifier.verify(
            envelope: signedEnvelope(), expectedSessionId: "sess-1", now: now)
        else { return XCTFail("expected verification success") }
        XCTAssertEqual(decision.requestId, "req-1")
        XCTAssertEqual(decision.sessionId, "sess-1")
        XCTAssertEqual(decision.kind, "approve")

        guard case .failure(let error) = verifier.verify(
            envelope: signedEnvelope(), expectedSessionId: "sess-1", now: now)
        else { return XCTFail("expected replay rejection") }
        XCTAssertEqual(error, .replay)
    }

    func testApprovalRejectsTamperExpiryAndSessionMismatch() {
        let now = Date(timeIntervalSince1970: 1_730_000_100)

        var tampered = signedEnvelope()
        tampered["payload"] = ["requestId": "req-1", "sessionId": "sess-1",
                               "kind": "deny"]
        guard case .failure(let tamperError) = verifier().verify(
            envelope: tampered, expectedSessionId: "sess-1", now: now)
        else { return XCTFail("expected bad signature") }
        XCTAssertEqual(tamperError, .badSignature)

        guard case .failure(let sessionError) = verifier().verify(
            envelope: signedEnvelope(), expectedSessionId: "other-session",
            now: now)
        else { return XCTFail("expected session mismatch") }
        XCTAssertEqual(sessionError, .sessionMismatch)

        guard case .failure(let expiryError) = verifier().verify(
            envelope: signedEnvelope(), expectedSessionId: "sess-1",
            now: Date(timeIntervalSince1970: 1_730_000_301))
        else { return XCTFail("expected expiry") }
        XCTAssertEqual(expiryError, .expired)

        var unknownKid = signedEnvelope()
        unknownKid["kid"] = "nope"
        guard case .failure(let kidError) = verifier().verify(
            envelope: unknownKid, expectedSessionId: nil, now: now)
        else { return XCTFail("expected unknown kid") }
        XCTAssertEqual(kidError, .unknownKid("nope"))
    }

    // MARK: Pairing-derived keys

    /// Vector: HS256 key = SHA-256("pairing-token-xyz") raw bytes,
    /// signed by approval/src/signing.mjs.
    func testPairingTokenDerivedHS256Verifies() {
        let provider = PairingApprovalKeyProvider(pairingToken: "pairing-token-xyz")
        XCTAssertTrue(provider.hasHS256Key)
        let verifier = ApprovalDecisionVerifier(keyProvider: provider)
        let envelope: [String: Any] = [
            "v": 1, "alg": "HS256", "kid": "abcdef0123456789",
            "iat": 1_730_000_000, "exp": 1_730_000_300,
            "nonce": "nonce-000000000002",
            "payload": ["requestId": "req-2", "sessionId": "sess-2",
                        "kind": "deny"],
            "sig": "bJPodn_UB6VHmXe-MEANZnTZbxNmBlefwdV0tjoFTWQ",
        ]
        guard case .success(let decision) = verifier.verify(
            envelope: envelope, expectedSessionId: "sess-2",
            now: Date(timeIntervalSince1970: 1_730_000_100))
        else { return XCTFail("expected pairing-derived verification success") }
        XCTAssertEqual(decision.kind, "deny")

        // Once the device fingerprint is known, a foreign kid is refused
        // even with a valid signature under the pairing key.
        provider.registerDevice(publicKey: nil,
                                fingerprint: "abcdef0123456789" + String(repeating: "0", count: 48))
        var foreign = envelope
        foreign["kid"] = "ffffffffffffffff"
        foreign["nonce"] = "nonce-000000000003"
        guard case .failure(let error) = verifier.verify(
            envelope: foreign, expectedSessionId: "sess-2",
            now: Date(timeIntervalSince1970: 1_730_000_100))
        else { return XCTFail("expected unknown kid after fingerprint known") }
        XCTAssertEqual(error, .unknownKid("ffffffffffffffff"))
    }

    func testEd25519PublicKeyParsingSPKIAndRaw() {
        // Same key in SPKI base64 (WebCrypto exportKey form) and raw
        // base64url; both must yield the identical 32 raw bytes.
        let spki = "MCowBQYDK2VwAyEAq1HiVoUsGe+VcJg9D9xX+hElSb0Ax2D5hngrBYj8t9I="
        let raw = "q1HiVoUsGe-VcJg9D9xX-hElSb0Ax2D5hngrBYj8t9I"
        let fromSPKI = PairingApprovalKeyProvider.rawEd25519PublicKey(from: spki)
        let fromRaw = PairingApprovalKeyProvider.rawEd25519PublicKey(from: raw)
        XCTAssertEqual(fromSPKI?.count, 32)
        XCTAssertEqual(fromSPKI, fromRaw)
        XCTAssertNil(PairingApprovalKeyProvider.rawEd25519PublicKey(from: "aGVsbG8="))
        XCTAssertNil(PairingApprovalKeyProvider.rawEd25519PublicKey(from: ""))
    }

    func testPairingStatusURL() {
        XCTAssertEqual(
            SignalingClient.pairingStatusURL(base: "wss://signal.example.com",
                                             pairingID: "pair-1")?.absoluteString,
            "https://signal.example.com/v1/pairings/pair-1")
        XCTAssertEqual(
            SignalingClient.pairingStatusURL(
                base: "ws://127.0.0.1:8787/v1/rooms/room-1/ws",
                pairingID: "pair-1")?.absoluteString,
            "http://127.0.0.1:8787/v1/pairings/pair-1")
    }

    // MARK: Static PWA hosting

    func testStaticFilesResolveAndBlockTraversal() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pwa-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("icons"),
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("<html></html>".utf8).write(
            to: root.appendingPathComponent("index.html"))
        try Data("body{}".utf8).write(to: root.appendingPathComponent("styles.css"))
        try Data("secret".utf8).write(to: root.appendingPathComponent(".env"))

        XCTAssertEqual(StaticFiles.resolve(root: root.path, requestPath: "/")?
            .lastPathComponent, "index.html")
        XCTAssertEqual(StaticFiles.resolve(root: root.path,
                                           requestPath: "/styles.css")?
            .lastPathComponent, "styles.css")
        XCTAssertNil(StaticFiles.resolve(root: root.path,
                                         requestPath: "/../secret.txt"))
        XCTAssertNil(StaticFiles.resolve(root: root.path,
                                         requestPath: "/%2e%2e/secret.txt"))
        XCTAssertNil(StaticFiles.resolve(root: root.path,
                                         requestPath: "/icons/../../secret.txt"))
        XCTAssertNil(StaticFiles.resolve(root: root.path, requestPath: "/.env"))
        XCTAssertNil(StaticFiles.resolve(root: root.path, requestPath: "/missing.js"))

        XCTAssertEqual(StaticFiles.mimeType(forPathExtension: "html"),
                       "text/html; charset=utf-8")
        XCTAssertEqual(StaticFiles.mimeType(forPathExtension: "webmanifest"),
                       "application/manifest+json; charset=utf-8")
        XCTAssertEqual(StaticFiles.mimeType(forPathExtension: "png"), "image/png")
        XCTAssertEqual(StaticFiles.mimeType(forPathExtension: "bin"),
                       "application/octet-stream")
    }
}
