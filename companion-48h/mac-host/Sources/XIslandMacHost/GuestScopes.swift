import Foundation

/// Guest-token scopes (bridge protocol v2.1), enforced here on the
/// mac-host as the second line behind the signaling relay — the
/// DataChannel path bypasses the relay, so relay-only enforcement
/// would leave direct traffic ungated.
///
/// The host grants scopes when the pairing is created; redeem binds
/// them to the guest token. This host learns the grant from the
/// signaling welcome / peer-joined / pairing status, and from the
/// server-asserted `guestScopes` stamp on relayed guest envelopes.
/// A scope claim inside guest-controlled payload is never trusted.
///
/// Legacy downgrade: when no grant is known (pre-v2.1 signaling
/// server, old pairing), the guest is treated as view-only instead
/// of the old full control. The operator may explicitly cap or
/// restore scopes with --guest-scopes; that is an opt-in, logged
/// at startup, and intersects with the server grant when both exist.
///
/// Local same-origin WebSocket clients (LAN token) are not guest
/// tokens and are not scope-gated here; see docs/bridge-protocol-v2.md.
struct GuestScopes: OptionSet, Equatable {
    let rawValue: Int

    static let view = GuestScopes(rawValue: 1 << 0)
    static let approve = GuestScopes(rawValue: 1 << 1)
    static let inject = GuestScopes(rawValue: 1 << 2)
    static let all: GuestScopes = [.view, .approve, .inject]
    /// Minimal grant for legacy pairings / unknown grants.
    static let legacyMinimal: GuestScopes = [.view]

    /// Canonical wire order, identical to signaling and the PWA.
    static let wireOrder: [(scope: GuestScopes, name: String)] = [
        (.view, "view"), (.approve, "approve"), (.inject, "inject"),
    ]

    var wireNames: [String] {
        Self.wireOrder.filter { contains($0.scope) }.map { $0.name }
    }

    var description: String {
        let names = wireNames
        return names.isEmpty ? "none" : names.joined(separator: ",")
    }

    /// Parse a wire scope list (["view","approve"]). Nil when the value
    /// is not an array of known scope names — callers treat nil as
    /// "unknown grant" and fall back to legacyMinimal, never to all.
    static func parse(wire value: Any?) -> GuestScopes? {
        guard let list = value as? [Any] else { return nil }
        var scopes: GuestScopes = []
        for entry in list {
            guard let name = entry as? String,
                  let match = wireOrder.first(where: { $0.name == name }) else {
                return nil
            }
            scopes.insert(match.scope)
        }
        return scopes
    }

    /// Parse the --guest-scopes flag value ("view,approve" / "view approve").
    static func parse(flag value: String) -> GuestScopes? {
        let parts = value.split(whereSeparator: { $0 == "," || $0 == " " })
            .map(String.init)
        guard !parts.isEmpty else { return nil }
        return parse(wire: parts)
    }

    // MARK: Required-scope table (mirrors signaling requiredGuestScopes)

    private static let viewControlKinds: Set<String> = [
        "listWindows", "startCapture", "stopCapture", "setQuality",
        "permissions", "ping", "hello", "request-status",
        "request-snapshot", "request-media",
    ]

    /// Scope a guest control kind needs. Unknown kinds require inject
    /// (the highest gate) so a view/approve-only guest cannot smuggle
    /// a novel control past the table.
    static func required(forControlKind kind: String) -> GuestScopes {
        switch kind {
        case "injectText", "text":
            return .inject
        case let kind where viewControlKinds.contains(kind):
            return .view
        default:
            return .inject
        }
    }

    /// Scope an approval decision needs: approve always; answer/modify
    /// carrying injectable text also needs inject, because applying it
    /// types into the frontmost app (HostCore.applyApprovalDecision).
    static func required(forDecisionKind kind: String,
                         text: String?) -> GuestScopes {
        if (kind == "answer" || kind == "modify"),
           let text = text, !text.isEmpty {
            return [.approve, .inject]
        }
        return .approve
    }

    /// Scope the guest must hold to receive a host-originated message
    /// kind (frames / window lists / approval cards / inject receipts).
    /// Nil means unrestricted (hello, progress, state, error receipts).
    static func requiredToReceive(kind: String) -> GuestScopes? {
        switch kind {
        case "frame", "frame-chunk", "windows", "window-list",
             "captureStarted", "captureStopped", "stats", "quality",
             "permissions":
            return .view
        case "approval-request", "approval-resolved", "approval-cancel",
             "approval-result":
            return .approve
        case "injected":
            return .inject
        default:
            return nil
        }
    }
}
