import XCTest
@testable import XIsland

final class UpdateManagerURLTests: XCTestCase {
    @MainActor
    func testBuildsReleasePayloadFromLatestRedirectURL() throws {
        let checkedAt = ISO8601DateFormatter().date(from: "2026-04-15T06:42:03Z")!
        let payload = try UpdateManager.releaseDataFromLatestRedirectURL(
            URL(string: "https://github.com/Meteorkid/XIsland/releases/tag/v1.2.8")!,
            checkedAt: checkedAt
        )
        let release = try UpdateManager.githubReleaseDecoder.decode(UpdateManager.ReleaseInfo.self, from: payload)

        XCTAssertEqual(release.tagName, "v1.2.8")
        XCTAssertEqual(release.htmlURL, URL(string: "https://github.com/Meteorkid/XIsland/releases/tag/v1.2.8"))
        XCTAssertEqual(release.publishedAt, checkedAt)
        XCTAssertEqual(
            release.dmgURL,
            URL(string: "https://github.com/Meteorkid/XIsland/releases/download/v1.2.8/XIsland-1.2.8.dmg")
        )
        XCTAssertEqual(
            release.manifestURL,
            URL(string: "https://github.com/Meteorkid/XIsland/releases/download/v1.2.8/XIsland-1.2.8.manifest.json")
        )
        XCTAssertEqual(
            release.signatureURL,
            URL(string: "https://github.com/Meteorkid/XIsland/releases/download/v1.2.8/XIsland-1.2.8.manifest.sig")
        )
        XCTAssertEqual(release.assets.count, 3)
    }

    @MainActor
    func testRejectsUnexpectedLatestRedirectURL() {
        XCTAssertThrowsError(
            try UpdateManager.releaseDataFromLatestRedirectURL(
                URL(string: "https://github.com/Meteorkid/XIsland/releases")!,
                checkedAt: Date()
            )
        )
        XCTAssertThrowsError(
            try UpdateManager.releaseDataFromLatestRedirectURL(
                URL(string: "https://github.com/wrong/XIsland/releases/tag/v1.0.0")!,
                checkedAt: Date()
            )
        )
    }

    @MainActor
    func testBuildsReleasePayloadFromLatestRedirectURLWithQueryString() throws {
        let checkedAt = ISO8601DateFormatter().date(from: "2026-04-15T07:30:00Z")!
        let payload = try UpdateManager.releaseDataFromLatestRedirectURL(
            URL(string: "https://github.com/Meteorkid/XIsland/releases/tag/v1.2.9?from=latest")!,
            checkedAt: checkedAt
        )
        let release = try UpdateManager.githubReleaseDecoder.decode(UpdateManager.ReleaseInfo.self, from: payload)

        XCTAssertEqual(release.tagName, "v1.2.9")
        XCTAssertEqual(
            release.dmgURL,
            URL(string: "https://github.com/Meteorkid/XIsland/releases/download/v1.2.9/XIsland-1.2.9.dmg")
        )
        XCTAssertEqual(release.assets.count, 3)
    }

    @MainActor
    func testCheckFindsStableReleaseWhenWebRedirectIsUnavailable() async throws {
        var requests: [String] = []
        let manager = UpdateManager(fetchReleaseData: {
            try await UpdateManager.fetchLatestReleaseData { request in
                let url = try XCTUnwrap(request.url)
                requests.append(url.absoluteString)
                if request.httpMethod == "HEAD" { throw URLError(.timedOut) }
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                let info = #"{"tag_name":"v99.0.0","html_url":"https://github.com/Meteorkid/XIsland/releases/tag/v99.0.0","published_at":"2026-12-27T00:00:00Z","draft":false,"prerelease":false,"assets":[{"name":"XIsland-99.0.0.dmg","browser_download_url":"https://github.com/Meteorkid/XIsland/releases/download/v99.0.0/XIsland-99.0.0.dmg"}]}"#
                return (Data(info.utf8), response)
            }
        })
        await manager.checkForUpdates()
        XCTAssertEqual(requests, [
            "https://github.com/Meteorkid/XIsland/releases/latest",
            "https://api.github.com/repos/Meteorkid/XIsland/releases/latest"
        ])
        XCTAssertEqual(manager.state, .updateAvailable(version: "99.0.0"))
        XCTAssertEqual(manager.latestRelease?.dmgURL?.lastPathComponent, "XIsland-99.0.0.dmg")
    }

    @MainActor
    func testOfficialStoreOffersUpdateWhenReleaseDiscoveryFailsButSignatureFilesAreReachable() async throws {
        var requests: [URLRequest] = []
        let manager = UpdateManager(fetchReleaseData: {
            try await UpdateManager.fetchLatestReleaseData { request in
                requests.append(request)
                let url = try XCTUnwrap(request.url)
                if url.host == "github.com" {
                    // 部分网络只限制 GitHub 的 HEAD，正常 GET 仍能取得签名文件。
                    let status = request.httpMethod == "HEAD" ? 405 : 200
                    let bytes = status == 200 ? Data("test metadata".utf8) : Data()
                    return (bytes, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
                }
                if url.host == "api.github.com" {
                    let limited = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil,
                                                             headerFields: ["X-RateLimit-Remaining": "0"]))
                    return (Data(), limited)
                }
                let redirect = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: [
                    "Location": "https://fixture.r2.cloudflarestorage.com/downloads/releases/xisland/99.0.0/XIsland-99.0.0.dmg?temporary=sample"
                ]))
                return (Data(), redirect)
            }
        })
        await manager.checkForUpdates()
        XCTAssertEqual(requests.count, 5)
        XCTAssertEqual(requests.first(where: { $0.url == AppUpdater.storeDownloadURL })?.httpMethod, "HEAD")
        XCTAssertEqual(requests.suffix(2).map(\.httpMethod), ["GET", "GET"])
        XCTAssertEqual(requests.suffix(2).compactMap { $0.url?.lastPathComponent },
                       ["XIsland-99.0.0.manifest.json", "XIsland-99.0.0.manifest.sig"])
        XCTAssertEqual(manager.state, .updateAvailable(version: "99.0.0"))
        let release = try XCTUnwrap(manager.latestRelease)
        XCTAssertEqual(release.manifestURL?.lastPathComponent, "XIsland-99.0.0.manifest.json")
        XCTAssertEqual(release.signatureURL?.lastPathComponent, "XIsland-99.0.0.manifest.sig")
        XCTAssertFalse(release.assets.contains { $0.browserDownloadURL.query != nil })
        XCTAssertEqual(release.htmlURL.host, "github.com")
    }

    @MainActor
    func testOnlyAcceptStableReleaseRedirectsFromOfficialRepository() {
        for path in [
            "http://github.com/Meteorkid/XIsland/releases/tag/v3.0.0",
            "https://other.example/Meteorkid/XIsland/releases/tag/v3.0.0",
            "https://github.com/Meteorkid/XIsland/releases/tag/v3.0.0/extra",
            "https://github.com/Meteorkid/XIsland/releases/tag/v3.0.1-beta",
            "https://github.com/Meteorkid/XIsland/releases/tag/v3%2F0%2F0"
        ] {
            XCTAssertThrowsError(try UpdateManager.releaseDataFromLatestRedirectURL(URL(string: path)!, checkedAt: Date()), path)
        }
    }

    @MainActor
    func testCurrentVersionNeedsNoAPIRequestAndIgnoresCachedRedirects() async throws {
        var requests: [URLRequest] = []
        let current = "3.0.0"
        let data = try await UpdateManager.fetchLatestReleaseData(currentVersion: current) { request in
            requests.append(request)
            let url = try XCTUnwrap(URL(string: "https://github.com/Meteorkid/XIsland/releases/tag/v\(current)"))
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(), response)
        }
        let release = try UpdateManager.githubReleaseDecoder.decode(UpdateManager.ReleaseInfo.self, from: data)
        XCTAssertEqual(release.normalizedVersion, current)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(requests.first?.httpMethod, "HEAD")
    }

    @MainActor
    func testCancellationStopsBeforeBackupEndpoints() async {
        var count = 0
        let manager = UpdateManager(fetchReleaseData: {
            try await UpdateManager.fetchLatestReleaseData { _ in
                count += 1
                throw URLError(.cancelled)
            }
        })
        await manager.checkForUpdates()
        XCTAssertEqual(count, 1)
        XCTAssertEqual(manager.state, .idle)
        XCTAssertNil(manager.lastCheckedAt)
    }

    @MainActor
    func testRateLimitWithValidTagKeepsSignedDownloadURLs() async throws {
        let data = try await UpdateManager.fetchLatestReleaseData(currentVersion: "2.5.2") { request in
            let url = try XCTUnwrap(request.url)
            if request.httpMethod == "HEAD" {
                let tag = URL(string: "https://github.com/Meteorkid/XIsland/releases/tag/v3.0.0")!
                return (Data(), try XCTUnwrap(HTTPURLResponse(url: tag, statusCode: 200, httpVersion: nil, headerFields: nil)))
            }
            XCTAssertEqual(url.path, "/repos/Meteorkid/XIsland/releases/tags/v3.0.0")
            return (Data(), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)))
        }
        let release = try UpdateManager.githubReleaseDecoder.decode(UpdateManager.ReleaseInfo.self, from: data)
        XCTAssertEqual(release.normalizedVersion, "3.0.0")
        XCTAssertEqual(release.dmgURL?.lastPathComponent, "XIsland-3.0.0.dmg")
        XCTAssertNotNil(release.manifestURL)
        XCTAssertNotNil(release.signatureURL)
    }

    @MainActor
    func testRejectsWrongProductOrMismatchedStoreLocation() async throws {
        for location in [
            "https://example.com/releases/xisland/3.0.0/XIsland-3.0.0.dmg",
            "https://a.r2.cloudflarestorage.com/releases/xnook/3.0.0/XIsland-3.0.0.dmg",
            "https://a.r2.cloudflarestorage.com/releases/xisland/3.0.0/XIsland-2.5.2.dmg",
            "http://a.r2.cloudflarestorage.com/releases/xisland/3.0.0/XIsland-3.0.0.dmg"
        ] {
            do {
                _ = try await UpdateManager.fetchLatestReleaseData { request in
                    guard let url = request.url, url == AppUpdater.storeDownloadURL else { throw URLError(.timedOut) }
                    return (Data(), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                                                 headerFields: ["Location": location])))
                }
                XCTFail("Expected rejection")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .badServerResponse)
            }
        }
    }

    @MainActor
    func testUpdateCheckExplainsTimeoutWithoutRequestDetails() async {
        let manager = UpdateManager(fetchReleaseData: {
            throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://fixture.example/?secret=sample"])
        })
        await manager.checkForUpdates()
        guard case .failed(let message) = manager.state else { return XCTFail("Expected a timeout") }
        XCTAssertTrue(message.contains("超时") || message.contains("timed out"))
        XCTAssertFalse(message.contains("secret"))
    }

    @MainActor
    func testReleaseAPIWillNotOfferAPrereleaseWithAStableLookingVersion() async {
        let manager = UpdateManager(fetchReleaseData: {
            try await UpdateManager.fetchLatestReleaseData { request in
                guard let url = request.url, url.host == "api.github.com" else { throw URLError(.cannotFindHost) }
                let payload = #"{"tag_name":"v99.0.0","html_url":"https://github.com/Meteorkid/XIsland/releases/tag/v99.0.0","published_at":"2026-12-27T00:00:00Z","prerelease":true}"#
                return (Data(payload.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200,
                                                                       httpVersion: nil, headerFields: nil)))
            }
        })
        await manager.checkForUpdates()
        XCTAssertNil(manager.latestRelease)
        guard case .failed = manager.state else { return XCTFail("Only a stable source can be used") }
    }

    @MainActor
    func testStoreVersionAloneDoesNotOfferUpdateWhenSignatureHostIsDown() async {
        let manager = UpdateManager(fetchReleaseData: {
            try await UpdateManager.fetchLatestReleaseData(currentVersion: "3.0.0") { request in
                guard let url = request.url, url == AppUpdater.storeDownloadURL else { throw URLError(.timedOut) }
                let location = "https://fixture.r2.cloudflarestorage.com/bucket/releases/xisland/3.1.0/XIsland-3.1.0.dmg"
                return (Data(), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                                            headerFields: ["Location": location])))
            }
        }, currentVersion: "3.0.0", updatePublicKey: "test")
        await manager.checkForUpdates()
        XCTAssertNil(manager.installActionTitle)
        guard case .failed(let message) = manager.state else { return XCTFail("Signature host is unavailable") }
        XCTAssertTrue(message.contains("3.1.0"))
    }
}
