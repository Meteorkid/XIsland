import AppKit
import SwiftUI
import XCTest
@testable import XIsland

@MainActor
final class UnifiedAutoCollapsePreferencesTests: XCTestCase {
    func testNativeSliderAndStoredToggleKeepZeroDelayAcrossDisableAndReopen() async throws {
        guard ProcessInfo.processInfo.environment["X_ISLAND_RENDER_UNIFIED_COLLAPSE"] == "1" else {
            throw XCTSkip("显式启用隔离的统一收起设置控件验证")
        }
        XCTAssertTrue(AppPreferences.isIsolated)
        _ = NSApplication.shared
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("离屏控件验证需要 WindowServer") }
        let suite = "dev.xisland.tests.unifiedcollapse.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AutoCollapseSettings.migrate(defaults, domainName: suite)
        // 固定其余控件状态，使真实原生控件可唯一定位；不依赖SwiftUI未导出的内部AX节点。
        for key in ["launchAtLogin", "showOnAllSpaces", "taskAttentionEnabled", "bypassMode",
                    "hideInFullscreen", "autoHideWhenNoActiveSessions", "smartSuppression"] {
            defaults.set(false, forKey: key)
        }
        defaults.set(120.0, forKey: "completedLingerDuration")
        // 旧字段故意保留不同值，验证界面只编辑新设置。
        defaults.set(2.0, forKey: "autoCollapseDelay")
        defaults.set(9.0, forKey: "expandedInactivityAutoHideDelay")
        defaults.set(0.3, forKey: "hoverExitCollapseDelay")

        let first = makeHost(defaults: defaults)
        defer { first.window.close() }
        let delay = try await delayControl(in: first.host)
        XCTAssertEqual(defaults.double(forKey: AutoCollapseSettings.delayKey), AutoCollapseSettings.defaultDelay)
        try snapshot(first.host, name: "unified-delay-initial")
        try await move(delay, in: first.window, from: 0, to: 0)
        await settle { defaults.double(forKey: AutoCollapseSettings.delayKey) == 0 }
        XCTAssertEqual(defaults.double(forKey: AutoCollapseSettings.delayKey), 0)
        try snapshot(first.host, name: "unified-delay-zero-enabled")

        defaults.set(false, forKey: AutoCollapseSettings.enabledKey)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(defaults.bool(forKey: AutoCollapseSettings.enabledKey))
        if let native = delay.native { XCTAssertFalse(native.isEnabled) }
        try await move(delay, in: first.window, from: 0, to: 0.5)
        XCTAssertEqual(defaults.double(forKey: AutoCollapseSettings.delayKey), 0, "禁用时拖动不能改变已保存的延迟")
        try snapshot(first.host, name: "unified-delay-zero-disabled")

        defaults.set(true, forKey: AutoCollapseSettings.enabledKey)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(defaults.bool(forKey: AutoCollapseSettings.enabledKey))
        if let native = delay.native { XCTAssertTrue(native.isEnabled) }
        XCTAssertEqual(defaults.double(forKey: AutoCollapseSettings.delayKey), 0)
        first.window.close()

        let reopened = makeHost(defaults: defaults)
        defer { reopened.window.close() }
        let reopenedDelay = try await delayControl(in: reopened.host)
        XCTAssertEqual(defaults.double(forKey: AutoCollapseSettings.delayKey), 0)
        if let native = reopenedDelay.native {
            XCTAssertEqual(native.doubleValue, 0)
            XCTAssertTrue(native.isEnabled)
        }
        try await move(reopenedDelay, in: reopened.window, from: 0, to: 0.5)
        await settle { defaults.double(forKey: AutoCollapseSettings.delayKey) > 0 }
        XCTAssertGreaterThan(defaults.double(forKey: AutoCollapseSettings.delayKey), 0)
        try await move(reopenedDelay, in: reopened.window, from: 0.5, to: 0)
        await settle { defaults.double(forKey: AutoCollapseSettings.delayKey) == 0 }
        XCTAssertEqual(defaults.double(forKey: AutoCollapseSettings.delayKey), 0)
        XCTAssertEqual(defaults.double(forKey: "completedLingerDuration"), 120)
        XCTAssertEqual(defaults.double(forKey: "autoCollapseDelay"), 2)
        XCTAssertEqual(defaults.double(forKey: "expandedInactivityAutoHideDelay"), 9)
        XCTAssertEqual(defaults.double(forKey: "hoverExitCollapseDelay"), 0.3, accuracy: 0.001)
        try snapshot(reopened.host, name: "unified-delay-zero-reopened")
    }

    private func makeHost(defaults: UserDefaults) -> (host: NSView, window: NSWindow) {
        let view = PreferencesView(initialPane: "general")
            .environment(SessionManager()).environment(AudioEngine()).environment(UpdateManager())
            .environment(QuotaTracker()).environment(SessionPersistenceManager()).environment(ThemeManager())
            .defaultAppStorage(defaults)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 520)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 760, height: 520),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        return (host, window)
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private struct DelayControl {
        let rect: NSRect
        let native: NSSlider?
    }

    private func delayControl(in host: NSView) async throws -> DelayControl {
        // 新增设置后滑块在首屏下方，先显示「行为」部分。
        let scroll = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        await settle { document.bounds.height > scroll.contentSize.height }
        let bottom = document.isFlipped ? document.bounds.maxY - 1 : document.bounds.minY
        document.scrollToVisible(NSRect(x: 0, y: bottom, width: 1, height: 1))
        host.layoutSubtreeIfNeeded()
        let views = descendants(document)
        if let native = views.compactMap({ $0 as? NSSlider }).max(by: {
            $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY
        }) {
            return DelayControl(rect: native.convert(native.bounds, to: nil), native: native)
        }
        // 新版 SwiftUI 直接绘制 Slider。取两个 140pt 滑块中靠上的一个，避免依赖私有类名或屏幕坐标。
        let tracks = views.filter { $0.bounds.width == 140 && (10...32).contains($0.bounds.height) }
            .map { $0.convert($0.bounds, to: nil) }
        XCTAssertEqual(Set(tracks.map(\.midY)).count, 2)
        return DelayControl(rect: try XCTUnwrap(tracks.max { $0.midY < $1.midY }), native: nil)
    }

    private func move(_ control: DelayControl, in window: NSWindow, from: CGFloat, to: CGFloat) async throws {
        if let slider = control.native {
            guard slider.isEnabled else { return }
            slider.doubleValue = slider.minValue + Double(to) * (slider.maxValue - slider.minValue)
            XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
            return
        }
        // 只给本测试的离屏窗口发送局部事件，不移动系统指针。
        let rect = control.rect
        let points: [(NSEvent.EventType, CGFloat)] = [
            (.leftMouseDown, rect.minX + 10 + from * (rect.width - 20)),
            (.leftMouseDragged, rect.minX + to * rect.width),
            (.leftMouseUp, rect.minX + to * rect.width)
        ]
        for (type, x) in points {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: rect.midY),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func settle(until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func snapshot(_ host: NSView, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["X_ISLAND_RENDER_UNIFIED_COLLAPSE_DIR"] else { return }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: output.appendingPathComponent(name + ".png"))
    }
}
