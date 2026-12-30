import AppKit

/// 只在 Mac 本次启动显式开启。手机无权选择其他屏幕，断开显示器后也不自动改用主屏。
final class DisplaySharing: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let displayID: UInt32
    private let core: HostCore

    private static func identifier(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func screen(_ id: UInt32) -> NSScreen? {
        NSScreen.screens.first { identifier($0) == id }
    }

    static func choose() -> UInt32? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 280, height: 28), pullsDown: false)
        for (i, screen) in screens.enumerated() {
            let size = screen.frame.size
            picker.addItem(withTitle: "\(i + 1) · \(screen.localizedName) · \(Int(size.width)) × \(Int(size.height))")
        }
        let prompt = NSAlert()
        prompt.messageText = "本次允许手机查看整块屏幕？"
        prompt.informativeText = "所选屏幕上的其他窗口和通知也会显示。可随时从 Mac 菜单栏停止整屏共享。"
        prompt.accessoryView = picker
        prompt.addButton(withTitle: "仅共享窗口")
        prompt.addButton(withTitle: "允许所选屏幕")
        NSApp.activate(ignoringOtherApps: true)
        guard prompt.runModal() == .alertSecondButtonReturn,
              screens.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return identifier(screens[picker.indexOfSelectedItem])
    }

    init(core: HostCore, displayID: UInt32) {
        self.displayID = displayID
        self.core = core
        super.init()
        item.button?.title = "整屏已允许"
        let menu = NSMenu()
        menu.addItem(withTitle: Self.screen(displayID)?.localizedName ?? "已选显示器", action: nil, keyEquivalent: "")
        let stop = menu.addItem(withTitle: "停止整屏共享", action: #selector(disable), keyEquivalent: "")
        stop.target = self
        item.menu = menu
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        screensChanged()
    }

    @objc private func screensChanged() {
        if Self.screen(displayID) == nil { disable() }
    }

    @objc private func disable() {
        core.endDisplay()
        NSStatusBar.system.removeStatusItem(item)
        NotificationCenter.default.removeObserver(self)
    }
}
