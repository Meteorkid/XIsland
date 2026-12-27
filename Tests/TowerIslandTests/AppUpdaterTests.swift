import CryptoKit
import XCTest
@testable import XIsland

final class AppUpdaterTests: XCTestCase {
    final class URLRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []

        func append(_ url: URL) {
            lock.lock()
            urls.append(url)
            lock.unlock()
        }

        func all() -> [URL] {
            lock.lock()
            defer { lock.unlock() }
            return urls
        }
    }

    final class CommandRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var commands: [(String, [String])] = []

        func append(_ launchPath: String, _ arguments: [String]) {
            lock.lock()
            commands.append((launchPath, arguments))
            lock.unlock()
        }

        func all() -> [(String, [String])] {
            lock.lock()
            defer { lock.unlock() }
            return commands
        }
    }

    final class StageRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storedStages: [AppUpdaterStage] = []

        func record(_ stage: AppUpdaterStage) {
            lock.lock()
            storedStages.append(stage)
            lock.unlock()
        }

        func stages() -> [AppUpdaterStage] {
            lock.lock()
            defer { lock.unlock() }
            return storedStages
        }
    }

    func testExtractsMountDirectoryFromHdiutilOutput() {
        let output = "/dev/disk16\tGUID_partition_scheme\t\n/dev/disk16s1\tApple_HFS\t/Volumes/X Island 7"

        XCTAssertEqual(AppUpdater.mountDirectory(from: output), "/Volumes/X Island 7")
    }

    func testReturnsNilWhenMountDirectoryLineIsMissing() {
        let output = "/dev/disk16\tGUID_partition_scheme\t\n/dev/disk16s1\tApple_HFS\t"

        XCTAssertNil(AppUpdater.mountDirectory(from: output))
    }

    func testIgnoresTrailingBlankLinesWhenParsingMountDirectory() {
        let output = "/dev/disk16\tGUID_partition_scheme\t\n/dev/disk16s1\tApple_HFS\t/Volumes/X Island 7\n\n"

        XCTAssertEqual(AppUpdater.mountDirectory(from: output), "/Volumes/X Island 7")
    }

    func testDefaultRunCommandSurfacesProcessFailureWithoutCollapsingIt() throws {
        do {
            _ = try AppUpdater.defaultRunCommand(
                "/bin/sh",
                [
                    "-c",
                    #"perl -e 'print "x" x 131072'; exit 7"#
                ]
            )
            XCTFail("Expected command execution to fail.")
        } catch let error as AppUpdater.CommandExecutionError {
            XCTAssertEqual(error.terminationStatus, 7)
            XCTAssertEqual(error.output.count, 131072)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testInstallReportsStagesInOrder() async throws {
        let updater = AppUpdater(
            runCommand: { _, _ in "" },
            downloadFile: { _, _ in },
            relaunchApp: { _ in },
            launchInstallerHelper: { _ in },
            terminateApp: { },
            installImpl: { _, _, _, _, onStage in
                await MainActor.run { onStage(.downloading) }
                await MainActor.run { onStage(.mounting) }
                await MainActor.run { onStage(.installing) }
                await MainActor.run { onStage(.relaunching) }
            }
        )

        let recorder = StageRecorder()
        try await updater.install(
            version: "1.2.5",
            releaseURL: URL(string: "https://example.com/XIsland-1.2.5.dmg")!,
            appPath: "/Applications/X Island.app",
            onStage: { recorder.record($0) }
        )

        XCTAssertEqual(recorder.stages(), [.downloading, .mounting, .installing, .relaunching])
    }

    func testInstallDownloadsMountsAndLaunchesHelperScript() async throws {
        let downloads = URLRecorder()
        let commands = CommandRecorder()
        let helperPath = URLRecorder()
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let updater = AppUpdater(
            runCommand: { launchPath, arguments in
                commands.append(launchPath, arguments)
                if arguments.contains("-dv") { return "TeamIdentifier=ABC123DEF\n" }
                return "/dev/disk16\tGUID_partition_scheme\t\n/dev/disk16s1\tApple_HFS\t/Volumes/X Island"
            },
            downloadFile: { sourceURL, destinationURL in
                downloads.append(sourceURL)
                try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: destinationURL)
            },
            relaunchApp: { _ in },
            launchInstallerHelper: { scriptPath in
                helperPath.append(URL(fileURLWithPath: scriptPath))
            },
            terminateApp: { },
            prepareTermination: { true },
            temporaryDirectoryProvider: {
                tempRoot
            },
            fileExists: { path in
                path == "/Volumes/X Island/X Island.app"
            }
        )

        try await updater.install(
            version: "1.2.5",
            releaseURL: URL(string: "https://example.com/XIsland-1.2.5.dmg")!,
            appPath: "/Applications/X Island.app",
            onStage: { _ in }
        )

        let downloadedURLs = downloads.all()
        XCTAssertEqual(downloadedURLs, [URL(string: "https://example.com/XIsland-1.2.5.dmg")!])

        let recordedCommands = commands.all()
        XCTAssertEqual(recordedCommands.first?.0, "/usr/bin/hdiutil")
        XCTAssertEqual(recordedCommands.first?.1.prefix(2), ["attach", tempRoot.appendingPathComponent("XIsland-1.2.5.dmg").path])

        let launchedHelperPath = try XCTUnwrap(helperPath.all().first)
        let scriptContents = try String(contentsOf: launchedHelperPath, encoding: .utf8)
        XCTAssertTrue(scriptContents.contains("/Volumes/X Island/X Island.app"))
        XCTAssertTrue(scriptContents.contains("/Applications/X Island.app"))
    }

    func testBuildsDmgFilenameFromVersion() {
        XCTAssertEqual(AppUpdater.dmgFilename(for: "1.2.5"), "XIsland-1.2.5.dmg")
    }

    func testBuildsDmgFilenameFromGitHubStyleTag() {
        XCTAssertEqual(AppUpdater.dmgFilename(for: "v1.2.6"), "XIsland-1.2.6.dmg")
    }

    func testAppUpdaterErrorDescriptions() {
        let cases: [(AppUpdaterError, String)] = [
            (.downloadFailed, "Unable to download the update."),
            (.mountFailed, "Unable to mount the downloaded update."),
            (.appNotFound, "The downloaded update did not contain X Island.app."),
            (.installFailed, "Unable to replace the installed app."),
            (.relaunchFailed, "Unable to start the update helper. The installed app was not changed."),
            (.installationChanged, "The installed copy changed. Reopen X Island from Applications and check again."),
            (.readOnlyLocation, "Open X Island from a writable Applications folder before updating."),
            (.integrityCheckFailed, "The downloaded update failed integrity verification."),
            (.codeSigningFailed, "The installed app failed code signing verification."),
            (.updateSignatureFailed, "The update manifest signature did not verify."),
            (.terminationCancelled, "History was not saved. The update was cancelled.")
        ]

        for (error, description) in cases {
            XCTAssertEqual(error.errorDescription, description)
        }
    }

    // MARK: - 签名身份校验

    func testParsesTeamIdentifierFromCodesignOutput() {
        XCTAssertEqual(
            AppUpdater.parseTeamIdentifier(from: "Executable=/tmp/X Island.app\nTeamIdentifier=ABC123DEF\n"),
            "ABC123DEF"
        )
        // ad-hoc 签名没有身份信息，必须返回 nil 而不是空串
        XCTAssertNil(AppUpdater.parseTeamIdentifier(from: "TeamIdentifier=not set\n"))
        XCTAssertNil(AppUpdater.parseTeamIdentifier(from: "Executable=/tmp/x\nIdentifier=dev.xisland.app\n"))
    }

    /// 没有可信 Team ID 时 fail closed，不能仅凭 ad-hoc 自洽签名接受更新。
    func testSignatureRejectsWhenNoTrustedTeamIdentifier() {
        let updater = AppUpdater(runCommand: { _, _ in "" })
        guard case .rejected(let reason) = updater.verifySignature(at: "/tmp/X Island.app") else {
            return XCTFail("没有可信 Team ID 时应拒绝更新")
        }
        XCTAssertTrue(reason.contains("no trusted TeamIdentifier"))
    }

    func testSignatureAcceptsMatchingTeamIdentifier() {
        let updater = AppUpdater(runCommand: { _, arguments in
            arguments.contains("-dv") ? "TeamIdentifier=ABC123DEF\n" : ""
        })
        guard case .accepted(let team) = updater.verifySignature(
            at: "/tmp/X Island.app",
            expectedTeamIdentifier: "ABC123DEF"
        ) else {
            return XCTFail("匹配的 Team ID 应通过签名校验")
        }
        XCTAssertEqual(team, "ABC123DEF")
    }

    func testSignatureRejectsMismatchedTeamIdentifier() {
        let updater = AppUpdater(runCommand: { _, arguments in
            arguments.contains("-dv") ? "TeamIdentifier=OTHER999\n" : ""
        })
        guard case .rejected(let reason) = updater.verifySignature(
            at: "/tmp/X Island.app",
            expectedTeamIdentifier: "ABC123DEF"
        ) else {
            return XCTFail("不匹配的 Team ID 应拒绝")
        }
        XCTAssertTrue(reason.contains("TeamIdentifier mismatch"))
    }

    /// 安装脚本同样必须 fail closed，不能给 ad-hoc 包留下空守卫绕过路径。
    func testInstallerScriptRejectsMissingTeamIdentifier() {
        let script = AppUpdater.makeInstallerScript(
            currentPID: 4242,
            mountedAppPath: "/Volumes/X/X Island.app",
            appPath: "/Applications/X Island.app",
            mountDirectory: "/Volumes/X",
            tempDirectory: "/tmp/xi"
        )
        XCTAssertTrue(script.contains("no trusted TeamIdentifier configured"))
        XCTAssertTrue(script.contains("downloaded app carries no TeamIdentifier"))
    }

    func testInstallerScriptIncludesTeamCheckWhenTeamConfigured() {
        let script = AppUpdater.makeInstallerScript(
            currentPID: 4242,
            mountedAppPath: "/Volumes/X/X Island.app",
            appPath: "/Applications/X Island.app",
            mountDirectory: "/Volumes/X",
            tempDirectory: "/tmp/xi",
            expectedTeamIdentifier: "ABC123DEF"
        )
        XCTAssertTrue(script.contains(#"EXPECTED_TEAM='ABC123DEF'"#))
        XCTAssertTrue(script.contains("TeamIdentifier mismatch"), "应包含 Team ID 不匹配时的拒绝分支")
    }

    func testInstallerScriptReverifiesSignedManifestBeforeReplacingApp() {
        let script = AppUpdater.makeInstallerScript(
            currentPID: 4242,
            mountedAppPath: "/Volumes/X/X Island.app",
            appPath: "/Applications/X Island.app",
            mountDirectory: "/Volumes/X",
            tempDirectory: "/tmp/xi",
            expectedVersion: "2.3.4",
            manifestPath: "/tmp/xi/XIsland-2.3.4.manifest.json",
            signaturePath: "/tmp/xi/XIsland-2.3.4.manifest.sig",
            dmgPath: "/tmp/xi/XIsland-2.3.4.dmg",
            expectedPublicKey: "PUBLICKEY",
            expectedKeyID: "xisland-update-test",
            verifierPath: "/Applications/X Island.app/Contents/MacOS/xisland-update-verify"
        )

        XCTAssertTrue(script.contains(#"EXPECTED_VERSION='2.3.4'"#))
        XCTAssertTrue(script.contains(#"EXPECTED_PUBLIC_KEY='PUBLICKEY'"#))
        XCTAssertTrue(script.contains(#"EXPECTED_KEY_ID='xisland-update-test'"#))
        XCTAssertTrue(script.contains("HAS_SIGNED_MANIFEST=1"))
        XCTAssertTrue(script.contains(#""$VERIFIER_PATH" "$MANIFEST_PATH" "$SIGNATURE_PATH" "$DMG_PATH""#))
    }

    func testSignedInstallVerifiesManifestAndPassesItToInstaller() async throws {
        try await exerciseSignedInstall(primaryError: nil)
    }

    func testSignedDownloadRetriesOfficialStoreAfterNetworkFailure() async throws {
        try await exerciseSignedInstall(primaryError: .timedOut)
    }

    func testCancelledDownloadDoesNotRequestStore() async throws {
        try await exerciseSignedInstall(primaryError: .cancelled, expectedFailure: .downloadFailed)
    }

    func testDifferentStoreDMGIsRejectedBeforeMounting() async throws {
        try await exerciseSignedInstall(primaryError: .timedOut, staleFile: true, expectedFailure: .updateSignatureFailed)
    }

    func testIntegrityFailureDoesNotRequestAnotherSource() async throws {
        try await exerciseSignedInstall(primaryError: nil, staleFile: true, expectedFailure: .updateSignatureFailed)
    }

    private func exerciseSignedInstall(
        primaryError: URLError.Code?, staleFile: Bool = false, expectedFailure: AppUpdaterError? = nil
    ) async throws {
        let key = Curve25519.Signing.PrivateKey()
        let keyID = "test-key"
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let dmgData = Data("fake-dmg".utf8)
        let dmgSHA = SHA256.hash(data: dmgData).map { String(format: "%02x", $0) }.joined()
        let manifestData = Data(
            """
            {"schema":1,"version":"2.3.4","dmg":"XIsland-2.3.4.dmg","sha256":"\(dmgSHA)","key_id":"\(keyID)"}
            """.utf8
        )
        let signature = try key.signature(for: manifestData).base64EncodedString()
        let manifestURL = URL(string: "https://github.com/XIsland-2.3.4.manifest.json")!
        let signatureURL = URL(string: "https://github.com/XIsland-2.3.4.manifest.sig")!
        let dmgURL = URL(string: "https://github.com/Meteorkid/XIsland/releases/download/v2.3.4/XIsland-2.3.4.dmg")!
        let helperPath = URLRecorder()
        let downloaded = URLRecorder()
        let stages = StageRecorder()

        let updater = AppUpdater(
            runCommand: { launchPath, arguments in
                if launchPath == "/usr/libexec/PlistBuddy" {
                    return "2.3.4\n"
                }
                if arguments.contains("attach") {
                    return "/dev/disk16\tGUID_partition_scheme\t\n/dev/disk16s1\tApple_HFS\t/Volumes/X Island"
                }
                return ""
            },
            downloadFile: { sourceURL, destinationURL in
                try FileManager.default.createDirectory(
                    at: destinationURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                downloaded.append(sourceURL)
                if sourceURL == dmgURL, let primaryError { throw URLError(primaryError) }
                switch sourceURL.lastPathComponent {
                case "XIsland-2.3.4.manifest.json":
                    try manifestData.write(to: destinationURL)
                case "XIsland-2.3.4.manifest.sig":
                    try Data(signature.utf8).write(to: destinationURL)
                default:
                    try (staleFile ? Data("earlier-version".utf8) : dmgData).write(to: destinationURL)
                }
            },
            relaunchApp: { _ in },
            launchInstallerHelper: { scriptPath in
                helperPath.append(URL(fileURLWithPath: scriptPath))
            },
            terminateApp: { },
            prepareTermination: { true },
            temporaryDirectoryProvider: { tempRoot },
            fileExists: { path in
                path == "/Volumes/X Island/X Island.app" || path == AppUpdater.updateVerifierPath
            }
        )

        var failure: AppUpdaterError?
        do {
            try await updater.install(
                version: "2.3.4",
                releaseURL: dmgURL,
                appPath: "/Applications/X Island.app",
                manifestURL: manifestURL,
                signatureURL: signatureURL,
                expectedPublicKey: key.publicKey.rawRepresentation.base64EncodedString(),
                expectedKeyID: keyID,
                onStage: { stages.record($0) }
            )
        } catch let error as AppUpdaterError {
            failure = error
        }
        var expected = [manifestURL, signatureURL, dmgURL]
        if primaryError == .timedOut { expected.append(AppUpdater.storeDownloadURL) }
        XCTAssertEqual(downloaded.all(), expected)
        XCTAssertEqual(failure, expectedFailure)
        if expectedFailure != nil {
            XCTAssertEqual(stages.stages(), [.downloading])
            XCTAssertTrue(helperPath.all().isEmpty)
            return
        }
        let scriptURL = try XCTUnwrap(helperPath.all().first)
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        XCTAssertTrue(script.contains("HAS_SIGNED_MANIFEST=1"))
        XCTAssertTrue(script.contains("XIsland-2.3.4.manifest.json"))
        XCTAssertTrue(script.contains("XIsland-2.3.4.dmg"))
    }
}
