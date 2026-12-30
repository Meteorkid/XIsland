import Foundation

/// Stage-3 bridge between the main app's real approval interception and
/// the companion mac-host (companion-48h): when a PendingPermission is
/// enqueued, forward it to mac-host `POST /api/approval-request` so the
/// phone sees a structured approval card; poll the receipt and route the
/// signed phone decision back through the exact requestID.
///
/// Default OFF: enabled only when XISLAND_COMPANION_APPROVAL_TOKEN is set
/// (URL via XISLAND_COMPANION_APPROVAL_URL, default loopback mac-host).
/// No new listening surface; outbound loopback/LAN only. Failures are
/// silent by design: the island card remains the source of truth and a
/// dead mac-host must never block or auto-decide a permission.
@MainActor
final class CompanionApprovalAdapter {
    static let shared = CompanionApprovalAdapter()

    /// Injectable transport for tests: (method, path, body) -> JSON object.
    /// Production uses URLSession against mac-host; tests simulate the
    /// mac-host + guest decision without any network.
    typealias Transport = @Sendable (String, String, [String: Any]?) async -> [String: Any]?

    private let environmentURL: URL?
    private let environmentToken: String?
    private var baseURL: URL?
    private var token: String?
    private let transport: Transport?
    private let pollIntervalNanoseconds: UInt64
    private var inFlight: Set<UUID> = []

    var isEnabled: Bool { token != nil && (baseURL != nil || transport != nil) }

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         transport: Transport? = nil,
         pollIntervalNanoseconds: UInt64 = 1_000_000_000) {
        let rawURL = environment["XISLAND_COMPANION_APPROVAL_URL"]
            ?? "http://127.0.0.1:48765"
        environmentURL = URL(string: rawURL)
        let rawToken = environment["XISLAND_COMPANION_APPROVAL_TOKEN"]
        environmentToken = (rawToken?.isEmpty == false) ? rawToken : nil
        baseURL = environmentURL
        token = environmentToken
        self.transport = transport
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
    }

    /// 由桌面端「手机查看端」设置页在内存里注入当前会话的地址与令牌，免配环境变量。
    func configure(url: URL, token: String) {
        guard !token.isEmpty else {
            clearConfiguration()
            return
        }
        baseURL = url
        self.token = token
    }

    /// 停止桌面端配对服务时回退到启动环境变量（通常为空，保持默认关闭）。
    func clearConfiguration() {
        baseURL = environmentURL
        token = environmentToken
    }

    /// Forward one enqueued permission. `onDecision(kind, text)` runs on
    /// the main actor with the phone's terminal decision and returns
    /// whether it was applied (requestID-exact routing is the caller's).
    func forward(sessionId: String, request: PendingPermission,
                 onDecision: @escaping @MainActor (String, String?) -> Bool) {
        guard isEnabled, !inFlight.contains(request.id) else { return }
        inFlight.insert(request.id)
        let ttlMs = max(1_000, min(290_000,
                                   request.expiresAt.timeIntervalSinceNow * 1000))
        let body: [String: Any] = [
            "id": request.id.uuidString,
            "sessionId": sessionId,
            "agent": request.requestingAgent.rawValue,
            "title": request.tool,
            "category": "approval",
            "risk": request.canApprove ? "medium" : "high",
            "action": request.description,
            "params": [
                "tool": request.tool,
                "filePath": request.filePath ?? "",
                "canApprove": request.canApprove ? "true" : "false",
            ],
            "ttlMs": ttlMs,
        ]
        Task { [weak self] in
            guard let self = self else { return }
            defer { self.inFlight.remove(request.id) }
            guard await self.post(path: "/api/approval-request", body: body) != nil
            else { return }
            let deadline = Date().addingTimeInterval(ttlMs / 1000)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: pollIntervalNanoseconds)
                guard let receipt = await self.get(
                    path: "/api/approval-requests/\(request.id.uuidString)"),
                      let inner = receipt["request"] as? [String: Any],
                      let status = inner["status"] as? String else { continue }
                if status == "pending" { continue }
                if let kind = inner["decision"] as? String {
                    _ = onDecision(kind, inner["decisionText"] as? String)
                }
                return
            }
        }
    }

    /// Withdraw the phone card when the island decided first.
    func cancel(requestID: UUID) {
        guard isEnabled else { return }
        Task { _ = await post(path: "/api/approval-requests/\(requestID.uuidString)/cancel",
                              body: [:]) }
    }

    private func post(path: String, body: [String: Any]) async -> [String: Any]? {
        await request(method: "POST", path: path, body: body)
    }

    private func get(path: String) async -> [String: Any]? {
        await request(method: "GET", path: path, body: nil)
    }

    private func request(method: String, path: String,
                         body: [String: Any]?) async -> [String: Any]? {
        if let transport = transport {
            guard token != nil else { return nil }
            return await transport(method, path, body)
        }
        guard let baseURL = baseURL, let token = token else { return nil }
        var urlRequest = URLRequest(url: baseURL.appendingPathComponent(path))
        urlRequest.httpMethod = method
        urlRequest.timeoutInterval = 5
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body = body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let (data, response) = try? await URLSession.shared.data(for: urlRequest),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
