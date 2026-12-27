import XCTest
@testable import XIsland

final class PreferencesViewTests: XCTestCase {
    func testAccessibilityIdentifiersRemainStable() {
        XCTAssertEqual(TestAccessibility.islandRoot, "island.root")
        XCTAssertEqual(TestAccessibility.collapsedPill, "island.collapsed-pill")
        XCTAssertEqual(TestAccessibility.sessionList, "island.session-list")
        XCTAssertEqual(TestAccessibility.permissionPanel, "island.permission-panel")
        XCTAssertEqual(TestAccessibility.permissionApproveButton, "island.permission-approve")
        XCTAssertEqual(TestAccessibility.permissionDenyButton, "island.permission-deny")
        XCTAssertEqual(TestAccessibility.questionPanel, "island.question-panel")
        XCTAssertEqual(TestAccessibility.planPanel, "island.plan-panel")
        XCTAssertEqual(TestAccessibility.planApproveButton, "island.plan-approve")
        XCTAssertEqual(TestAccessibility.planRejectButton, "island.plan-reject")
        XCTAssertEqual(TestAccessibility.planFeedbackField, "island.plan-feedback")
        XCTAssertEqual(TestAccessibility.preferencesRoot, "preferences.root")
        XCTAssertEqual(TestAccessibility.updateCheckButton, "preferences.update-check")
        XCTAssertEqual(TestAccessibility.updateInstallButton, "preferences.update-install")
        XCTAssertEqual(TestAccessibility.updateStatusLabel, "preferences.update-status")
    }

    func testAccessibilityIdentifierBuildersRemainStable() {
        XCTAssertEqual(TestAccessibility.sessionCard(id: "session-123"), "island.session-card.session-123")
        XCTAssertEqual(TestAccessibility.questionOption(index: 2), "island.question-option.2")
    }

    @MainActor
    func testInstallButtonHiddenWhenReleaseIsNotNewer() {
        let manager = UpdateManager(currentVersion: "1.2.3", updatePublicKey: nil)
        manager.applyCheckResult(release(version: "1.2.3"))
        XCTAssertNil(manager.installActionTitle)
    }

    @MainActor
    func testInstallButtonShownWhenNewerReleaseIsAvailable() {
        let manager = UpdateManager(currentVersion: "1.2.3", updatePublicKey: nil)
        manager.applyCheckResult(release(version: "1.2.4"))
        XCTAssertEqual(manager.installActionTitle, L10n.isChinese ? "更新至 1.2.4 并重启" : "Update to 1.2.4 & Restart")
        manager.state = .checking
        XCTAssertNil(manager.installActionTitle)
        manager.state = .installing(stage: "downloading")
        XCTAssertNil(manager.installActionTitle)
    }

    private func release(version: String) -> UpdateManager.ReleaseInfo {
        UpdateManager.ReleaseInfo(
            tagName: "v\(version)",
            htmlURL: URL(string: "https://github.com/release")!,
            publishedAt: ISO8601DateFormatter().date(from: "2026-04-15T00:00:00Z")!,
            assets: [
                .init(
                    name: "XIsland-\(version).dmg",
                    browserDownloadURL: URL(string: "https://github.com/XIsland-\(version).dmg")!
                )
            ]
        )
    }
}
