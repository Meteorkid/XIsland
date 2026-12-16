import AppKit
import SwiftUI

/// 非激活面板只在用户点击后接收键盘。输入法候选期间的回车完全交给系统。
final class QuickReplyTextView: NSTextView {
    var onSubmit: () -> Void = {}
    var onDismiss: () -> Void = {}
    var onEdit: () -> Void = {}
    var onText: (String) -> Void = { _ in }
    var requestedFocus: UUID?

    override var needsPanelToBecomeKey: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onEdit()
        window?.makeKey()
        super.mouseDown(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        onText(string)
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.keyCode == 36 || event.keyCode == 76 {
            guard !event.isARepeat else { return }
            let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
            if flags.isEmpty { onSubmit(); return }
            if flags == .shift { insertNewline(nil); return }
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender) }
        else { onDismiss() }
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        // 回复框有焦点时，不能让 SwiftUI 的全局快捷键批准、拒绝或回答另一张卡片。
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.modifierFlags.contains(.command), ["y", "n", "1", "2", "3"].contains(key) { return true }
        guard !hasMarkedText() else { return false }
        if event.keyCode == 53 { onDismiss(); return true }
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        switch key {
        case "a": selectAll(nil)
        case "x": cut(nil)
        case "c": copy(nil)
        case "v": pasteAsPlainText(nil)
        case "z": undoManager?.undo()
        default: return false
        }
        return true
    }
}

struct QuickReplyEditor: NSViewRepresentable {
    let controller: QuickReplyController
    let presentation: UUID
    let submit: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = QuickReplyTextView(frame: scroll.contentView.bounds)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.autoresizingMask = [.width]
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.font = .systemFont(ofSize: 13)
        view.textColor = .labelColor
        view.insertionPointColor = .controlAccentColor
        view.setAccessibilityIdentifier("island.quickReply.editor")
        view.setAccessibilityLabel(ReplyCopy.placeholder)
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? QuickReplyTextView else { return }
        view.isEditable = controller.sending == nil
        view.onEdit = { if controller.presentation == presentation { controller.pin() } }
        view.onText = { value in
            guard controller.presentation == presentation else { return }
            controller.draft = value
        }
        view.onSubmit = submit
        view.onDismiss = { if controller.presentation == presentation { controller.dismiss() } }
        if !view.hasMarkedText(), view.string != controller.draft {
            view.string = controller.draft
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        }
        if let id = controller.focusRequest, id != view.requestedFocus {
            view.requestedFocus = id
            DispatchQueue.main.async { [weak view] in
                guard controller.presentation == presentation, controller.focusRequest == id,
                      let view, let window = view.window else { return }
                window.makeKey()
                window.makeFirstResponder(view)
            }
        }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        guard let view = scroll.documentView as? QuickReplyTextView else { return }
        view.onText = { _ in }
        view.onEdit = {}
        view.onSubmit = {}
        view.onDismiss = {}
    }
}
