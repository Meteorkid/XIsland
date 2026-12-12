import AppKit
import Foundation
import MeteorLicenseCore
import Observation
import SwiftUI

@MainActor
@Observable
final class SoftwareLicenseController {
    enum PresentationMode: Equatable { case setup, trial, licensed, recovering, rebind, unavailable }

    private(set) var state: SoftwareLicenseState
    private(set) var lastError: String?
    private(set) var isBusy = false
    private(set) var hasStoredAuthorization: Bool
    private(set) var canRecoverAuthorizationAutomatically: Bool
    @ObservationIgnored var onAccessChange: ((Bool) -> Void)?
    @ObservationIgnored private let session: SoftwareLicenseSession?
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let workspaceNotifications: NotificationCenter
    @ObservationIgnored private var hasHadAuthorization: Bool
    @ObservationIgnored private var heartbeat: Timer?
    @ObservationIgnored private var deadlineTimer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var requestGeneration: UInt64 = 0
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var lastOnlineCheck = Date.distantPast
    private let refreshInterval: TimeInterval = 15 * 60
    private let recoveryInterval: TimeInterval = 60

    var allowsAccess: Bool { state.allowsAccess }
    var isKnownFirstUse: Bool {
        state == .needsConnection && !hasStoredAuthorization && !hasHadAuthorization
            && !canRecoverAuthorizationAutomatically
    }
    var offersRebinding: Bool {
        guard session != nil, !allowsAccess, !isKnownFirstUse else { return false }
        if case .blocked = state { return true }
        return state != .unconfigured && !canRecoverAuthorizationAutomatically
    }
    var presentationMode: PresentationMode {
        if case .active(let payload) = state { return payload.kind == .trial ? .trial : .licensed }
        if isKnownFirstUse { return .setup }
        if canRecoverAuthorizationAutomatically { return .recovering }
        return offersRebinding ? .rebind : .unavailable
    }

    init(session: SoftwareLicenseSession, clock: @escaping () -> Date = Date.init,
         workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.session = session
        self.clock = clock
        self.workspaceNotifications = workspaceNotifications
        self.state = session.state
        self.lastError = session.lastError
        self.hasStoredAuthorization = session.hasStoredAuthorization
        self.canRecoverAuthorizationAutomatically = session.canRecoverAuthorizationAutomatically
        self.hasHadAuthorization = session.hasStoredAuthorization
        session.onStateChange = { [weak self] state in
            guard let self, !self.isStopped else { return }
            self.state = state
            self.synchronizeRecoveryState()
            self.lastError = self.session?.lastError
            self.scheduleDeadline()
            self.onAccessChange?(state.allowsAccess)
        }
    }

    private init(error: String) {
        session = nil
        clock = Date.init
        workspaceNotifications = NSWorkspace.shared.notificationCenter
        hasStoredAuthorization = false
        canRecoverAuthorizationAutomatically = false
        hasHadAuthorization = false
        state = .blocked(error)
        lastError = error
    }

    static func live(bundle: Bundle = .main) -> SoftwareLicenseController {
        do {
            let service = "dev.xisland.software-license.v1"
            let identityStore = KeychainLicenseStore(service: service, account: "device")
            let deviceId = try LicenseDeviceIdentity.resolve(store: identityStore)
            let base = bundle.object(forInfoDictionaryKey: "SoftwareLicenseAPIBaseURL") as? String
                ?? "https://www.imagentx.top"
            guard let url = URL(string: base), url.scheme == "https", url.host != nil,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  url.path.isEmpty || url.path == "/" else {
                return SoftwareLicenseController(error: "授权服务地址配置无效，请联系开发者。")
            }
            let session = SoftwareLicenseSession(
                productId: "xisland", deviceId: deviceId,
                deviceName: String((Host.current().localizedName ?? "Mac").prefix(100)),
                publicKeyBase64: bundle.object(forInfoDictionaryKey: "SoftwareLicensePublicKey") as? String,
                api: SoftwareLicenseAPI(baseURL: url),
                store: KeychainLicenseStore(service: service)
            )
            return SoftwareLicenseController(session: session)
        } catch {
            return SoftwareLicenseController(error: error.localizedDescription)
        }
    }

    func start() {
        guard heartbeat == nil else { return }
        isStopped = false
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkAccessAndRefreshIfNeeded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
        wakeObserver = workspaceNotifications.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.revalidate() }
        }
        scheduleDeadline()
        revalidate()
    }

    func stop() {
        isStopped = true
        requestGeneration &+= 1
        heartbeat?.invalidate()
        heartbeat = nil
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        requestTask?.cancel()
        requestTask = nil
        isBusy = false
        if let wakeObserver {
            workspaceNotifications.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    func checkAccess(now: Date = Date()) {
        guard !isStopped else { return }
        session?.checkAccess(now: now)
        synchronizeState()
    }

    func checkAccessAndRefreshIfNeeded() {
        checkAccess(now: clock())
        let interval = !allowsAccess && canRecoverAuthorizationAutomatically ? recoveryInterval : refreshInterval
        if clock().timeIntervalSince(lastOnlineCheck) >= interval { revalidate() }
    }

    func revalidate() {
        guard !isStopped else { return }
        checkAccess(now: clock())
        guard !isBusy, let session else { return }
        isBusy = true
        requestGeneration &+= 1
        let generation = requestGeneration
        lastOnlineCheck = clock()
        requestTask = Task { [weak self] in
            await session.start()
            guard let self, !self.isStopped, self.requestGeneration == generation else { return }
            self.isBusy = false
            self.synchronizeState()
            self.requestTask = nil
        }
    }

    func activate(code: String) async {
        await perform { session in try await session.activate(code: code) }
    }

    func requestTrial() async {
        await perform { session in try await session.requestTrial() }
    }

    func deactivate() async {
        await perform { session in try await session.deactivate() }
    }

    private func perform(_ operation: @escaping @MainActor (SoftwareLicenseSession) async throws -> Void) async {
        guard !isStopped, !isBusy, let session else { return }
        isBusy = true
        requestGeneration &+= 1
        let generation = requestGeneration
        let task = Task { [weak self] in
            var operationError: String?
            do { try await operation(session) }
            catch { operationError = error.localizedDescription }
            guard let self, !self.isStopped, self.requestGeneration == generation else { return }
            self.isBusy = false
            self.requestTask = nil
            self.synchronizeState(operationError: operationError)
        }
        requestTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func synchronizeState(operationError: String? = nil) {
        guard !isStopped, let session else { return }
        state = session.state
        synchronizeRecoveryState()
        lastError = operationError ?? session.lastError
        scheduleDeadline()
        onAccessChange?(state.allowsAccess)
    }

    private func synchronizeRecoveryState() {
        guard let session else { return }
        hasStoredAuthorization = session.hasStoredAuthorization
        canRecoverAuthorizationAutomatically = session.canRecoverAuthorizationAutomatically
        hasHadAuthorization = hasHadAuthorization || hasStoredAuthorization
    }

    private func scheduleDeadline() {
        deadlineTimer?.invalidate()
        deadlineTimer = nil
        guard !isStopped, let session, let deadline = session.nextDeadline else { return }
        let interval = max(0.01, deadline.timeIntervalSince(session.effectiveNow(now: clock())))
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkAccess() }
        }
        RunLoop.main.add(timer, forMode: .common)
        deadlineTimer = timer
    }
}

private struct SoftwareLicenseControllerKey: EnvironmentKey {
    static let defaultValue: SoftwareLicenseController? = nil
}

extension EnvironmentValues {
    var softwareLicenseController: SoftwareLicenseController? {
        get { self[SoftwareLicenseControllerKey.self] }
        set { self[SoftwareLicenseControllerKey.self] = newValue }
    }
}
