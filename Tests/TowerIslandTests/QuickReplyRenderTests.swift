import AppKit
import DIShared
import SwiftUI
import XCTest
@testable import XIsland

@MainActor
final class QuickReplyRenderTests: XCTestCase {
    private func key(_ code: UInt16, modifiers: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 1, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: repeating, keyCode: code))
    }

    func testEditorDistinguishesReturnShiftReturnRepeatAndMarkedText() throws {
        _ = NSApplication.shared
        let view = QuickReplyTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 64))
        var sent = 0
        view.onSubmit = { sent += 1 }
        view.string = "继续"
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.keyDown(with: try key(36, modifiers: .shift))
        XCTAssertEqual(view.string, "继续\n")
        XCTAssertEqual(sent, 0)
        view.keyDown(with: try key(36))
        view.keyDown(with: try key(36, repeating: true))
        XCTAssertEqual(sent, 1)
        view.setMarkedText("ceshi", selectedRange: NSRange(location: 0, length: 5),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(view.hasMarkedText())
        view.keyDown(with: try key(36))
        XCTAssertEqual(sent, 1, "候选确认不应向 Agent 发送内容")
        view.unmarkText()
        view.keyDown(with: try key(76))
        XCTAssertEqual(sent, 2)
    }

    func testReplyHeightIsStableAndRespectsConfiguredLimit() {
        for count in [0, 1, 10, 100] {
            let args = IslandSizeCalculator.targetSize(for: .expanded, visibleSessionCount: count,
                panelWidth: 320, panelMaxHeight: 320, activityLogExpanded: true, showsReply: true)
            XCTAssertLessThanOrEqual(args.height, 320 + IslandSizeCalculator.expandedPanelHeaderHeight
                + IslandSizeCalculator.expandedPanelBottomInset)
            XCTAssertGreaterThan(args.height, IslandSizeCalculator.replyHeight)
            XCTAssertEqual(args.height, IslandSizeCalculator.expandedHeight(for: .expanded, visibleSessionCount: count,
                panelMaxHeight: 320, showsReply: true))
        }
    }

    func testCommandKeysDoNotLeakToApprovalCardsWhileComposing() throws {
        _ = NSApplication.shared
        let view = QuickReplyTextView(frame: .zero)
        for key in ["y", "n", "1", "2", "3"] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 1, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 0))
            XCTAssertTrue(view.handleShortcut(event))
        }
    }

    func testComposerAtNarrowAndRegularWidths() throws {
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("需要可用的屏幕") }
        let defaults = AppPreferences.defaults
        let old = defaults.object(forKey: "appLanguage")
        let cursorKey = TaskAttentionSettings.cursorReplyKey
        let cursorWasEnabled = defaults.object(forKey: cursorKey)
        defaults.set(true, forKey: cursorKey)
        defer {
            defaults.set(old, forKey: "appLanguage")
            defaults.set(cursorWasEnabled, forKey: cursorKey)
        }
        let theme = ThemeManager()
        let output = ProcessInfo.processInfo.environment["X_ISLAND_RENDER_QUICK_REPLY_DIR"].map { URL(fileURLWithPath: $0) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }
        for (agent, width, name, language) in [(AgentType.openCode, 410, "direct", "zh"),
                                             (.openCode, 320, "narrow", "zh"), (.codex, 360, "handoff", "zh"),
                                             (.doubaoWork, 320, "copy", "en"),
                                             (.cursor, 320, "cursor", "zh"), (.cursor, 410, "cursor-expired", "en")] {
            defaults.set(language, forKey: "appLanguage")
            let manager = SessionManager()
            let id = agent == .openCode ? "ses_83aead241c" : "8419d782-732b-4868-a389-0adf1559be8c"
            let chat = AgentSession(id: agent.rawValue + "-" + id, agentType: agent, terminal: agent.displayName,
                workingDirectory: "/tmp/XIsland", prompt: language == "zh" ? "让任务列表在加载历史时保持流畅" : "Keep the task list responsive")
            chat.status = .idle
            chat.agentResponse = language == "zh" ? "已优化历史加载，列表滚动和会话恢复测试均已通过。"
                : "History loading, scrolling and session restore tests passed."
            chat.recapText = chat.agentResponse
            var offer = DIMessage(type: .statusUpdate, sessionId: chat.id)
            offer.workingDir = chat.workingDirectory
            offer.agentType = agent.rawValue
            if agent == .cursor {
                offer.nativeEvent = "stop"
                offer.observedState = "idle"
                offer.nativeTurnId = UUID().uuidString
            }
            offer.quickReply = DIQuickReply(.offer, nativeID: id, requestID: UUID())
            chat.quickReplyTarget = QuickReplyTarget(offer, session: chat)
            manager.sessions = [chat]
            manager.quickReply.present(chat, automatic: true)
            if name != "narrow" { manager.quickReply.draft = language == "zh" ? "请再测一次多窗口切换。" : "Run the tests again." }
            if agent == .openCode || agent == .cursor { XCTAssertEqual(manager.quickReply.action(in: manager), .send) }
            if name == "cursor-expired" {
                chat.quickReplyTarget = nil
                XCTAssertEqual(manager.quickReply.action(in: manager), .copyAndOpen)
            }
            if agent == .codex { XCTAssertEqual(manager.quickReply.action(in: manager), .copyAndOpen) }
            let view = VStack(spacing: 8) {
                SessionCardView(session: chat).padding(.horizontal, 12)
                QuickReplyComposer(session: chat, onDelivered: { XCTFail() })
                    .frame(height: IslandSizeCalculator.replyHeight)
            }
            .padding(.vertical, 12)
            .environment(manager).environment(theme)
            .frame(width: CGFloat(width))
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.appearance = NSAppearance(named: .darkAqua)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, CGFloat(width), accuracy: 1)
            if let output {
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: output.appendingPathComponent(name + ".png"))
            }
            manager.quickReply.dismiss()
        }
    }
}
