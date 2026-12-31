import XCTest
@testable import XIsland

/// Stage-4 end-to-end simulation of the main-app adapter:
/// PendingPermission -> POST mac-host /api/approval-request ->
/// simulated guest decision -> receipt poll -> exact requestID routing
/// back to approve/deny. Transport is injected; no network, no mac-host.
@MainActor
final class CompanionApprovalAdapterTests: XCTestCase {

    /// Thread-safe fake mac-host: records calls, serves scripted receipts.
    final class FakeHost: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [(method: String, path: String, body: [String: Any]?)] = []
        /// requestId -> queue of (status, decision, decisionText)
        var receipts: [String: [(String, String?, String?)]] = [:]
        var postSucceeds = true

        func handle(_ method: String, _ path: String,
                    _ body: [String: Any]?) async -> [String: Any]? {
            recordCall(method, path, body)
            if method == "POST", path == "/api/approval-request" {
                return postSucceeds ? ["ok": true, "status": "pending"] : nil
            }
            if method == "POST", path.hasSuffix("/cancel") {
                return ["ok": true, "status": "cancelled"]
            }
            if method == "GET", path.hasPrefix("/api/approval-requests/") {
                let id = String(path.dropFirst("/api/approval-requests/".count))
                let next = dequeueReceipt(for: id)
                var inner: [String: Any] = ["id": id, "status": next.0]
                if let decision = next.1 { inner["decision"] = decision }
                if let text = next.2 { inner["decisionText"] = text }
                return ["ok": true, "request": inner]
            }
            return nil
        }

        private func recordCall(_ method: String, _ path: String, _ body: [String: Any]?) {
            lock.withLock {
                calls.append((method, path, body))
            }
        }

        private func dequeueReceipt(for id: String) -> (String, String?, String?) {
            lock.withLock {
                var queue = receipts[id] ?? [("pending", nil, nil)]
                let next = queue.count > 1 ? queue.removeFirst() : queue[0]
                receipts[id] = queue
                return next
            }
        }

        var posts: [(String, [String: Any]?)] {
            lock.withLock {
                calls.filter { $0.method == "POST" }.map { ($0.path, $0.body) }
            }
        }
    }

    private func makeAdapter(host: FakeHost, token: String? = "test-token")
        -> CompanionApprovalAdapter {
        var env: [String: String] = [:]
        if let token { env["XISLAND_COMPANION_APPROVAL_TOKEN"] = token }
        return CompanionApprovalAdapter(
            environment: env,
            transport: { method, path, body in await host.handle(method, path, body) },
            pollIntervalNanoseconds: 1_000_000) // 1ms polls in tests
    }

    private func makePermission(tool: String = "Bash",
                                canApprove: Bool = true,
                                expiresIn: TimeInterval = 120) -> PendingPermission {
        var permission = PendingPermission(
            requestingAgent: .claudeCode, tool: tool,
            description: "run \(tool)", diff: nil,
            filePath: "/tmp/demo.txt", respond: { _ in })
        permission.canApprove = canApprove
        permission.expiresAt = Date().addingTimeInterval(expiresIn)
        return permission
    }

    private func waitUntil(_ condition: @escaping () -> Bool,
                           timeout: TimeInterval = 3) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    // MARK: - Disabled by default

    func testDisabledWithoutTokenNeverPosts() async {
        let host = FakeHost()
        let adapter = makeAdapter(host: host, token: nil)
        XCTAssertFalse(adapter.isEnabled)
        adapter.forward(sessionId: "s1", request: makePermission()) { _, _ in true }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(host.posts.isEmpty)
    }

    // MARK: - Approve closed loop

    func testApproveLoopPostsExactRequestAndRoutesDecision() async {
        let host = FakeHost()
        let permission = makePermission()
        host.receipts[permission.id.uuidString] = [
            ("pending", nil, nil),
            ("approved", "approve", nil),
        ]
        let adapter = makeAdapter(host: host)
        var decisions: [(String, String?)] = []
        adapter.forward(sessionId: "session-42", request: permission) { kind, text in
            decisions.append((kind, text))
            return true
        }
        await waitUntil { decisions.count == 1 }
        XCTAssertEqual(decisions.first?.0, "approve")

        let post = host.posts.first
        XCTAssertEqual(post?.0, "/api/approval-request")
        XCTAssertEqual(post?.1?["id"] as? String, permission.id.uuidString)
        XCTAssertEqual(post?.1?["sessionId"] as? String, "session-42")
        XCTAssertEqual(post?.1?["title"] as? String, "Bash")
        XCTAssertEqual(post?.1?["risk"] as? String, "medium")
        let ttl = post?.1?["ttlMs"] as? Double ?? 0
        XCTAssertGreaterThan(ttl, 1_000)
        XCTAssertLessThanOrEqual(ttl, 290_000)
    }

    // MARK: - Deny carries text; high risk when canApprove == false

    func testDenyLoopCarriesDecisionText() async {
        let host = FakeHost()
        let permission = makePermission(tool: "Write", canApprove: false)
        host.receipts[permission.id.uuidString] = [
            ("denied", "deny", "先别写这个文件"),
        ]
        let adapter = makeAdapter(host: host)
        var decisions: [(String, String?)] = []
        adapter.forward(sessionId: "s2", request: permission) { kind, text in
            decisions.append((kind, text))
            return true
        }
        await waitUntil { decisions.count == 1 }
        XCTAssertEqual(decisions.first?.0, "deny")
        XCTAssertEqual(decisions.first?.1, "先别写这个文件")
        XCTAssertEqual(host.posts.first?.1?["risk"] as? String, "high")
    }

    // MARK: - Exact requestID matching with two concurrent requests

    func testConcurrentRequestsRouteByExactRequestID() async {
        let host = FakeHost()
        let first = makePermission(tool: "Bash")
        let second = makePermission(tool: "Write")
        host.receipts[first.id.uuidString] = [("approved", "approve", nil)]
        host.receipts[second.id.uuidString] = [("denied", "deny", "no")]
        let adapter = makeAdapter(host: host)
        var routed: [UUID: String] = [:]
        adapter.forward(sessionId: "s", request: first) { kind, _ in
            routed[first.id] = kind; return true
        }
        adapter.forward(sessionId: "s", request: second) { kind, _ in
            routed[second.id] = kind; return true
        }
        await waitUntil { routed.count == 2 }
        XCTAssertEqual(routed[first.id], "approve")
        XCTAssertEqual(routed[second.id], "deny")
        XCTAssertEqual(Set(host.posts.compactMap { $0.1?["id"] as? String }),
                       [first.id.uuidString, second.id.uuidString])
    }

    // MARK: - Duplicate forward is de-duplicated while in flight

    func testDuplicateForwardWhileInFlightPostsOnce() async {
        let host = FakeHost()
        let permission = makePermission()
        host.receipts[permission.id.uuidString] = [("pending", nil, nil)]
        let adapter = makeAdapter(host: host)
        adapter.forward(sessionId: "s", request: permission) { _, _ in true }
        adapter.forward(sessionId: "s", request: permission) { _, _ in true }
        await waitUntil { host.posts.count >= 1 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(host.posts.count, 1)
    }

    // MARK: - Expired / cancelled receipts never fabricate a decision

    func testExpiredReceiptDoesNotCallDecision() async {
        let host = FakeHost()
        let permission = makePermission(expiresIn: 30)
        host.receipts[permission.id.uuidString] = [("expired", nil, nil)]
        let adapter = makeAdapter(host: host)
        var called = false
        adapter.forward(sessionId: "s", request: permission) { _, _ in
            called = true; return true
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(called)
    }

    // MARK: - Dead mac-host is silent (island stays source of truth)

    func testPostFailureIsSilent() async {
        let host = FakeHost()
        host.postSucceeds = false
        let adapter = makeAdapter(host: host)
        var called = false
        adapter.forward(sessionId: "s", request: makePermission()) { _, _ in
            called = true; return true
        }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(called)
        XCTAssertEqual(host.posts.count, 1)
    }

    // MARK: - Cancel withdraws the phone card

    func testCancelPostsToCancelEndpoint() async {
        let host = FakeHost()
        let adapter = makeAdapter(host: host)
        let id = UUID()
        adapter.cancel(requestID: id)
        await waitUntil { host.posts.count == 1 }
        XCTAssertEqual(host.posts.first?.0,
                       "/api/approval-requests/\(id.uuidString)/cancel")
    }

    // MARK: - TTL clamped to hook lease

    func testTTLClampedTo290Seconds() async {
        let host = FakeHost()
        let permission = makePermission(expiresIn: 3_600)
        host.receipts[permission.id.uuidString] = [("approved", "approve", nil)]
        let adapter = makeAdapter(host: host)
        adapter.forward(sessionId: "s", request: permission) { _, _ in true }
        await waitUntil { host.posts.count == 1 }
        XCTAssertEqual(host.posts.first?.1?["ttlMs"] as? Double, 290_000)
    }
}
