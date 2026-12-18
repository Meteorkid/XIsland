import Foundation

/// 三路路径探测与选择（clean-room 纯逻辑，镜像 pwa/path-probe.mjs）。
/// 梯队：lan > ipv6 > stun > relay-chunk > state，零中转（无 TURN）。
/// 隐私：只输出路径类型与 RTT，绝不保存/上报 IP、端口、candidate 原文。
/// 首帧优先：state 起步永不黑屏，分片帧先到先显示，直连通了再切换；
/// 审批在途集合跨切换保留，ack 才移除。
enum PathKind: String, CaseIterable {
    case lan, ipv6, stun, relayChunk = "relay-chunk", state
    var label: String {
        switch self {
        case .lan: return "直连（局域网）"
        case .ipv6: return "直连（IPv6）"
        case .stun: return "NAT 穿透"
        case .relayChunk: return "信令分片"
        case .state: return "状态模式"
        }
    }
    var baseScore: Double {
        switch self {
        case .lan: return 400
        case .ipv6: return 350
        case .stun: return 300
        case .relayChunk: return 150
        case .state: return 50
        }
    }
    func score(rttMs: Double?) -> Double {
        baseScore - min(max(rttMs ?? 300, 0), 2000) / 10
    }
}

enum PathProbe {
    /// 公共 STUN 只回显映射地址给本机，不传画面/审批；
    /// 服务器可见请求来源 IP 与时间，可在配对配置关闭（空数组）。
    static let defaultStunServers = [
        "stun:stun.l.google.com:19302",
        "stun:stun1.l.google.com:19302",
        "stun:stun.cloudflare.com:3478",
    ]

    /// ICE candidate 类型 + 地址 → 路径类型。地址只进不出。
    static func classify(candidateType: String, address: String) -> PathKind {
        switch candidateType {
        case "srflx", "prflx": return .stun
        case "relay": return .state // 零中转：出现也不用
        case "host":
            let a = address.lowercased()
            if a.hasSuffix(".local") { return .lan }
            if a.contains(":") {
                let linkLocal = a.hasPrefix("fe8") || a.hasPrefix("fe9")
                    || a.hasPrefix("fea") || a.hasPrefix("feb")
                let ula = a.hasPrefix("fc") || a.hasPrefix("fd")
                return (linkLocal || ula || a == "::1") ? .lan : .ipv6
            }
            if isPrivateV4(a) || a.isEmpty { return .lan }
            return .stun // 公网 IPv4 host
        default: return .state
        }
    }

    static func isPrivateV4(_ a: String) -> Bool {
        let parts = a.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return false }
        let (x, y) = (parts[0], parts[1])
        return x == 10 || x == 127 || (x == 172 && (16...31).contains(y))
            || (x == 192 && y == 168) || (x == 169 && y == 254)
            || (x == 100 && (64...127).contains(y))
    }
}

struct PathSelector {
    private(set) var current: PathKind = .state
    private(set) var currentRttMs: Double?
    private var alive: [PathKind: Double?] = [.state: nil]
    private(set) var pendingApprovals: Set<String> = []
    var upgradeMargin: Double = 20

    @discardableResult
    mutating func report(_ kind: PathKind, rttMs: Double? = nil) -> PathKind {
        alive[kind] = rttMs
        if kind == current { currentRttMs = rttMs; return current }
        if kind.score(rttMs: rttMs) > current.score(rttMs: currentRttMs) + upgradeMargin {
            current = kind; currentRttMs = rttMs
        }
        return current
    }

    @discardableResult
    mutating func fail(_ kind: PathKind) -> PathKind {
        alive.removeValue(forKey: kind)
        guard kind == current else { return current }
        var best: (PathKind, Double?) = (.state, nil)
        for (k, rtt) in alive where k.score(rttMs: rtt) > best.0.score(rttMs: best.1) {
            best = (k, rtt)
        }
        current = best.0; currentRttMs = best.1
        return current
    }

    mutating func trackApproval(_ id: String) { pendingApprovals.insert(id) }
    mutating func ackApproval(_ id: String) { pendingApprovals.remove(id) }
    /// 切换后需在新路径重发的审批（原样保留，不丢）。
    var approvalsToReplay: [String] { pendingApprovals.sorted() }

    /// UI 文案：只有类型与 RTT。
    var uiText: String {
        guard let rtt = currentRttMs else { return current.label }
        return "\(current.label) · \(Int(rtt.rounded()))ms"
    }
}
