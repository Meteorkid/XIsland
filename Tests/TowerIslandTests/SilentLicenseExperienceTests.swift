import AppKit
import CryptoKit
import MeteorLicenseCore
import XCTest
@testable import XIsland

@MainActor
final class SilentLicenseExperienceTests: XCTestCase {
    func testPresentationDistinguishesFirstUseTrialPaidAndRecoveringBindings() throws {
        let fresh = try fixture(kind: nil)
        let trial = try fixture(kind: "trial")
        let paid = try fixture(kind: "lifetime")
        let expired = try fixture(kind: "lifetime", expired: true)
        let missingToken = try fixture(kind: "monthly", expired: true, token: nil)
        let unreadable = try fixture(kind: nil, unreadable: true)
        let fixtures = [fresh, trial, paid, expired, missingToken, unreadable]
        defer { fixtures.forEach { $0.controller.stop() } }

        XCTAssertEqual(fixtures.map(\.controller.presentationMode), [.setup, .trial, .licensed, .recovering, .rebind, .recovering])
        XCTAssertEqual(fixtures.map(\.controller.isKnownFirstUse), [true, false, false, false, false, false])
        XCTAssertTrue(paid.controller.allowsAccess)
        XCTAssertFalse(expired.controller.allowsAccess, "静默恢复不能放行过期租约")
        for item in [paid, expired, unreadable] {
            XCTAssertFalse(SoftwareLicenseView.showsActivationForm(mode: item.controller.presentationMode,
                offersRebinding: item.controller.offersRebinding, requestedRebinding: false))
        }
        for item in [fresh, trial] {
            XCTAssertTrue(SoftwareLicenseView.showsActivationForm(mode: item.controller.presentationMode,
                offersRebinding: item.controller.offersRebinding, requestedRebinding: false))
        }
        XCTAssertTrue(SoftwareLicenseView.showsActivationForm(mode: .rebind,
            offersRebinding: true, requestedRebinding: true))
    }

    func testBoundExpiredStartupAndGatedActionsStaySilentUntilExplicitLicenseEntry() async throws {
        let fixture = try fixture(kind: "lifetime", expired: true)
        defer { fixture.controller.stop() }
        var presentations = 0
        let app = makeApp(controller: fixture.controller, present: { presentations += 1 })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        try await waitUntil { !fixture.controller.isBusy }
        XCTAssertFalse(app.licensedRuntimeRunning)
        XCTAssertEqual(presentations, 0)
        app.routeSettingsScene()
        app.showIntegrationSetup()
        app.application(NSApp, open: [URL(string: "xisland://xisland/show")!])
        XCTAssertEqual(presentations, 0)
        app.openSoftwareLicense()
        XCTAssertEqual(presentations, 1, "明确点击软件授权仍可管理绑定")
    }

    func testKnownFirstUseStillPresentsInitialSetupButStorageFailureDoesNot() async throws {
        for unreadable in [false, true] {
            let fixture = try fixture(kind: nil, unreadable: unreadable)
            defer { fixture.controller.stop() }
            var presentations = 0
            let app = makeApp(controller: fixture.controller, present: { presentations += 1 })
            app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            try await waitUntil { !fixture.controller.isBusy }
            XCTAssertEqual(presentations, unreadable ? 0 : 1)
        }
    }

    func testExpiryAndServerRejectionStopRuntimeWithoutShowingActivation() async throws {
        for status in [503, 403] {
            let transport = SilentLicenseTransport(steps: [.reply(status,
                Data("{\"error\":\"fixture failure\",\"code\":\"device_revoked\"}".utf8))])
            let fixture = try fixture(kind: "monthly", transport: transport)
            defer { fixture.controller.stop() }
            var presentations = 0
            var stops = 0
            let app = makeApp(controller: fixture.controller, present: { presentations += 1 }, lockdown: { stops += 1 })
            app.applyLicenseAccess(true)
            fixture.controller.onAccessChange = { app.applyLicenseAccess($0) }
            if status == 503 { fixture.controller.checkAccess(now: fixture.clock.now.addingTimeInterval(3601)) }
            fixture.controller.revalidate()
            try await waitUntil { !fixture.controller.isBusy }
            XCTAssertFalse(app.licensedRuntimeRunning)
            XCTAssertEqual(stops, 1)
            XCTAssertEqual(presentations, 0)
            XCTAssertEqual(fixture.controller.presentationMode, .recovering)
            XCTAssertEqual(fixture.controller.offersRebinding, status == 403)
        }
    }

    func testExpiredBindingRetriesAtSixtySecondsAndCoalescesUntilAutomaticRecovery() async throws {
        let transport = SilentLicenseTransport(steps: [.reply(503, Data("{}".utf8)), .delayed])
        let fixture = try fixture(kind: "lifetime", expired: true, transport: transport)
        defer { fixture.controller.stop() }
        fixture.controller.revalidate()
        try await waitUntil { !fixture.controller.isBusy }
        fixture.clock.now.addTimeInterval(59)
        fixture.controller.checkAccessAndRefreshIfNeeded()
        let countBeforeRetry = await transport.count()
        XCTAssertEqual(countBeforeRetry, 1)
        fixture.clock.now.addTimeInterval(1)
        fixture.controller.checkAccessAndRefreshIfNeeded()
        try await waitUntil { await transport.count() == 2 }
        for _ in 0..<5 { fixture.controller.checkAccessAndRefreshIfNeeded() }
        let requestCount = await transport.count()
        XCTAssertEqual(requestCount, 2)
        let response = try JSONSerialization.data(withJSONObject: [
            "lease": signedLease(key: fixture.key, now: Date(), kind: "lifetime", expired: false),
            "deviceToken": "recovered-fixture-token",
        ])
        await transport.resolve(response)
        try await waitUntil { !fixture.controller.isBusy }
        XCTAssertTrue(fixture.controller.allowsAccess)
        XCTAssertEqual(fixture.controller.presentationMode, .licensed)
        let paths = await transport.paths()
        XCTAssertEqual(paths, ["refresh", "refresh"])
    }

    func testValidBindingKeepsFifteenMinuteScheduleAndFailureDoesNotExposeActivationForm() async throws {
        let transport = SilentLicenseTransport(steps: [.reply(503, Data("{}".utf8)), .reply(503, Data("{}".utf8))])
        let fixture = try fixture(kind: "lifetime", transport: transport)
        defer { fixture.controller.stop() }
        fixture.controller.revalidate()
        try await waitUntil { !fixture.controller.isBusy }
        fixture.clock.now.addTimeInterval(60)
        fixture.controller.checkAccessAndRefreshIfNeeded()
        let countBeforeRetry = await transport.count()
        XCTAssertEqual(countBeforeRetry, 1)
        XCTAssertEqual(fixture.controller.presentationMode, .licensed)
        XCTAssertNotNil(fixture.controller.lastError)
        fixture.clock.now.addTimeInterval(840)
        fixture.controller.checkAccessAndRefreshIfNeeded()
        try await waitUntil { await transport.count() == 2 && !fixture.controller.isBusy }
        fixture.controller.stop()
        fixture.clock.now.addTimeInterval(900)
        fixture.controller.checkAccessAndRefreshIfNeeded()
        let requestCount = await transport.count()
        XCTAssertEqual(requestCount, 2)
    }

    func testDeliberateUnbindingIsNotMisclassifiedAsFirstUse() async throws {
        let fixture = try fixture(kind: "monthly", transport: SilentLicenseTransport(steps: [.reply(200, Data("{}".utf8))]))
        defer { fixture.controller.stop() }
        await fixture.controller.deactivate()
        XCTAssertFalse(fixture.controller.hasStoredAuthorization)
        XCTAssertFalse(fixture.controller.isKnownFirstUse)
        XCTAssertEqual(fixture.controller.presentationMode, .rebind)
    }

    private func makeApp(controller: SoftwareLicenseController, present: @escaping () -> Void,
                         lockdown: @escaping () -> Void = {}) -> AppDelegate {
        _ = NSApplication.shared
        return AppDelegate(testConfiguration: .init(isEnabled: true, fixtureName: nil, fixturePath: nil,
            diagnosticsPath: nil, disableAnimations: true), launchHooks: .init(
                performInitialStartup: { _ in }, performProductionGlobalStartup: { _ in },
                performLicenseLockdown: { _ in lockdown() }, presentSoftwareLicense: { _ in present() }),
            softwareLicense: controller)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await condition()), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let completed = await condition()
        XCTAssertTrue(completed, "隔离授权请求未完成")
    }

    @MainActor private final class Clock { var now = Date() }
    @MainActor private struct Fixture {
        let controller: SoftwareLicenseController
        let key: Curve25519.Signing.PrivateKey
        let clock: Clock
    }

    private func fixture(kind: String?, expired: Bool = false, token: String? = "silent-fixture-token",
                         unreadable: Bool = false, transport: SilentLicenseTransport = .init(steps: [])) throws -> Fixture {
        let key = Curve25519.Signing.PrivateKey()
        let clock = Clock()
        let store = SilentLicenseStore()
        if let kind {
            var record: [String: Any] = ["lease": try signedLease(key: key, now: clock.now, kind: kind, expired: expired),
                "lastSeen": clock.now.timeIntervalSince1970, "serverBlocked": false]
            if let token { record["deviceToken"] = token }
            store.value = try JSONSerialization.data(withJSONObject: record)
        }
        store.unreadable = unreadable
        let session = SoftwareLicenseSession(productId: "xisland", deviceId: String(repeating: "c", count: 64),
            deviceName: "Silent Fixture", publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString(),
            api: .init(baseURL: URL(string: "https://silent-license.invalid")!, transport: transport), store: store)
        return Fixture(controller: SoftwareLicenseController(session: session, clock: { clock.now },
            workspaceNotifications: NotificationCenter()), key: key, clock: clock)
    }

    private func signedLease(key: Curve25519.Signing.PrivateKey, now: Date, kind: String, expired: Bool) throws -> String {
        var payload: [String: Any] = ["version": 1, "productId": "xisland", "deviceId": String(repeating: "c", count: 64),
            "licenseId": "silent-fixture", "kind": kind, "issuedAt": now.timeIntervalSince1970 - 3600,
            "expiresAt": now.timeIntervalSince1970 + (expired ? -1 : 3600)]
        if kind != "lifetime" { payload["entitlementExpiresAt"] = now.timeIntervalSince1970 + 86_400 }
        // 在线响应必须是新近签发；离线过期夹具则保留旧 issuedAt。
        if !expired { payload["issuedAt"] = now.timeIntervalSince1970 - 1 }
        func encoded(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let body = encoded(try JSONSerialization.data(withJSONObject: payload))
        return "MSL1.\(body).\(encoded(try key.signature(for: Data("MSL1.\(body)".utf8))))"
    }
}

private final class SilentLicenseStore: LicenseCredentialStore {
    var value: Data?
    var unreadable = false
    func load() throws -> Data? {
        if unreadable { throw SoftwareLicenseError.storage(-1) }
        return value
    }
    func save(_ data: Data) throws { value = data }
    func delete() throws { value = nil }
}

private actor SilentLicenseTransport: SoftwareLicenseTransport {
    enum Step { case reply(Int, Data), delayed }
    private var steps: [Step]
    private var requests: [URLRequest] = []
    private var pending: CheckedContinuation<(Data, HTTPURLResponse), Never>?
    init(steps: [Step]) { self.steps = steps }
    func count() -> Int { requests.count }
    func paths() -> [String] { requests.compactMap { $0.url?.lastPathComponent } }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !steps.isEmpty else { throw URLError(.notConnectedToInternet) }
        switch steps.removeFirst() {
        case .reply(let status, let body):
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        case .delayed: return await withCheckedContinuation { pending = $0 }
        }
    }
    func resolve(_ data: Data) {
        guard let pending, let url = requests.last?.url else { return }
        self.pending = nil
        pending.resume(returning: (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!))
    }
}
