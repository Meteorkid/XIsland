import Foundation

/// Agent-session approval routing (stage 3 closed loop).
///
/// Flow: an agent (or the XIsland app / a local script) submits an
/// approval request through POST /api/approval-request; HostCore
/// broadcasts `approval-request` to every connected phone sink (local WS
/// and, via the signaling bridge, the room guest). The phone answers with
/// a signed decision; after signature verification HostCore hands it here,
/// the router enforces one-shot + session binding + expiry, records the
/// receipt, and the agent polls GET /api/approval-requests/<id> (or the
/// in-process `onReceipt` hook fires) to learn the outcome.
///
/// Pure Foundation, no transport types, so it is unit-testable anywhere.
final class ApprovalRouter {
    struct Request: Equatable {
        var id: String
        var sessionId: String
        var agent: String
        var title: String
        var category: String
        var risk: String
        var action: String
        var params: [String: String]
        var createdAtMs: Double
        var expiresAtMs: Double
        var status: String // pending|approved|denied|modified|answered|expired|cancelled
        var decisionKind: String?
        var decidedAtMs: Double?
        var decisionText: String?

        var isPending: Bool { status == "pending" }

        func wireObject() -> [String: Any] {
            var object: [String: Any] = [
                "requestId": id,
                "id": id,
                "sessionId": sessionId,
                "agent": agent,
                "title": title,
                "category": category,
                "risk": risk,
                "action": action,
                "params": params,
                "status": status,
                "createdAt": createdAtMs,
                "expiresAt": expiresAtMs,
            ]
            if let decisionKind = decisionKind { object["decision"] = decisionKind }
            if let decidedAtMs = decidedAtMs { object["decidedAt"] = decidedAtMs }
            if let decisionText = decisionText { object["decisionText"] = decisionText }
            return object
        }
    }

    enum SubmitError: Error, Equatable, CustomStringConvertible {
        case missingField(String)
        case duplicate(String)
        case badCategory(String)
        case badRisk(String)
        case alreadyExpired

        var description: String {
            switch self {
            case .missingField(let field): return "approval request needs non-empty \(field)"
            case .duplicate(let id): return "duplicate approval request id \(id)"
            case .badCategory(let value): return "unknown category \(value)"
            case .badRisk(let value): return "unknown risk \(value)"
            case .alreadyExpired: return "approval request already expired"
            }
        }
        var code: String {
            switch self {
            case .missingField: return "approval_missing_field"
            case .duplicate: return "approval_duplicate"
            case .badCategory, .badRisk: return "approval_bad_request"
            case .alreadyExpired: return "approval_expired"
            }
        }
    }

    enum DecideError: Error, Equatable, CustomStringConvertible {
        case unknownRequest(String)
        case sessionMismatch
        case alreadyDecided(String)
        case expired

        var description: String {
            switch self {
            case .unknownRequest(let id): return "unknown approval request \(id)"
            case .sessionMismatch: return "decision sessionId does not match request sessionId"
            case .alreadyDecided(let status): return "request already \(status); decisions are one-shot"
            case .expired: return "approval request expired before decision"
            }
        }
        var code: String {
            switch self {
            case .unknownRequest: return "approval_unknown_request"
            case .sessionMismatch: return "approval_session_mismatch"
            case .alreadyDecided: return "approval_already_decided"
            case .expired: return "approval_expired"
            }
        }
    }

    static let categories: Set<String> = ["approval", "question", "alert", "info"]
    static let risks: Set<String> = ["low", "medium", "high", "critical"]
    static let defaultTTLMs: Double = 15 * 60 * 1000
    /// Bounded registry: decided/expired entries are pruned past this.
    var maxEntries = 256

    /// Fired once per terminal receipt (decision, cancel, expiry on read).
    var onReceipt: ((Request) -> Void)?

    private let lock = NSLock()
    private var byId: [String: Request] = [:]
    private var order: [String] = []

    /// Validate + register a request submitted by an agent. `nowMs` is
    /// injectable for tests. Secret-looking param keys are redacted before
    /// the request ever reaches a phone.
    func submit(id: String?, sessionId: String?, agent: String?, title: String?,
                category: String?, risk: String?, action: String?,
                params: [String: String], ttlMs: Double?,
                nowMs: Double = Date().timeIntervalSince1970 * 1000) throws -> Request {
        let requestId = (id?.isEmpty == false) ? id! : UUID().uuidString
        guard let sessionId = sessionId, !sessionId.isEmpty else {
            throw SubmitError.missingField("sessionId")
        }
        guard let agent = agent, !agent.isEmpty else {
            throw SubmitError.missingField("agent")
        }
        guard let title = title, !title.isEmpty else {
            throw SubmitError.missingField("title")
        }
        let resolvedCategory = category ?? "approval"
        guard Self.categories.contains(resolvedCategory) else {
            throw SubmitError.badCategory(resolvedCategory)
        }
        let resolvedRisk = risk ?? "medium"
        guard Self.risks.contains(resolvedRisk) else {
            throw SubmitError.badRisk(resolvedRisk)
        }
        let ttl = min(max(ttlMs ?? Self.defaultTTLMs, 1_000), 24 * 3600 * 1000)
        let request = Request(
            id: requestId, sessionId: sessionId, agent: agent, title: Self.redactText(title),
            category: resolvedCategory, risk: resolvedRisk,
            action: Self.redactText(action ?? ""), params: Self.redacted(params),
            createdAtMs: nowMs, expiresAtMs: nowMs + ttl,
            status: "pending", decisionKind: nil, decidedAtMs: nil,
            decisionText: nil)
        lock.lock()
        defer { lock.unlock() }
        guard byId[requestId] == nil else { throw SubmitError.duplicate(requestId) }
        byId[requestId] = request
        order.append(requestId)
        pruneLocked(nowMs: nowMs)
        return request
    }

    /// Apply a signature-verified decision exactly once.
    func decide(requestId: String, sessionId: String, kind: String,
                text: String?,
                nowMs: Double = Date().timeIntervalSince1970 * 1000) throws -> Request {
        lock.lock()
        guard var request = byId[requestId] else {
            lock.unlock()
            throw DecideError.unknownRequest(requestId)
        }
        guard request.sessionId == sessionId else {
            lock.unlock()
            throw DecideError.sessionMismatch
        }
        if request.isPending && nowMs > request.expiresAtMs {
            request.status = "expired"
            byId[requestId] = request
            lock.unlock()
            onReceipt?(request)
            throw DecideError.expired
        }
        guard request.isPending else {
            let status = request.status
            lock.unlock()
            throw DecideError.alreadyDecided(status)
        }
        request.status = ["approve": "approved", "deny": "denied",
                          "modify": "modified", "answer": "answered"][kind] ?? "answered"
        request.decisionKind = kind
        request.decidedAtMs = nowMs
        request.decisionText = text
        byId[requestId] = request
        lock.unlock()
        onReceipt?(request)
        return request
    }

    @discardableResult
    func cancel(requestId: String,
                nowMs: Double = Date().timeIntervalSince1970 * 1000) -> Request? {
        lock.lock()
        guard var request = byId[requestId], request.isPending else {
            lock.unlock()
            return nil
        }
        request.status = "cancelled"
        request.decidedAtMs = nowMs
        byId[requestId] = request
        lock.unlock()
        onReceipt?(request)
        return request
    }

    func request(id: String,
                 nowMs: Double = Date().timeIntervalSince1970 * 1000) -> Request? {
        lock.lock()
        guard var request = byId[id] else { lock.unlock(); return nil }
        if request.isPending && nowMs > request.expiresAtMs {
            request.status = "expired"
            byId[id] = request
            lock.unlock()
            onReceipt?(request)
            return request
        }
        lock.unlock()
        return request
    }

    func pending(nowMs: Double = Date().timeIntervalSince1970 * 1000) -> [Request] {
        lock.lock()
        var expired: [Request] = []
        var live: [Request] = []
        for id in order {
            guard var request = byId[id], request.isPending else { continue }
            if nowMs > request.expiresAtMs {
                request.status = "expired"
                byId[id] = request
                expired.append(request)
            } else {
                live.append(request)
            }
        }
        lock.unlock()
        for request in expired { onReceipt?(request) }
        return live
    }

    private func pruneLocked(nowMs: Double) {
        guard order.count > maxEntries else { return }
        var kept: [String] = []
        for id in order {
            if kept.count + (order.count - kept.count) <= maxEntries { kept.append(id); continue }
            if let request = byId[id], request.isPending, nowMs <= request.expiresAtMs {
                kept.append(id) // never prune a live request
            } else {
                byId.removeValue(forKey: id)
            }
        }
        order = kept
    }

    private static let secretKeyPattern = try? NSRegularExpression(
        pattern: "(secret|token|password|passwd|api[_-]?key|credential|private)",
        options: [.caseInsensitive])

    // Secrets also hide inside values under innocuous keys
    // ({command: "curl -H 'Authorization: Bearer …'"}); redact both.
    private static let secretValuePatterns: [(String, String)] = [
        ("(\\bBearer\\s+)[A-Za-z0-9._~+/=-]{8,}", "$1•••"),
        ("(\\b(?:secret|token|password|passwd|api[_-]?key|credential|authorization)\\b\\s*[:=]\\s*)[^\\s,;'\"&]+", "$1•••"),
        ("\\b(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16})\\b", "•••"),
        ("(\\b[a-z][a-z0-9+.-]*://)[^/@\\s:]+:[^/@\\s]+@", "$1•••@"),
        ("/(?:Users|home)/[^/\\s'\"]+", "~"),
    ]

    static func redactText(_ text: String) -> String {
        var out = text
        for (pattern, template) in secretValuePatterns {
            guard let regex = try? NSRegularExpression(
                pattern: pattern, options: [.caseInsensitive]) else { continue }
            out = regex.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out),
                withTemplate: template)
        }
        return out
    }

    static func redacted(_ params: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: params.map { key, value in
            let range = NSRange(key.startIndex..., in: key)
            let secret = secretKeyPattern?.firstMatch(in: key, range: range) != nil
            return (key, secret ? "•••" : redactText(value))
        })
    }
}
