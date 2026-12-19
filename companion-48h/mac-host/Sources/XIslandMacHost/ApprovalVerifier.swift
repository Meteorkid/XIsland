import CryptoKit
import Foundation

/// Verification of signed approval-decision envelopes
/// (bridge-protocol-v2 §三, wire-compatible with approval/src/signing.mjs).
///
/// Envelope: {v:1, alg:"HS256"|"EdDSA", kid, iat, exp, nonce,
///            payload:{requestId, sessionId, kind, …}, sig:base64url}
/// The signature covers canonical JSON (sorted keys, no whitespace) of
/// everything except `sig`.
///
/// Key provisioning is deliberately an injected interface, not baked in.
/// Production source (bridge-protocol-v2 §三, corrected): the HS256 key is
/// SHA-256(pairing QR token) raw bytes — the host created the pairing, so
/// it knows the token; the guest derives the same key from the scanned
/// token. The Ed25519 public key is the devicePublicKey registered at
/// redeem time, fetched by the host from pairing status / welcome.
/// With no key for a kid, verification fails closed — an unverifiable
/// decision is never executed.
enum ApprovalKey {
    /// HMAC-SHA256 shared secret (HS256 path).
    case hmac(Data)
    /// Raw 32-byte Ed25519 public key (EdDSA path).
    case ed25519(Data)
}

/// Supplies the verification key for a (kid, alg) pair, or nil when the
/// kid is unknown. Implementations may consult Keychain / pairing state.
protocol ApprovalKeyProvider {
    func approvalKey(kid: String, alg: String) -> ApprovalKey?
}

/// Static kid -> key map, used by the env-provisioned setup in main.swift
/// and by tests. Pairing-time provisioning can replace it wholesale.
struct StaticApprovalKeyProvider: ApprovalKeyProvider {
    var keysByKid: [String: ApprovalKey]

    func approvalKey(kid: String, alg: String) -> ApprovalKey? {
        guard let key = keysByKid[kid] else { return nil }
        switch (alg, key) {
        case ("HS256", .hmac), ("EdDSA", .ed25519):
            return key
        default:
            return nil // alg/key-type mismatch is an unknown kid, not a fallback
        }
    }
}

struct VerifiedApprovalDecision {
    var requestId: String
    var sessionId: String
    var kind: String // approve | deny | modify | answer
    var payload: [String: Any]
    var kid: String
}

enum ApprovalVerificationError: Error, Equatable, CustomStringConvertible {
    case malformed(String)
    case unsupportedAlg(String)
    case unknownKid(String)
    case notYetValid
    case expired
    case badSignature
    case replay
    case sessionMismatch

    /// Stable wire code for the error envelope sent back to the guest.
    var code: String {
        switch self {
        case .malformed: return "approval_malformed"
        case .unsupportedAlg: return "approval_unsupported_alg"
        case .unknownKid: return "approval_unknown_kid"
        case .notYetValid: return "approval_not_yet_valid"
        case .expired: return "approval_expired"
        case .badSignature: return "approval_bad_signature"
        case .replay: return "approval_replay"
        case .sessionMismatch: return "approval_session_mismatch"
        }
    }

    var description: String {
        switch self {
        case .malformed(let detail): return "malformed approval envelope: \(detail)"
        case .unsupportedAlg(let alg): return "unsupported approval alg: \(alg)"
        case .unknownKid(let kid): return "unknown approval kid: \(kid)"
        case .notYetValid: return "approval envelope issued in the future"
        case .expired: return "approval envelope expired"
        case .badSignature: return "approval signature verification failed"
        case .replay: return "approval nonce already used"
        case .sessionMismatch: return "approval sessionId does not match envelope sessionId"
        }
    }
}

/// Single-use nonce store with expiry pruning (mirrors ReplayGuard in
/// approval/src/signing.mjs). Thread-safe; bounded so a flood of distinct
/// nonces cannot grow memory without limit — at capacity it refuses.
final class ApprovalReplayGuard {
    private var seen: [String: TimeInterval] = [:] // "kid:nonce" -> exp (unix s)
    private let maxEntries: Int
    private let lock = NSLock()

    init(maxEntries: Int = 10_000) {
        self.maxEntries = maxEntries
    }

    func checkAndAdd(kid: String, nonce: String, expiresAt: TimeInterval,
                     now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let nowSec = now.timeIntervalSince1970
        seen = seen.filter { $0.value > nowSec }
        let key = kid + ":" + nonce
        if seen[key] != nil { return false }
        if seen.count >= maxEntries { return false }
        seen[key] = expiresAt
        return true
    }
}

final class ApprovalDecisionVerifier {
    private let keyProvider: ApprovalKeyProvider
    private let replayGuard: ApprovalReplayGuard
    private let maxSkewSec: TimeInterval

    init(keyProvider: ApprovalKeyProvider,
         replayGuard: ApprovalReplayGuard = ApprovalReplayGuard(),
         maxSkewSec: TimeInterval = 60) {
        self.keyProvider = keyProvider
        self.replayGuard = replayGuard
        self.maxSkewSec = maxSkewSec
    }

    /// Verify structure, session binding, expiry, signature and nonce.
    /// `expectedSessionId` is the sessionId on the outer v2 envelope when
    /// present: a decision must not land on a different session than the
    /// one it was routed with (bridge-protocol-v2 §一).
    func verify(envelope: [String: Any],
                expectedSessionId: String?,
                now: Date = Date()) -> Result<VerifiedApprovalDecision, ApprovalVerificationError> {
        // -- structure ------------------------------------------------------
        guard let v = Self.intValue(envelope["v"]), v == 1 else {
            return .failure(.malformed("v must be 1"))
        }
        guard let alg = envelope["alg"] as? String, !alg.isEmpty else {
            return .failure(.malformed("alg is required"))
        }
        guard alg == "HS256" || alg == "EdDSA" else {
            return .failure(.unsupportedAlg(alg))
        }
        guard let kid = envelope["kid"] as? String, !kid.isEmpty, kid.count <= 128,
              let nonce = envelope["nonce"] as? String,
              nonce.count >= 16, nonce.count <= 128,
              let sig = envelope["sig"] as? String, !sig.isEmpty, sig.count <= 512,
              let iat = Self.intValue(envelope["iat"]),
              let exp = Self.intValue(envelope["exp"]),
              let payload = envelope["payload"] as? [String: Any] else {
            return .failure(.malformed("kid/nonce/sig/iat/exp/payload missing or mistyped"))
        }
        guard let requestId = payload["requestId"] as? String, !requestId.isEmpty,
              let sessionId = payload["sessionId"] as? String, !sessionId.isEmpty,
              let kind = payload["kind"] as? String,
              ["approve", "deny", "modify", "answer"].contains(kind) else {
            return .failure(.malformed("payload needs requestId, sessionId and a decision kind"))
        }
        if let expectedSessionId = expectedSessionId, !expectedSessionId.isEmpty,
           expectedSessionId != sessionId {
            return .failure(.sessionMismatch)
        }

        // -- key + validity window ------------------------------------------
        guard let key = keyProvider.approvalKey(kid: kid, alg: alg) else {
            return .failure(.unknownKid(kid))
        }
        // Bound lifetime: a far-future exp turns a captured envelope into
        // a long-lived bearer token and pins its replay-guard entry.
        guard exp > iat, exp - iat <= 15 * 60 else {
            return .failure(.malformed("envelope lifetime must be 1...900s"))
        }
        let nowSec = now.timeIntervalSince1970
        if TimeInterval(iat) > nowSec + maxSkewSec { return .failure(.notYetValid) }
        if TimeInterval(exp) <= nowSec { return .failure(.expired) }

        // -- signature over canonical JSON of everything except sig ---------
        var signingObject = envelope
        signingObject.removeValue(forKey: "sig")
        guard let canonical = CanonicalJSON.encode(signingObject) else {
            return .failure(.malformed("envelope is not canonicalizable JSON"))
        }
        guard let signature = Self.base64URLDecode(sig) else {
            return .failure(.malformed("sig is not base64url"))
        }
        let signatureOK: Bool
        switch key {
        case .hmac(let secret):
            signatureOK = HMAC<SHA256>.isValidAuthenticationCode(
                signature, authenticating: Data(canonical.utf8),
                using: SymmetricKey(data: secret))
        case .ed25519(let rawPublicKey):
            if let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawPublicKey) {
                signatureOK = publicKey.isValidSignature(signature, for: Data(canonical.utf8))
            } else {
                signatureOK = false
            }
        }
        guard signatureOK else { return .failure(.badSignature) }

        // -- single use ------------------------------------------------------
        guard replayGuard.checkAndAdd(kid: kid, nonce: nonce,
                                      expiresAt: TimeInterval(exp), now: now) else {
            return .failure(.replay)
        }
        return .success(VerifiedApprovalDecision(
            requestId: requestId, sessionId: sessionId, kind: kind,
            payload: payload, kid: kid))
    }

    static func intValue(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, !CanonicalJSON.isBool(number) else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(),
              double >= -9_007_199_254_740_992, double <= 9_007_199_254_740_992 else { return nil }
        return number.int64Value
    }

    static func base64URLDecode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}

/// Canonical JSON identical to approval/src/signing.mjs `canonicalize`:
/// sorted keys, no whitespace, JS JSON.stringify string escaping and
/// number formatting for the values approval envelopes actually carry
/// (strings, integers, booleans, nested objects/arrays). Non-integral
/// doubles use Swift's shortest round-trip form, which matches JS for
/// ordinary magnitudes; exponent-form edge cases are out of scope and
/// would simply fail verification (fail closed, never fail open).
enum CanonicalJSON {
    static func encode(_ value: Any) -> String? {
        switch value {
        case let string as String:
            return encodeString(string)
        case let number as NSNumber:
            if isBool(number) { return number.boolValue ? "true" : "false" }
            let double = number.doubleValue
            guard double.isFinite else { return nil }
            if double == double.rounded(), abs(double) <= 9_007_199_254_740_992 {
                return String(number.int64Value)
            }
            return String(double)
        case let array as [Any]:
            var parts: [String] = []
            for element in array {
                guard let encoded = encode(element) else { return nil }
                parts.append(encoded)
            }
            return "[" + parts.joined(separator: ",") + "]"
        case let object as [String: Any]:
            var parts: [String] = []
            for key in object.keys.sorted() {
                guard let raw = object[key], let encoded = encode(raw) else { return nil }
                parts.append(encodeString(key) + ":" + encoded)
            }
            return "{" + parts.joined(separator: ",") + "}"
        case is NSNull:
            return "null"
        default:
            return nil
        }
    }

    static func isBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID()
    }

    /// JSON.stringify-compatible string escaping: only `"` , `\` and
    /// control characters are escaped; non-ASCII passes through as UTF-8.
    static func encodeString(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }
}

/// Pairing-bound key provider. The HS256 secret is derived once from the
/// pairing QR token; the Ed25519 device public key and the expected kid
/// (device fingerprint, first 16 chars per protocol) are registered when
/// the host learns them from pairing status / welcome, which can happen
/// after the socket connects — hence the lock and mutable state.
///
/// kid policy: before the fingerprint is known, the HS256 key answers
/// for any kid (the room is bound to exactly one pairing, and the key
/// itself is the secret). Once the fingerprint is known, only its
/// 16-char prefix (or the full fingerprint) is accepted.
final class PairingApprovalKeyProvider: ApprovalKeyProvider {
    private let hmacSecret: Data?
    private var ed25519PublicKey: Data?
    private var deviceFingerprint: String?
    private let lock = NSLock()

    init(pairingToken: String?) {
        if let pairingToken = pairingToken, !pairingToken.isEmpty {
            // SHA-256(token UTF-8) raw bytes. The PWA must derive the
            // identical bytes from the scanned token string.
            hmacSecret = SHA256.hash(data: Data(pairingToken.utf8))
                .withUnsafeBytes { Data($0) }
        } else {
            hmacSecret = nil
        }
    }

    var hasHS256Key: Bool { hmacSecret != nil }

    /// Register the redeemed device's public key. `publicKey` is the
    /// devicePublicKey string from pairing status: base64/base64url of
    /// either the raw 32-byte Ed25519 key or its SPKI DER wrapping
    /// (44 bytes), or PEM text. Returns false when unparseable — the
    /// HS256 path remains available either way.
    @discardableResult
    func registerDevice(publicKey: String?, fingerprint: String?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let fingerprint = fingerprint, !fingerprint.isEmpty {
            deviceFingerprint = fingerprint
        }
        guard let publicKey = publicKey,
              let raw = Self.rawEd25519PublicKey(from: publicKey) else {
            return false
        }
        ed25519PublicKey = raw
        return true
    }

    func approvalKey(kid: String, alg: String) -> ApprovalKey? {
        lock.lock()
        defer { lock.unlock() }
        if let fingerprint = deviceFingerprint {
            let expectedPrefix = String(fingerprint.prefix(16))
            guard kid == expectedPrefix || kid == fingerprint else { return nil }
        }
        switch alg {
        case "HS256":
            return hmacSecret.map { ApprovalKey.hmac($0) }
        case "EdDSA":
            return ed25519PublicKey.map { ApprovalKey.ed25519($0) }
        default:
            return nil
        }
    }

    /// Extract the raw 32-byte Ed25519 public key from the registered
    /// devicePublicKey. SPKI DER for Ed25519 is a fixed 12-byte prefix
    /// (30 2a 30 05 06 03 2b 65 70 03 21 00) + 32 raw bytes; WebCrypto
    /// exportKey("spki") produces exactly that. NOTE: exact PWA export
    /// format (SPKI base64 vs raw base64url) is 待 Mac 验证 against the
    /// real PWA; both are accepted here so either works.
    static func rawEd25519PublicKey(from registered: String) -> Data? {
        var text = registered.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("-----BEGIN") {
            text = text.components(separatedBy: .newlines)
                .filter { !$0.hasPrefix("-----") }
                .joined()
        }
        text = text.filter { !$0.isWhitespace }
        guard let decoded = ApprovalDecisionVerifier.base64URLDecode(text)
                ?? Data(base64Encoded: text) else { return nil }
        if decoded.count == 32 { return decoded }
        let spkiPrefix: [UInt8] = [0x30, 0x2a, 0x30, 0x05, 0x06, 0x03,
                                   0x2b, 0x65, 0x70, 0x03, 0x21, 0x00]
        if decoded.count == spkiPrefix.count + 32,
           Array(decoded.prefix(spkiPrefix.count)) == spkiPrefix {
            return decoded.suffix(32)
        }
        return nil
    }
}

/// Tries providers in order; first key wins. Lets the pairing-derived
/// provider be primary with env-provisioned static keys as fallback.
struct CompositeApprovalKeyProvider: ApprovalKeyProvider {
    var providers: [ApprovalKeyProvider]

    func approvalKey(kid: String, alg: String) -> ApprovalKey? {
        for provider in providers {
            if let key = provider.approvalKey(kid: kid, alg: alg) {
                return key
            }
        }
        return nil
    }
}
