import Observation
import AppKit
import Foundation
import os.log

/// 只读官网的下载重定向，不跟随临时链接，也不在检查版本时请求安装包。
private final class StoreReleaseRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
@Observable
final class UpdateManager {
    typealias ReleaseFetcher = () async throws -> Data
    private enum ReleaseError: Error {
        case unpublished
        case signatureUnavailable(String)
    }

    struct ReleaseInfo: Codable, Equatable {
        struct Asset: Codable, Equatable {
            let name: String
            let browserDownloadURL: URL

            private enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        let tagName: String
        let htmlURL: URL
        let publishedAt: Date
        let assets: [Asset]
        let body: String?

        init(tagName: String, htmlURL: URL, publishedAt: Date, assets: [Asset] = [], body: String? = nil) {
            self.tagName = tagName
            self.htmlURL = htmlURL
            self.publishedAt = publishedAt
            self.assets = assets
            self.body = body
        }

        var normalizedVersion: String {
            UpdateManager.normalize(version: tagName)
        }

        /// 下载资产的允许来源主机。
        ///
        /// `browserDownloadURL` 来自 GitHub API 的应答内容，不经验证就直接下载会让应答
        /// 把更新载荷指向任意主机。这里收窄到 GitHub 自有的两个发布域。
        static let allowedDownloadHosts: Set<String> = [
            "github.com",
            "objects.githubusercontent.com"
        ]

        var dmgURL: URL? {
            let expectedName = AppUpdater.dmgFilename(for: normalizedVersion)
            return assetURL(named: expectedName)
                ?? assetURL(matching: ".dmg")
        }

        var hasSignedAssets: Bool {
            assetURL(named: AppUpdater.dmgFilename(for: normalizedVersion)) != nil &&
                manifestURL != nil && signatureURL != nil
        }

        var manifestURL: URL? {
            assetURL(named: "XIsland-\(normalizedVersion).manifest.json")
        }

        var signatureURL: URL? {
            assetURL(named: "XIsland-\(normalizedVersion).manifest.sig")
        }

        private func assetURL(named expectedName: String) -> URL? {
            assetURL(where: { $0.name.compare(expectedName, options: .caseInsensitive) == .orderedSame })
        }

        private func assetURL(matching fragment: String) -> URL? {
            assetURL(where: { $0.name.localizedCaseInsensitiveContains(fragment) })
        }

        private func assetURL(where predicate: (Asset) -> Bool) -> URL? {
            guard let candidate = assets.first(where: predicate)?.browserDownloadURL,
                  candidate.scheme?.lowercased() == "https", candidate.user == nil, candidate.password == nil,
                  candidate.port == nil, let host = candidate.host?.lowercased(),
                  Self.allowedDownloadHosts.contains(host) else {
                return nil
            }
            return candidate
        }

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case publishedAt = "published_at"
            case assets
            case body
        }

        private enum Publication: String, CodingKey { case draft, prerelease }

        init(from decoder: any Decoder) throws {
            let flags = try decoder.container(keyedBy: Publication.self)
            if try flags.decodeIfPresent(Bool.self, forKey: .draft) == true ||
                flags.decodeIfPresent(Bool.self, forKey: .prerelease) == true {
                throw ReleaseError.unpublished
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tagName = try container.decode(String.self, forKey: .tagName)
            htmlURL = try container.decode(URL.self, forKey: .htmlURL)
            publishedAt = try container.decode(Date.self, forKey: .publishedAt)
            assets = try container.decodeIfPresent([Asset].self, forKey: .assets) ?? []
            body = try container.decodeIfPresent(String.self, forKey: .body)
        }
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case updateAvailable(version: String)
        case readyToInstall(version: String)
        case installing(stage: String)
        case failed(message: String)
    }

    var state: State = .idle
    var latestRelease: ReleaseInfo?
    var lastCheckedAt: Date?

    /// 是否开启自动检查更新（默认开启）
    var autoCheckForUpdates: Bool {
        get { AppPreferences.defaults.bool(forKey: "autoCheckForUpdates") }
        set { AppPreferences.defaults.set(newValue, forKey: "autoCheckForUpdates") }
    }

    /// 是否在发现新版后后台自动下载并验签（默认开启）
    var autoDownloadUpdates: Bool {
        get { AppPreferences.defaults.bool(forKey: "autoDownloadUpdates") }
        set { AppPreferences.defaults.set(newValue, forKey: "autoDownloadUpdates") }
    }

    /// 是否在已验签就绪且系统空闲时自动安装并重启（默认关闭）
    var autoInstallUpdates: Bool {
        get { AppPreferences.defaults.bool(forKey: "autoInstallUpdates") }
        set {
            AppPreferences.defaults.set(newValue, forKey: "autoInstallUpdates")
            if newValue {
                scheduleIdleInstallCheckIfNeeded()
            } else {
                stopIdleInstallTimer()
            }
        }
    }

    /// 由 AppDelegate 注入空闲判定（无待办交互、无草稿、无活跃会话、无手机连接）。
    @ObservationIgnored var isIdleForAutoInstall: () -> Bool = { false }

    @ObservationIgnored private let fetchReleaseData: ReleaseFetcher
    @ObservationIgnored private let updater: AppUpdater
    @ObservationIgnored private let updatePublicKey: String?
    @ObservationIgnored private let updateKeyID: String?
    @ObservationIgnored private let installedAppPathOverride: String?
    @ObservationIgnored private var autoCheckTimer: Timer?
    @ObservationIgnored private var idleInstallTimer: Timer?
    @ObservationIgnored private var preparedPackage: AppUpdater.PreparedPackage?
    @ObservationIgnored private var isInstalling = false

    static let githubReleaseDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let latestReleaseURL = URL(string: "https://github.com/Meteorkid/XIsland/releases/latest")!
    init(
        fetchReleaseData: ReleaseFetcher? = nil,
        updater: AppUpdater = AppUpdater(),
        currentVersion: String = UpdateManager.bundleVersion,
        updatePublicKey: String? = AppUpdater.expectedUpdatePublicKey,
        updateKeyID: String? = AppUpdater.expectedUpdateKeyID,
        installedAppPathOverride: String? = nil
    ) {
        self.currentVersion = Self.normalize(version: currentVersion)
        self.fetchReleaseData = fetchReleaseData ?? {
            try await Self.fetchLatestReleaseData(currentVersion: currentVersion, using: Self.loadMetadata)
        }
        self.updater = updater
        self.updatePublicKey = updatePublicKey
        self.updateKeyID = updateKeyID
        self.installedAppPathOverride = installedAppPathOverride
        // 注册默认设置（统一三个更新开关默认值：检查开、下载开、安装关）
        AppPreferences.defaults.register(defaults: [
            "autoCheckForUpdates": true,
            "autoDownloadUpdates": true,
            "autoInstallUpdates": false,
        ])
    }

    /// 启动自动检查更新（应用启动时调用）
    func startAutoCheck() {
        stopAutoCheck()
        guard autoCheckForUpdates else { return }

        // 启动时立即检查一次，若开启自动下载则在后台静默完成验签准备。
        Task { @MainActor in
            await checkForUpdatesAndMaybePrepare()
        }

        // 每 24 小时检查一次
        autoCheckTimer = Timer.scheduledTimer(withTimeInterval: 86400, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.autoCheckForUpdates else { return }
                await self.checkForUpdatesAndMaybePrepare()
            }
        }
    }

    /// 停止自动检查与空闲安装定时器
    func stopAutoCheck() {
        autoCheckTimer?.invalidate()
        autoCheckTimer = nil
        stopIdleInstallTimer()
    }

    private func stopIdleInstallTimer() {
        idleInstallTimer?.invalidate()
        idleInstallTimer = nil
    }

    private func scheduleIdleInstallCheckIfNeeded() {
        stopIdleInstallTimer()
        guard autoInstallUpdates, preparedPackage != nil else { return }
        idleInstallTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.attemptAutoInstallIfIdle()
            }
        }
    }

    /// 检查更新；若发现新版且开启「自动下载更新」，后台静默下载并校验签名。
    func checkForUpdatesAndMaybePrepare() async {
        await checkForUpdates()
        guard autoDownloadUpdates, case .updateAvailable = state else { return }
        await prepareUpdateInBackground()
    }

    /// 仅下载并验证更新包到本地缓存（进入 `.readyToInstall`），不打断用户当前任务。
    func prepareUpdateInBackground() async {
        guard !isInstalling, state != .checking, let release = latestRelease,
              let dmgURL = release.dmgURL,
              Self.isRemoteVersionNewer(release.normalizedVersion, than: currentVersion) else {
            return
        }
        if let existing = preparedPackage, existing.version == release.normalizedVersion,
           FileManager.default.fileExists(atPath: existing.dmgURL.path) {
            state = .readyToInstall(version: existing.version)
            if autoInstallUpdates { await attemptAutoInstallIfIdle() }
            return
        }
        guard updater.installImpl == nil else { return }
        isInstalling = true
        defer { isInstalling = false }

        let publicKey = updatePublicKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let signedManifestRequired = requiresSignedManifest
        if signedManifestRequired, !release.hasSignedAssets {
            state = .failed(message: Self.missingReleaseFiles)
            return
        }
        var expectedSHA256: String?
        if let body = release.body {
            expectedSHA256 = Self.extractSHA256(from: body, for: AppUpdater.dmgFilename(for: release.normalizedVersion))
            if expectedSHA256 == nil, !signedManifestRequired { return }
        } else if !signedManifestRequired {
            return
        }

        state = .installing(stage: "downloading")
        do {
            updater.cleanupPreparedPackage(preparedPackage)
            preparedPackage = nil
            let package = try await updater.prepareVerifiedPackage(
                version: release.normalizedVersion,
                releaseURL: dmgURL,
                appPath: installedAppPath,
                runningVersion: currentVersion,
                expectedSHA256: expectedSHA256,
                manifestURL: signedManifestRequired ? release.manifestURL : nil,
                signatureURL: signedManifestRequired ? release.signatureURL : nil,
                expectedPublicKey: publicKey,
                expectedKeyID: updateKeyID
            )
            preparedPackage = package
            state = .readyToInstall(version: package.version)
            if autoInstallUpdates {
                scheduleIdleInstallCheckIfNeeded()
                await attemptAutoInstallIfIdle()
            }
        } catch {
            // 后台自动准备失败时保留发现新版状态，用户仍可手动重试下载安装。
            state = .updateAvailable(version: release.normalizedVersion)
        }
    }

    func attemptAutoInstallIfIdle() async {
        guard autoInstallUpdates, !isInstalling,
              case .readyToInstall = state,
              preparedPackage != nil,
              isIdleForAutoInstall() else {
            return
        }
        stopIdleInstallTimer()
        await installUpdate()
    }

    let currentVersion: String

    nonisolated private static var bundleVersion: String {
        let rawVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        return Self.normalize(version: rawVersion)
    }

    var installedAppPath: String {
        if let installedAppPathOverride { return installedAppPathOverride }
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            return bundleURL.path
        }

        if let bundleIdentifier = Bundle.main.bundleIdentifier,
           let installedURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return installedURL.path
        }

        return "/Applications/X Island.app"
    }

    nonisolated static func normalize(version: String) -> String {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, first == "v" || first == "V" else {
            return trimmed
        }
        return String(trimmed.dropFirst())
    }

    nonisolated static func isRemoteVersionNewer(_ remote: String, than local: String) -> Bool {
        guard let remoteParts = normalizedVersionParts(remote),
              let localParts = normalizedVersionParts(local) else {
            return false
        }
        let upperBound = max(remoteParts.count, localParts.count)

        for index in 0..<upperBound {
            let remotePart = index < remoteParts.count ? remoteParts[index] : 0
            let localPart = index < localParts.count ? localParts[index] : 0

            if remotePart > localPart {
                return true
            }
            if remotePart < localPart {
                return false
            }
        }

        return false
    }

    nonisolated private static func normalizedVersionParts(_ version: String) -> [Int]? {
        let components = normalize(version: version).split(
            separator: ".",
            omittingEmptySubsequences: false
        )
        guard !components.isEmpty else { return nil }

        var parts: [Int] = []
        parts.reserveCapacity(components.count)

        for component in components {
            guard !component.isEmpty else { return nil }
            guard component.allSatisfy({ $0.isNumber }) else { return nil }
            guard let value = Int(component) else { return nil }
            parts.append(value)
        }

        return parts
    }

    func checkForUpdates() async {
        guard state != .checking, !isInstalling else { return }
        state = .checking

        do {
            let data = try await fetchReleaseData()
            try Task.checkCancellation()
            let release = try Self.githubReleaseDecoder.decode(ReleaseInfo.self, from: data)
            applyCheckResult(release)
        } catch is CancellationError {
            state = .idle
        } catch let urlError as URLError where urlError.code == .cancelled {
            state = .idle
        } catch {
            latestRelease = nil
            state = .failed(message: Self.checkFailureMessage(error))
            lastCheckedAt = Date()
        }
    }

    private static func checkFailureMessage(_ error: Error) -> String {
        // 只显示可操作的错误类别，不把 URL 或系统返回的详细信息带进界面。
        let zh = L10n.isChinese
        if case .signatureUnavailable(let version) = error as? ReleaseError {
            return zh ? "官网有 \(version)，但暂时无法获取签名文件。请稍后重新检查。" :
                "Version \(version) is available, but its signature files are unreachable. Check again later."
        }
        switch (error as? URLError)?.code {
        case .notConnectedToInternet:
            return zh ? "当前处于离线状态，联网后请重新检查。" : "You are offline. Reconnect and check again."
        case .timedOut:
            return zh ? "检查更新超时，请稍后重试。" : "The update check timed out. Try again shortly."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost:
            return zh ? "无法连接更新服务，请检查网络后重试。" : "Cannot connect to the update service. Check your connection and retry."
        default:
            return zh ? "未能确认正式版信息，请稍后重新检查。" : "Cannot verify release information. Check again shortly."
        }
    }

    func applyCheckResult(_ release: ReleaseInfo) {
        latestRelease = release
        lastCheckedAt = Date()

        guard Self.normalizedVersionParts(release.normalizedVersion) != nil else {
            state = .failed(message: "Malformed release version: \(release.tagName)")
            return
        }

        guard Self.isRemoteVersionNewer(release.normalizedVersion, than: currentVersion) else {
            state = .upToDate
            return
        }

        if requiresSignedManifest && !release.hasSignedAssets {
            latestRelease = nil
            state = .failed(message: Self.missingReleaseFiles)
            return
        }
        state = .updateAvailable(version: release.normalizedVersion)
    }

    private var requiresSignedManifest: Bool {
        !(updatePublicKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private static var missingReleaseFiles: String {
        L10n.isChinese ? "发布文件或签名清单不完整，请稍后重新检查。" : "Release files or signatures are missing. Check again later."
    }

    /// 菜单与设置共用一个明确告知重启的操作。切换版本或重新检查期间不复用旧按钮。
    var installActionTitle: String? {
        guard let release = latestRelease, release.dmgURL != nil,
              Self.isRemoteVersionNewer(release.normalizedVersion, than: currentVersion),
              !requiresSignedManifest || release.hasSignedAssets else { return nil }
        let version = release.normalizedVersion
        switch state {
        case .updateAvailable(let selected) where selected == version: break
        case .readyToInstall(let selected) where selected == version:
            return L10n.isChinese ? "重启并更新至 \(version)" : "Restart & Update to \(version)"
        case .failed: break
        default: return nil
        }
        return L10n.isChinese ? "更新至 \(version) 并重启" : "Update to \(version) & Restart"
    }

    var checkActionTitle: String {
        if state == .checking { return L10n.isChinese ? "正在检查…" : "Checking…" }
        return L10n.isChinese ? "检查更新" : "Check for Updates"
    }

    var statusTitle: String {
        let zh = L10n.isChinese
        switch state {
        case .idle: return zh ? "待检查" : "Idle"
        case .checking: return checkActionTitle
        case .upToDate: return zh ? "已是最新版本" : "Up to date"
        case .updateAvailable(let version): return zh ? "发现新版本 \(version)" : "Version \(version) available"
        case .readyToInstall(let version): return zh ? "\(version) 已就绪" : "\(version) ready to install"
        case .installing(let stage):
            if !zh { return stage.capitalized }
            switch stage {
            case "downloading": return "正在下载并校验…"
            case "mounting": return "正在挂载…"
            case "restarting": return "正在重启…"
            default: return "正在安装…"
            }
        case .failed: return zh ? "更新未完成" : "Update failed"
        }
    }

    func installUpdate() async {
        guard !isInstalling, state != .checking else { return }
        isInstalling = true
        defer { isInstalling = false }
        guard let release = latestRelease else {
            state = .failed(message: "No release is available to install.")
            return
        }
        guard let dmgURL = release.dmgURL else {
            state = .failed(message: "No DMG asset is available for this release.")
            return
        }

        guard Self.isRemoteVersionNewer(release.normalizedVersion, than: currentVersion) else {
            state = .upToDate
            return
        }
        let publicKey = updatePublicKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let signedManifestRequired = requiresSignedManifest
        if signedManifestRequired, !release.hasSignedAssets {
            state = .failed(message: Self.missingReleaseFiles)
            return
        }

        var expectedSHA256: String?
        if let body = release.body {
            let dmgFilename = AppUpdater.dmgFilename(for: release.normalizedVersion)
            expectedSHA256 = Self.extractSHA256(from: body, for: dmgFilename)
            if expectedSHA256 == nil, !signedManifestRequired {
                os_log(.info, "SHA256 not found in release notes for %{public}@", dmgFilename)
                state = .failed(message: "Release notes 中未包含 SHA256 校验和，无法验证下载完整性。请手动下载安装。")
                return
            }
        } else if !signedManifestRequired {
            state = .failed(message: "Release notes 为空，无法验证下载完整性。请手动下载安装。")
            return
        }

        let stageHandler: @MainActor (AppUpdaterStage) -> Void = { [weak self] stage in
            self?.state = .installing(stage: Self.installStageDescription(for: stage))
        }

        do {
            stopIdleInstallTimer()
            if updater.installImpl == nil,
               let prepared = preparedPackage,
               prepared.version == release.normalizedVersion,
               FileManager.default.fileExists(atPath: prepared.dmgURL.path) {
                preparedPackage = nil
                try await updater.installPreparedPackage(
                    prepared,
                    appPath: installedAppPath,
                    onStage: stageHandler
                )
            } else {
                if let stale = preparedPackage {
                    updater.cleanupPreparedPackage(stale)
                    preparedPackage = nil
                }
                try await updater.install(
                    version: release.normalizedVersion,
                    releaseURL: dmgURL,
                    appPath: installedAppPath,
                    runningVersion: currentVersion,
                    expectedSHA256: expectedSHA256,
                    manifestURL: signedManifestRequired ? release.manifestURL : nil,
                    signatureURL: signedManifestRequired ? release.signatureURL : nil,
                    expectedPublicKey: publicKey,
                    expectedKeyID: updateKeyID,
                    onStage: stageHandler
                )
            }
            state = .idle
        } catch let issue as AppUpdaterError {
            let zh = L10n.isChinese
            switch issue {
            case .installationChanged:
                latestRelease = nil
                state = .failed(message: zh ? "磁盘上的应用已经变化。请从「应用程序」重新打开 X Island 后检查。" : issue.localizedDescription)
            case .readOnlyLocation:
                latestRelease = nil
                state = .failed(message: zh ? "当前位置不可写。请将 X Island 放入可写的「应用程序」目录后打开。" : issue.localizedDescription)
            case .relaunchFailed:
                state = .failed(message: zh ? "无法启动安装助手，原应用未被替换。" : issue.localizedDescription)
            case .downloadFailed:
                state = .failed(message: zh ? "无法下载更新文件，请检查网络后重试。" : issue.localizedDescription)
            case .updateSignatureFailed, .integrityCheckFailed, .codeSigningFailed:
                latestRelease = nil
                state = .failed(message: zh ? "更新文件与签名或版本不匹配，已停止安装。请重新检查更新。" : issue.localizedDescription)
            default:
                state = .failed(message: issue.localizedDescription)
            }
        } catch {
            state = .failed(message: L10n.isChinese ? "安装更新失败，请重新检查。" : "Unable to install the update.")
        }
    }

    nonisolated private static func extractSHA256(from releaseBody: String, for filename: String) -> String? {
        let escapedFilename = NSRegularExpression.escapedPattern(for: filename)
        let pattern = "\(escapedFilename).*?([a-fA-F0-9]{64})"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(releaseBody.startIndex..., in: releaseBody)
        guard let match = regex.firstMatch(in: releaseBody, options: [], range: range),
              let hashRange = Range(match.range(at: 1), in: releaseBody) else {
            return nil
        }
        return String(releaseBody[hashRange])
    }

    func applyFixture(_ fixture: AppTestFixture.UpdateFixture?) {
        latestRelease = fixture?.release
        lastCheckedAt = nil

        guard let fixture else {
            state = .idle
            return
        }

        switch fixture.state {
        case .idle:
            state = .idle
        case .checking:
            state = .checking
            lastCheckedAt = Date()
        case .upToDate:
            state = .upToDate
            lastCheckedAt = Date()
        case .updateAvailable:
            state = .updateAvailable(version: fixture.version ?? fixture.release?.normalizedVersion ?? "")
            lastCheckedAt = Date()
        case .installing:
            state = .installing(stage: fixture.stage ?? "downloading")
            lastCheckedAt = Date()
        case .failed:
            state = .failed(message: fixture.message ?? "Fixture configured failure.")
            lastCheckedAt = Date()
        }
    }

    nonisolated private static func installStageDescription(for stage: AppUpdaterStage) -> String {
        switch stage {
        case .downloading:
            return "downloading"
        case .mounting:
            return "mounting"
        case .installing:
            return "installing"
        case .relaunching:
            return "restarting"
        }
    }

    nonisolated private static func releaseTag(from finalURL: URL) throws -> String {
        let pathComponents = finalURL.pathComponents
        guard finalURL.scheme == "https", finalURL.host?.lowercased() == "github.com",
              finalURL.user == nil, finalURL.password == nil, finalURL.port == nil,
              pathComponents.count == 6,
              pathComponents[1].lowercased() == "meteorkid",
              pathComponents[2].lowercased() == "xisland",
              pathComponents[3] == "releases",
              pathComponents[4] == "tag"
        else {
            throw URLError(.badServerResponse)
        }

        let tag = pathComponents[5]
        guard tag.range(of: #"^[vV]?[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              normalizedVersionParts(tag) != nil else {
            throw URLError(.badServerResponse)
        }

        return tag
    }

    nonisolated static func releaseDataFromLatestRedirectURL(_ finalURL: URL, checkedAt: Date, body: String? = nil) throws -> Data {
        let tag = try releaseTag(from: finalURL)
        // GitHub API 的匿名配额只有 60 次/小时；配额耗尽时仍要用可预测的
        // Release 资产 URL 还原 DMG、清单和签名，避免界面直接失去 Install 按钮。
        let normalizedVersion = normalize(version: tag)
        let assetNames = [
            AppUpdater.dmgFilename(for: normalizedVersion),
            "XIsland-\(normalizedVersion).manifest.json",
            "XIsland-\(normalizedVersion).manifest.sig"
        ]
        let assetBase = "https://github.com/Meteorkid/XIsland/releases/download/\(tag)/"
        let assets: [[String: String]] = assetNames.compactMap { name in
            guard let url = URL(string: assetBase + name) else { return nil }
            return [
                "name": name,
                "browser_download_url": url.absoluteString
            ]
        }

        var payload: [String: Any] = [
            "tag_name": tag,
            "html_url": finalURL.absoluteString,
            "published_at": ISO8601DateFormatter().string(from: checkedAt),
            "assets": assets
        ]
        if let body {
            payload["body"] = body
        }

        return try JSONSerialization.data(withJSONObject: payload)
    }

    private static func checkFallbackAllowed(after error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError || error is ReleaseError { throw error }
        if let code = (error as? URLError)?.code, code == .cancelled || code == .notConnectedToInternet {
            throw error
        }
    }

    static func loadMetadata(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url == AppUpdater.storeDownloadURL {
            return try await URLSession.shared.data(for: request, delegate: StoreReleaseRedirect())
        }
        return try await URLSession.shared.data(for: request)
    }

    static func fetchLatestReleaseData(
        currentVersion: String = UpdateManager.bundleVersion,
        using load: (URLRequest) async throws -> (Data, URLResponse)
    ) async throws -> Data {
        var headRequest = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        headRequest.httpMethod = "HEAD"
        headRequest.setValue("XIsland", forHTTPHeaderField: "User-Agent")

        // 网页入口和 API 各自可用。网页查不到版本时直接请求正式发行记录。
        var redirect: (tag: String, data: Data)?
        do {
            let (_, response) = try await load(headRequest)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let url = http.url {
                let data = try releaseDataFromLatestRedirectURL(url, checkedAt: Date())
                // 已安装相同或更新的版本，无须再占用 API 配额或等待发布说明。
                if !isRemoteVersionNewer(url.lastPathComponent, than: currentVersion) {
                    try Task.checkCancellation()
                    return data
                }
                redirect = (url.lastPathComponent, data)
            }
        } catch {
            try checkFallbackAllowed(after: error)
        }
        try Task.checkCancellation()

        let path = redirect.map { "tags/\($0.tag)" } ?? "latest"
        let api = URL(string: "https://api.github.com/repos/Meteorkid/XIsland/releases/")!
        var request = URLRequest(url: api.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 8)
        request.setValue("XIsland", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await load(request)
            guard let http = response as? HTTPURLResponse,
                  http.url == request.url, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let release = try githubReleaseDecoder.decode(ReleaseInfo.self, from: data)
            guard try releaseTag(from: release.htmlURL) == release.tagName,
                  redirect == nil || redirect?.tag == release.tagName else { throw URLError(.badServerResponse) }
            try Task.checkCancellation()
            return data
        } catch {
            try checkFallbackAllowed(after: error)
            // API 限流时仍能按官方标签定位带签名的发布附件。
            if let redirect { return redirect.data }
        }
        try Task.checkCancellation()
        var store = URLRequest(url: AppUpdater.storeDownloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        store.httpMethod = "HEAD"
        let (_, response) = try await load(store)
        try Task.checkCancellation()
        let data = try storeReleaseData(response)
        let release = try githubReleaseDecoder.decode(ReleaseInfo.self, from: data)
        if isRemoteVersionNewer(release.normalizedVersion, than: currentVersion) {
            // 官网仅提供 DMG。两个 GitHub 入口都失败时，先确认原签名文件仍可访问。
            guard let manifest = release.manifestURL, let signature = release.signatureURL else {
                throw ReleaseError.signatureUnavailable(release.normalizedVersion)
            }
            for url in [manifest, signature] {
                do {
                    // 正常 GET 可能可用，即使代理禁止了对 GitHub 的 HEAD 请求。
                    let probe = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
                    let (bytes, response) = try await load(probe)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                          (1...65536).contains(bytes.count), http.mimeType != "text/html" else {
                        throw URLError(.badServerResponse)
                    }
                } catch {
                    try checkFallbackAllowed(after: error)
                    throw ReleaseError.signatureUnavailable(release.normalizedVersion)
                }
            }
        }
        return data
    }

    private static func storeReleaseData(_ response: URLResponse) throws -> Data {
        guard let http = response as? HTTPURLResponse, http.url == AppUpdater.storeDownloadURL,
              http.statusCode == 302,
              let location = http.value(forHTTPHeaderField: "Location"), let target = URL(string: location),
              target.scheme == "https", target.host?.lowercased().hasSuffix(".r2.cloudflarestorage.com") == true,
              target.user == nil, target.password == nil, target.port == nil else {
            throw URLError(.badServerResponse)
        }
        let tail = Array(target.pathComponents.suffix(4))
        guard tail.count == 4, tail[0] == "releases", tail[1] == "xisland",
              tail[2].range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              tail[3] == AppUpdater.dmgFilename(for: tail[2]),
              let tagURL = URL(string: "https://github.com/Meteorkid/XIsland/releases/tag/v\(tail[2])") else {
            throw URLError(.badServerResponse)
        }
        // 只保留版本，不记录有时效的存储 URL。安装时仍须取得原始签名清单。
        return try releaseDataFromLatestRedirectURL(tagURL, checkedAt: Date())
    }
}
