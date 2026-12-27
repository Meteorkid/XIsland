import DIShared
import SwiftUI

enum ReplyCopy {
    static var reply: String { L10n.localized("quickReply", zh: "回复", ko: "답장", ja: "返信", fr: "Répondre", en: "Reply") }
    static var placeholder: String {
        L10n.localized("replyPlaceholder", zh: "输入下一步要求…", ko: "다음 요청 입력…", ja: "次の指示を入力…",
                       fr: "Saisissez la suite…", en: "What should happen next?")
    }
    static var copy: String { L10n.localized("replyCopy", zh: "复制", ko: "복사", ja: "コピー", fr: "Copier", en: "Copy") }
    static var send: String { L10n.localized("replySend", zh: "发送", ko: "전송", ja: "送信", fr: "Envoyer", en: "Send") }
    static var copyAndOpen: String {
        L10n.localized("replyOpen", zh: "复制并打开", ko: "복사 후 열기", ja: "コピーして開く", fr: "Copier et ouvrir", en: "Copy & open")
    }
    static var defaults: [String] {
        [L10n.continueNextStep,
         L10n.localized("replyTest", zh: "运行测试", ko: "테스트 실행", ja: "テストを実行", fr: "Tester", en: "Run tests"),
         L10n.localized("replyImprove", zh: "继续优化", ko: "계속 개선", ja: "改善を続ける", fr: "Optimiser", en: "Refine")]
    }
}

struct QuickReplySettingsView: View {
    @AppStorage(TaskAttentionSettings.cursorReplyKey, store: AppPreferences.defaults) private var cursorReply = false
    var onDisableCursorReply: () -> Void = {}
    @AppStorage(TaskAttentionSettings.quickReplyKey, store: AppPreferences.defaults) private var show = true
    @AppStorage("quickReplyPreset1", store: AppPreferences.defaults) private var first = ""
    @AppStorage("quickReplyPreset2", store: AppPreferences.defaults) private var second = ""
    @AppStorage("quickReplyPreset3", store: AppPreferences.defaults) private var third = ""

    var body: some View {
        DisclosureGroup(L10n.isChinese ? "快捷回复" : "Quick replies") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(L10n.isChinese ? "完成提醒中显示回复框" : "Show a reply box on completion", isOn: $show)
                    .accessibilityIdentifier("preferences.quickReplyOnCompletion")
                Text(L10n.isChinese ? "点短语只填入草稿。按回车执行框内标明的操作，⇧ 回车换行。直接发送会用原客户端账号继续任务，可能产生用量。"
                     : "Phrases fill the draft. Return performs the labeled action. Shift-Return adds a line. Sending uses the client account and may incur usage.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle(L10n.isChinese ? "Cursor 完成后允许原会话回复（实验）" : "Reply in Cursor after completion (experimental)",
                       isOn: $cursorReply)
                    .accessibilityIdentifier("preferences.cursorStopReply")
                    .disabled(!show && !cursorReply)
                    .onChange(of: cursorReply && show) { _, enabled in
                        if !enabled { onDisableCursorReply() }
                    }
                Text(L10n.isChinese
                     ? "需开启完成提醒。支持的回合最多等待 \(DIQuickReply.cursorOfferSeconds) 秒，超时保留草稿。"
                     : "Requires completion alerts. Eligible turns wait up to \(DIQuickReply.cursorOfferSeconds) seconds. Unsent drafts are kept.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(Array([$first, $second, $third].enumerated()), id: \.offset) { index, field in
                    TextField(ReplyCopy.defaults[index], text: field)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("preferences.quickReplyPreset\(index + 1)")
                }
                Button(L10n.isChinese ? "恢复默认短语" : "Restore default phrases") { first = ""; second = ""; third = "" }
                    .controlSize(.small)
            }.padding(.top, 8)
        }
        .padding(.vertical, 6)
    }
}

struct QuickReplyComposer: View {
    @Environment(SessionManager.self) private var manager
    @AppStorage("quickReplyPreset1", store: AppPreferences.defaults) private var first = ""
    @AppStorage("quickReplyPreset2", store: AppPreferences.defaults) private var second = ""
    @AppStorage("quickReplyPreset3", store: AppPreferences.defaults) private var third = ""
    @State private var jump = SessionJumpState()
    @State private var copyNotice: String?
    let session: AgentSession
    let onDelivered: () -> Void

    private var reply: QuickReplyController { manager.quickReply }
    private var busy: Bool { reply.sending != nil || jump.isRunning }
    private var action: QuickReplyAction { reply.action(in: manager) }
    private var ready: Bool { !busy && !reply.needsReview && DIQuickReply.validText(reply.draft) }
    private var label: String {
        switch action {
        case .send: return ReplyCopy.send
        case .copyAndOpen: return ReplyCopy.copyAndOpen
        case .copy: return ReplyCopy.copy
        }
    }

    private var status: String? {
        if busy { return jump.noticeMessage ?? (L10n.isChinese ? "正在等待客户端确认…" : "Waiting for the client…") }
        if reply.needsReview { return L10n.isChinese ? "未收到回执，请先检查原会话" : "No receipt. Check the original chat." }
        if let error = jump.errorMessage { return error }
        if let copyNotice { return copyNotice }
        if reply.draft.utf8.count > DIQuickReply.maxBytes {
            return L10n.isChinese ? "回复超过 16 KB，请缩短后再发送" : "Shorten the reply to 16 KB."
        }
        if reply.feedback == .unavailable {
            return L10n.isChinese ? "客户端不可用，草稿已保留" : "Client unavailable. Draft kept."
        }
        if reply.target != nil && action != .send {
            return L10n.isChinese ? "直发已结束，草稿已保留。请点击右侧按钮" : "Direct reply closed. Draft kept. Use the button."
        }
        if reply.feedback == .changed || (reply.target != nil && reply.target != session.quickReplyTarget) {
            return L10n.isChinese ? "会话有更新，请重新选择回复" : "Chat changed. Reopen the reply."
        }
        return nil
    }

    var body: some View {
        let token = reply.presentation
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrowshape.turn.up.left.fill").foregroundStyle(.cyan)
                Text(session.agentType.shortName).fontWeight(.semibold).fixedSize()
                Text(session.displayTitle).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let deadline = reply.target?.expiresAt, action == .send, !busy, deadline > Date() {
                    Text(timerInterval: deadline.addingTimeInterval(-Double(DIQuickReply.cursorOfferSeconds))...deadline,
                         countsDown: true, showsHours: false)
                        .monospacedDigit().frame(width: 35)
                        .foregroundStyle(.cyan)
                        .accessibilityLabel(L10n.isChinese ? "直发剩余时间" : "Direct reply time left")
                }
                Text(String(session.id.suffix(6))).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary).help(session.id).fixedSize()
                Button { reply.dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .help(L10n.isChinese ? "关闭并保留本次草稿" : "Close and keep this draft")
                .accessibilityIdentifier("island.quickReply.close")
            }
            .font(.system(size: 11))
            HStack(alignment: .bottom, spacing: 6) {
                ZStack(alignment: .topLeading) {
                    QuickReplyEditor(controller: reply, presentation: token, submit: {
                        // 输入中直发到期，回车不能突然改为覆盖剪贴板或打开另一个应用。
                        if reply.target == nil || action == .send { perform(token) }
                    })
                    if reply.draft.isEmpty {
                        Text(ReplyCopy.placeholder).foregroundStyle(.secondary).font(.system(size: 13))
                            .padding(.leading, 5).padding(.top, 2).allowsHitTesting(false)
                    }
                }
                .frame(height: 37)
                .padding(.vertical, 7).padding(.leading, 4)
                Button { perform(token) } label: {
                    HStack(spacing: 4) {
                        if busy { ProgressView().controlSize(.mini) }
                        else { Image(systemName: action == .send ? "arrow.up" : "doc.on.doc") }
                        Text(label).font(.system(size: 11, weight: .semibold))
                    }
                    .fixedSize().padding(.horizontal, 10).frame(height: 28)
                    .foregroundStyle(ready ? Color.black : Color.secondary)
                    .background(ready ? Color.cyan : Color.primary.opacity(0.08), in: Capsule())
                }
                .help(action == .send ? (L10n.isChinese ? "回车发送到此会话，⇧ 回车换行" : "Return sends to this chat. Shift-Return adds a line.") : label)
                .accessibilityIdentifier("island.quickReply.action")
                .disabled(!ready)
                .padding([.trailing, .bottom], 6)
            }
            .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.12)))
            HStack(spacing: 6) {
                if let status {
                    Text(status).lineLimit(1).truncationMode(.tail).help(status)
                        .foregroundStyle(reply.needsReview || jump.errorMessage != nil ? Color.orange : Color.secondary)
                    if reply.needsReview {
                        Button(L10n.isChinese ? "已核对" : "Checked") { reply.acknowledgeUncertainDelivery() }
                            .foregroundStyle(.cyan).fixedSize()
                    }
                } else {
                    ForEach(Array([first, second, third].enumerated()), id: \.offset) { index, value in
                        let phrase = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ReplyCopy.defaults[index] : value
                        Button {
                            reply.draft = reply.draft.isEmpty ? phrase : reply.draft + "\n" + phrase
                            reply.focus()
                        } label: {
                            Text(phrase).lineLimit(1).padding(.horizontal, 8).frame(height: 22)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                        }.help(phrase).accessibilityIdentifier("island.quickReply.preset.\(index)")
                    }
                }
                Spacer(minLength: 0)
                if action != .copy || reply.needsReview {
                    Button { copy(open: false) } label: { Image(systemName: "doc.on.doc").frame(width: 22, height: 22) }
                        .disabled(busy || reply.draft.isEmpty).help(ReplyCopy.copy)
                }
            }
            .font(.system(size: 11, weight: .medium)).frame(height: 22)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .onChange(of: reply.draft) { _, _ in copyNotice = nil }
        .onDisappear { jump.cancel() }
    }

    private func perform(_ token: UUID) {
        guard ready, reply.presentation == token, reply.selected === session else { return }
        switch action {
        case .send:
            Task { @MainActor in
                guard reply.presentation == token else { return }
                if await reply.submit(in: manager) { onDelivered() }
            }
        case .copyAndOpen: copy(open: true)
        case .copy: copy(open: false)
        }
    }

    private func copy(open: Bool) {
        guard reply.selected === session, !busy else { return }
        reply.pin()
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        guard clipboard.setString(reply.draft, forType: .string) else {
            copyNotice = L10n.isChinese ? "复制失败，草稿已保留" : "Copy failed. Draft kept."
            return
        }
        copyNotice = L10n.isChinese ? "已复制，请在原会话粘贴并发送" : "Copied. Paste and send in the original chat."
        if open && manager.isReplySessionCurrent(session) {
            jump.request(session, manager: manager, perform: TerminalJumpManager.openExactConversation)
        }
    }
}
