import XCTest
@testable import XIsland

final class VSCodeHookInstallationTests: XCTestCase {
    func testInstallRegistersExistingProfilesAndLeavesOtherSettingsAndCLIAlone() throws {
        try withHome { home in
            try addUserExtension(home: home)
            let files = FileManager.default
            let root = home.appendingPathComponent("Library/Application Support/Code/User")
            let profile = root.appendingPathComponent("profiles/work/settings.json")
            try files.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let original = "{\r\n // 保留注释\r\n \"chat.useHooks\": false,\r\n \"editor.fontSize\": 15,\r\n}\r\n"
            try original.write(to: root.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
            try "{\"profile\":true}".write(to: profile, atomically: true, encoding: .utf8)
            let bridge = home.appendingPathComponent(".xisland/bin/di-bridge").path
            try VSCodeHookInstallation.install(homeDirectory: home.path, bridgePath: bridge)
            XCTAssertTrue(VSCodeHookInstallation.isConfigured(homeDirectory: home.path, bridgePath: bridge))
            XCTAssertFalse(VSCodeHookInstallation.shouldRepair(homeDirectory: home.path, bridgePath: bridge))
            XCTAssertFalse(files.fileExists(atPath: home.appendingPathComponent(".copilot").path))
            let text = try String(contentsOf: root.appendingPathComponent("settings.json"), encoding: .utf8)
            XCTAssertTrue(text.contains("// 保留注释\r\n \"chat.useHooks\": false"))
            XCTAssertTrue(text.contains("\"editor.fontSize\": 15,"))
            try VSCodeHookInstallation.install(homeDirectory: home.path, bridgePath: bridge)
            XCTAssertEqual(text, try String(contentsOf: root.appendingPathComponent("settings.json"), encoding: .utf8))
            try VSCodeHookInstallation.remove(homeDirectory: home.path)
            XCTAssertFalse(VSCodeHookInstallation.isConfigured(homeDirectory: home.path, bridgePath: bridge))
            XCTAssertTrue(try String(contentsOf: root.appendingPathComponent("settings.json"), encoding: .utf8).contains("\"chat.useHooks\": false"))
        }
    }

    func testOnlyRegistersUserInstalledCopilotEditionEvenWithBothSettingsTrees() throws {
        try withHome { home in
            let stable = home.appendingPathComponent("Library/Application Support/Code/User/settings.json")
            let profile = stable.deletingLastPathComponent().appendingPathComponent("profiles/work/settings.json")
            let insiders = home.appendingPathComponent("Library/Application Support/Code - Insiders/User/settings.json")
            let original = Data("{ /* unchanged */ }".utf8)
            for file in [stable, profile, insiders] {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try original.write(to: file)
            }
            let bridge = home.appendingPathComponent(".xisland/bin/di-bridge").path
            try VSCodeHookInstallation.install(homeDirectory: home.path, bridgePath: bridge)
            XCTAssertEqual(try Data(contentsOf: stable), original)
            XCTAssertEqual(try Data(contentsOf: insiders), original)
            try addUserExtension(home: home, insiders: true)
            try VSCodeHookInstallation.install(homeDirectory: home.path, bridgePath: bridge)
            XCTAssertTrue(VSCodeHookInstallation.isConfigured(homeDirectory: home.path, bridgePath: bridge))
            XCTAssertEqual(try Data(contentsOf: stable), original)
            XCTAssertEqual(try Data(contentsOf: profile), original)
            XCTAssertNotEqual(try Data(contentsOf: insiders), original)
        }
    }

    func testExistingLocalHooksCanBeCheckedForJustTheBundledEdition() throws {
        try withHome { home in
            let files = FileManager.default
            for product in ["Code", "Code - Insiders"] {
                let user = home.appendingPathComponent("Library/Application Support/\(product)/User")
                try files.createDirectory(at: user, withIntermediateDirectories: true)
            }
            let bridge = home.appendingPathComponent(".xisland/bin/di-bridge").path
            try addUserExtension(home: home, insiders: true)
            try VSCodeHookInstallation.install(homeDirectory: home.path, bridgePath: bridge)
            try files.removeItem(at: home.appendingPathComponent(".vscode-insiders/extensions/github.copilot-chat-1.0/package.json"))
            XCTAssertTrue(VSCodeHookInstallation.isConfigured(homeDirectory: home.path, bridgePath: bridge, editions: [.insiders]))
            XCTAssertFalse(VSCodeHookInstallation.isConfigured(homeDirectory: home.path, bridgePath: bridge, editions: [.stable]))
            XCTAssertFalse(VSCodeHookInstallation.shouldRepair(homeDirectory: home.path, bridgePath: bridge))
        }
    }

    func testPreflightRejectsDisabledOrBrokenProfileWithoutCreatingHooks() throws {
        for content in ["", "broken", "{\"chat.hookFilesLocations\":{\"~/.xisland/hooks/vscode-local.json\":false}}"] {
            try withHome { home in
                try addUserExtension(home: home)
                let root = home.appendingPathComponent("Library/Application Support/Code/User")
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let settings = root.appendingPathComponent("settings.json")
                try content.write(to: settings, atomically: true, encoding: .utf8)
                XCTAssertThrowsError(try VSCodeHookInstallation.install(homeDirectory: home.path, bridgePath: "/bin/di-bridge"))
                XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), content)
                XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(VSCodeHookConfiguration.relativeConfigPath).path))
            }
        }
    }

    func testAbsentUserDirectoryIsNotCreatedAndExistingDirectoryCanGetNewSettings() throws {
        try withHome { home in
            try VSCodeHookInstallation.install(homeDirectory: home.path, bridgePath: "/bin/di-bridge")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [])
            try addUserExtension(home: home, insiders: true)
            let root = home.appendingPathComponent("Library/Application Support/Code - Insiders/User")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try VSCodeHookInstallation.install(homeDirectory: home.path, bridgePath: "/bin/di-bridge")
            XCTAssertTrue(VSCodeHookInstallation.isConfigured(homeDirectory: home.path, bridgePath: "/bin/di-bridge"))
        }
    }

    private func addUserExtension(home: URL, insiders: Bool = false) throws {
        let folder = insiders ? ".vscode-insiders" : ".vscode"
        let manifest = home.appendingPathComponent("\(folder)/extensions/github.copilot-chat-1.0/package.json")
        try FileManager.default.createDirectory(at: manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"publisher":"GitHub","name":"copilot-chat"}"#.utf8).write(to: manifest)
    }

    private func withHome(_ body: (URL) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("xi-vscode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try body(home)
    }
}
