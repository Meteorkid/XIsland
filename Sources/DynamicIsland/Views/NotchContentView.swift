import SwiftUI

enum IslandState: Equatable {
    case collapsed
    case expanded
    case permission(String)
    case question(String)
    case planReview(String)
}

struct NotchContentView: View {
    @Environment(SessionManager.self) private var manager
    @Environment(AudioEngine.self) private var audio
    @Environment(QuotaTracker.self) private var quotaTracker
    @Environment(ThemeManager.self) private var themeManager
    @State private var islandObscuredByNotch = false
    @State private var state: IslandState = .collapsed
    @State private var isHovering = false
    @State private var isHoveringPill = false
    @State private var jellyTrigger = false
    @State private var jellySettled = false
    @State private var showContent = false
    @State private var jumpMouseLocation: CGPoint?
    @State private var hoverPolling = HoverPollingController()
    @State private var isHoverPollingActive = false
    @State private var lastCollapseAt: Date = .distantPast
    @State private var expandPending = false
    @State private var collapseAnimating = false
    @State private var collapseGeneration = 0
    /// 收起看门狗的兜底任务，见 `scheduleCollapseWatchdog`。
    @State private var collapseWatchdogWorkItem: DispatchWorkItem?
    @State private var previousMouseY: CGFloat = 0
    @State private var previousMouseLocation: CGPoint?
    @State private var lastMouseMovementAt: Date = .distantPast
    @State private var jellyGeneration: UInt = 0
    @State private var magneticOffset: CGSize = .zero
    @State private var lastScrollExpandAt: Date = .distantPast
    @State private var autoCollapseCountdown = ExpandedAutoCollapseCountdown()
    /// 程序化展开（完成提醒）后的自动收起；与鼠标离开触发的倒计时分开。
    @State private var attentionCollapseWorkItem: DispatchWorkItem?
    /// 提醒展开的保持窗口：在此期间不使用「鼠标离开」的短计时，避免两套倒计时竞争导致提前收起。
    @State private var attentionHoldUntil: Date?
    @State private var lastExpandedInteractionMarkAt: Date = .distantPast
    /// Last known expanded `shapeHeight` (black panel), used to interpolate notch corner radii with `shapeHeight` during spring (avoids boolean snap).
    @State private var cachedExpandedShapeHeight: CGFloat = 220
    @State private var measuredPanelHeight: CGFloat?
    @State private var reopenHint: (signature: Int, height: CGFloat)?
    @State private var hasTemporaryLayout = false
    @AppStorage("recapOnlyCards") private var recapOnlyCards = false
    @State var activityLogExpanded = false
    @State private var notificationTokens: [NSObjectProtocol] = []
    @State private var preparedHandoffGeneration: UInt64?
    @State private var handoffContentVisible = true
    @State private var handoffResizePending = false
    @State private var interactionExpansionAfterHandoff = false
    @State private var taskAttentionPresented = false
    @AppStorage("disableAnimations") private var disableAnimations = false
    @AppStorage("reduceMotion") private var appReduceMotion = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool {
        !IslandMotionPolicy(reduceMotion: appReduceMotion, systemReduceMotion: systemReduceMotion,
                            disableAnimations: disableAnimations).allowsContinuousAnimation
    }
    @AppStorage("animationIntensity") private var animationIntensity = IslandAnimationIntensity.defaultValue.rawValue
    @AppStorage("jellyIntensity") private var jellyIntensity = IslandJellyIntensity.defaultValue.rawValue
    @AppStorage("autoCollapseEnabled") private var autoCollapseEnabled = true
    /// 指针连续离开面板与岛后的等待时间；0立即开始收起，关闭由独立开关控制。
    @AppStorage("pointerExitCollapseDelay") private var pointerExitCollapseDelay = AutoCollapseSettings.defaultDelay
    @AppStorage("hoverToExpandPanel") private var hoverToExpandPanel = false
    @AppStorage("smartSuppression") private var smartSuppression = true
    @AppStorage("taskAttentionEnabled") private var taskAttentionEnabled = true
    @AppStorage(ApprovalContextMapSettings.enabledKey) private var approvalContextMapEnabled = true
    @AppStorage(TaskAttentionSettings.onCompletionKey) private var taskAttentionOnCompletion = true
    @AppStorage(TaskAttentionSettings.quickReplyKey, store: AppPreferences.defaults) private var quickReplyOnCompletion = true
    @AppStorage(TaskAttentionSettings.onInteractionKey) private var taskAttentionOnInteraction = true
    @AppStorage(TaskAttentionSettings.forceAcrossSpacesKey) private var taskAttentionAcrossSpaces = false
    @AppStorage("autoHideWhenNoActiveSessions") private var autoHideWhenNoActiveSessions = false
    @AppStorage("panelWidth") private var panelWidth = 380.0
    @AppStorage("panelMaxHeight") private var panelMaxHeight = 620.0
    @AppStorage("showActivityTicker") private var showActivityTicker = true
    @AppStorage("symbolEffectsEnabled") private var symbolEffectsEnabled = true
    @AppStorage("tickerContentMode") private var tickerContentMode = CollapsedTickerContentMode.defaultValue.rawValue
    @AppStorage("tickerSpeed") private var tickerSpeed = 25.0
    var onSizeChange: ((CGFloat, CGFloat, Bool) -> Void)?
    var windowProvider: () -> NotchWindow? = {
        NSApp.windows.first(where: { $0 is NotchWindow }) as? NotchWindow
    }

    private var notchWindow: NotchWindow? { windowProvider() }

    // MARK: - IslandSizeCalculator delegates

    private static let magneticMaxOffset: CGFloat = 8
    private static let magneticRange: CGFloat = 80

    private var collapsedShapeHeight: CGFloat { IslandSizeCalculator.collapsedShapeHeight }
    private let tickerLineHeight: CGFloat = 18
    private var showCollapsedTicker: Bool { showActivityTicker && !isExpanded }
    private var collapsedOuterHeight: CGFloat {
        collapsedShapeHeight + (showCollapsedTicker ? tickerLineHeight + 4 : 0)
    }

    private var isReadyForLinkedPreview: Bool {
        state == .collapsed && !expandPending && !collapseAnimating
    }

    private var hasUnreviewedTaskAttention: Bool {
        manager.sessions.contains {
            $0.hasPendingInteraction || ($0.status == .completed && $0.completionNeedsReview)
                || [.waitingPermission, .waitingAnswer, .waitingPlanReview].contains($0.status)
        }
    }

    private func updateTaskAttentionPresentation() {
        let visible = notchWindow.map {
            $0.isVisible && !NSApp.isHidden && !$0.isHiddenByIslandSwitch
                && !$0.isInteractiveSwitchPreviewActive && !$0.isSwitchingApps
        } ?? false
        if taskAttentionPresented != visible { taskAttentionPresented = visible }
    }

    private func updateLinkedPreviewReadiness() {
        notchWindow?.isCollapsedPreviewReady = isReadyForLinkedPreview
    }

    private var isExpanded: Bool { state != .collapsed }

    /// 展开决策的输入快照。只读状态，无副作用；触发源竞争时由 `IslandExpansionRouter` 裁决。
    private var expansionContext: IslandExpansionContext {
        var context = IslandExpansionContext()
        context.isExpanded = isExpanded
        context.expandPending = expandPending
        context.collapseAnimating = collapseAnimating
        context.isSwitchingApps = notchWindow?.isSwitchingApps == true
        context.hasVisibleSessions = !manager.visibleSessions.isEmpty
        context.hasPendingInteraction = manager.hasInteraction
        context.interactionTarget = Self.initialAutoExpandedState(for: manager)
        context.hoverToExpandEnabled = hoverToExpandPanel
        context.smartSuppressionActive = smartSuppression && isAgentTerminalFocused()
        return context
    }

    private var contentWidth: CGFloat {
        isExpanded ? expandedWidth : pillWidth
    }

    private var contentHeight: CGFloat {
        isExpanded ? expandedHeight : collapsedOuterHeight
    }

    private var expandedWidth: CGFloat {
        IslandSizeCalculator.expandedWidth(for: state, panelWidth: panelWidth)
    }

    private var expandedHeight: CGFloat {
        isExpanded ? targetSize(for: state).height : 0
    }

    /// 只在收起、重开时核对普通列表，避免动画和流式回复的每一帧都扫描任务。
    /// 仅用于首帧估算，不保存正文，也不参与会话或回复目标的判定。
    private func reopenSignature() -> Int? {
        guard !hasTemporaryLayout, manager.quickReply.selected == nil,
              !activityLogExpanded, !manager.hasInteraction else { return nil }
        var signature = Hasher()
        signature.combine(panelWidth)
        signature.combine(panelMaxHeight)
        signature.combine(manager.grouping)
        signature.combine(quotaTracker.quotas.isEmpty)
        signature.combine(recapOnlyCards)
        for session in manager.filteredSessions {
            signature.combine(session.replyIdentity)
            signature.combine(session.status)
            signature.combine(session.lastActivityTime)
            signature.combine(session.childRevision.eventVersion)
            signature.combine(session.prompt)
            signature.combine(session.agentResponse)
            signature.combine(session.recapText)
        }
        return signature.finalize()
    }

    private var shapeWidth: CGFloat {
        isExpanded ? expandedWidth : pillWidth
    }

    private var shapeHeight: CGFloat {
        isExpanded ? expandedHeight : collapsedOuterHeight
    }

    /// 0 = collapsed strip (flat top), 1 = full expanded card — follows `shapeHeight` during spring so corners don’t snap before size.
    private var notchShapeOpenProgress: CGFloat {
        NotchShapeGeometry.openProgress(
            shapeHeight: shapeHeight,
            cachedExpandedShapeHeight: cachedExpandedShapeHeight
        )
    }

    private var notchTopCornerRadius: CGFloat {
        NotchShapeGeometry.topCornerRadius(state: state)
    }

    private var notchBottomCornerRadius: CGFloat {
        NotchShapeGeometry.bottomCornerRadius(openProgress: notchShapeOpenProgress)
    }

    struct HoverJellyScale: Equatable {
        let xPop: CGFloat
        let xSettle: CGFloat
        let yPop: CGFloat
        let ySettle: CGFloat
    }

    private var resolvedAnimationIntensity: IslandAnimationIntensity {
        Self.resolvedAnimationIntensity(rawValue: animationIntensity, reduceMotion: reduceMotion)
    }

    private var resolvedJellyIntensity: IslandJellyIntensity {
        Self.resolvedJellyIntensity(rawValue: jellyIntensity)
    }

    private var hoverJellyScale: HoverJellyScale {
        Self.hoverJellyScale(for: resolvedJellyIntensity)
    }

    private var expandSpring: Animation {
        Self.expandSpring(for: resolvedAnimationIntensity)
    }

    private var collapseSpring: Animation {
        Self.collapseSpring(for: resolvedAnimationIntensity)
    }

    private var contentFade: Animation {
        Self.contentFade(for: resolvedAnimationIntensity)
    }

    private var resolvedTickerContentMode: CollapsedTickerContentMode {
        Self.resolvedTickerContentMode(rawValue: tickerContentMode)
    }

    struct TransitionTiming: Equatable {
        let expandStartDelay: TimeInterval
        let contentRevealDelay: TimeInterval
        let collapseCompletionDelay: TimeInterval
    }

    static func resolvedAnimationIntensity(rawValue: String, reduceMotion: Bool) -> IslandAnimationIntensity {
        IslandAnimationIntensity.resolve(rawValue: rawValue, reduceMotion: reduceMotion)
    }

    static func resolvedJellyIntensity(rawValue: String) -> IslandJellyIntensity {
        IslandJellyIntensity.resolve(rawValue: rawValue)
    }

    static func resolvedTickerContentMode(rawValue: String) -> CollapsedTickerContentMode {
        CollapsedTickerContentMode.resolve(rawValue: rawValue)
    }

    static func hoverJellyScale(for intensity: IslandJellyIntensity) -> HoverJellyScale {
        switch intensity {
        case .low:
            return .init(xPop: 0.97, xSettle: 0.99, yPop: 1.10, ySettle: 1.03)
        case .medium:
            return .init(xPop: 0.94, xSettle: 0.98, yPop: 1.25, ySettle: 1.08)
        case .high:
            return .init(xPop: 0.90, xSettle: 0.96, yPop: 1.40, ySettle: 1.12)
        }
    }

    static func shouldTriggerHoverJelly(
        isPointerInside: Bool,
        isExpanded: Bool,
        collapseAnimating: Bool,
        previousMouseY: CGFloat,
        currentMouseY: CGFloat,
        isHandoffSuppressed: Bool = false,
        isSwitchingApps: Bool = false
    ) -> Bool {
        isPointerInside && !isExpanded && !collapseAnimating && previousMouseY < currentMouseY
            && !isHandoffSuppressed && !isSwitchingApps
    }

    static func shouldAllowHoverExpansion(
        isPointerInside: Bool, isExpanded: Bool, collapseAnimating: Bool,
        isHandoffSuppressed: Bool, isSwitchingApps: Bool
    ) -> Bool {
        isPointerInside && !isExpanded && !collapseAnimating
            && !isHandoffSuppressed && !isSwitchingApps
    }

    /// 收起看门狗是否应当介入。
    ///
    /// 抽成静态函数以便单测：看门狗的唯一职责是「收拾没收尾的收起」，
    /// 判定必须严格——世代不符（已有更新的收起/展开）或动画已正常结束，都不应介入，
    /// 否则会与正常路径重复复位窗口。
    static func shouldWatchdogForceSettle(
        watchdogGeneration: Int,
        currentGeneration: Int,
        collapseAnimating: Bool
    ) -> Bool {
        watchdogGeneration == currentGeneration && collapseAnimating
    }

    static func magneticOffset(
        mouseLocation: CGPoint,
        windowFrame: CGRect,
        collapsedShapeHeight: CGFloat,
        isExpanded: Bool,
        collapseAnimating: Bool,
        isHandoffSuppressed: Bool = false,
        isSwitchingApps: Bool = false
    ) -> CGSize {
        guard !isExpanded, !collapseAnimating, !isHandoffSuppressed, !isSwitchingApps else { return .zero }

        let pillCenterX = windowFrame.midX
        let pillCenterY = windowFrame.minY + collapsedShapeHeight / 2
        let dx = mouseLocation.x - pillCenterX
        let dy = mouseLocation.y - pillCenterY
        let distance = sqrt(dx * dx + dy * dy)

        guard distance < magneticRange, distance > 1 else {
            return .zero
        }

        let strength = 1.0 - distance / magneticRange
        let offsetX = dx * strength * 0.15
        let clamped = max(-magneticMaxOffset, min(magneticMaxOffset, offsetX))
        return CGSize(width: clamped, height: 0)
    }

    static func transitionTiming(
        disableAnimations: Bool,
        intensity: IslandAnimationIntensity = .medium
    ) -> TransitionTiming {
        guard !disableAnimations else {
            return TransitionTiming(expandStartDelay: 0, contentRevealDelay: 0, collapseCompletionDelay: 0)
        }

        switch intensity {
        case .low:
            return TransitionTiming(expandStartDelay: 0.02, contentRevealDelay: 0.08, collapseCompletionDelay: 0.28)
        case .medium:
            return TransitionTiming(expandStartDelay: 0.05, contentRevealDelay: 0.12, collapseCompletionDelay: 0.45)
        case .high:
            return TransitionTiming(expandStartDelay: 0.07, contentRevealDelay: 0.16, collapseCompletionDelay: 0.55)
        }
    }

    private var transitionTiming: TransitionTiming {
        Self.transitionTiming(disableAnimations: disableAnimations, intensity: resolvedAnimationIntensity)
    }

    private static func expandSpring(for intensity: IslandAnimationIntensity) -> Animation {
        IslandMotionTokens.expandSpring(for: intensity)
    }

    private static func collapseSpring(for intensity: IslandAnimationIntensity) -> Animation {
        IslandMotionTokens.collapseSpring(for: intensity)
    }

    private static func contentFade(for intensity: IslandAnimationIntensity) -> Animation {
        IslandMotionTokens.contentFade(for: intensity)
    }

    static func initialAutoExpandedState(for manager: SessionManager) -> IslandState? {
        guard let session = manager.prioritizedInteractionSession else { return nil }

        switch session.status {
        case .waitingPermission:
            return .permission(session.id)
        case .waitingAnswer:
            return .question(session.id)
        case .waitingPlanReview:
            return .planReview(session.id)
        default:
            return nil
        }
    }

    /// 判断是否在专用状态（permission / question / planReview）下显示"查看 Agent Flow"入口。
    ///
    /// 设计约束：
    /// - 仅在专用状态下显示——`.expanded` 已直接渲染完整 Agent Flow，不需要入口；
    ///   `.collapsed` 不展示任何工具栏入口。
    /// - 仅在存在阻塞项目时显示——无阻塞时入口无意义，避免工具栏噪音。
    /// - 纯静态判定，便于单元测试；不读取 SwiftUI 状态。
    ///
    /// - Parameters:
    ///   - state: 当前灵动岛状态。
    ///   - hasAnyBlocker: 是否存在任意阻塞项目（由调用方通过
    ///     `AgentFlowRegion.hasAnyBlocker(agentFlowProjects)` 计算）。
    /// - Returns: 是否应渲染入口按钮。
    static func shouldShowAgentFlowEntry(state: IslandState, hasAnyBlocker: Bool) -> Bool {
        guard hasAnyBlocker else { return false }
        switch state {
        case .permission, .question, .planReview:
            return true
        case .expanded, .collapsed:
            return false
        }
    }

    static func initialIslandState(for manager: SessionManager) -> IslandState {
        initialAutoExpandedState(for: manager) ?? .collapsed
    }

    static func diagnosticsIslandState(for manager: SessionManager, currentState: IslandState) -> IslandState {
        if let interactionState = initialAutoExpandedState(for: manager) {
            return interactionState
        }

        switch currentState {
        case .expanded:
            return .expanded
        case .collapsed, .permission, .question, .planReview:
            return .collapsed
        }
    }

    @MainActor
    static func handleIslandStateChange(_ newState: IslandState, manager: SessionManager) {
        manager.currentIslandState = newState
        AppDelegate.shared?.refreshDiagnostics(islandState: manager.diagnosticsIslandState)
    }

    static func activityTickerText(for session: AgentSession?) -> String {
        guard let session else { return L10n.noActivity }

        let prefix = session.agentType.shortName

        if session.status == .completionUnconfirmed {
            return "\(prefix) · \(L10n.completionUnconfirmed)"
        }

        if let tool = session.currentTool, !tool.isEmpty {
            return "\(prefix) · \(L10n.toolRunning(tool))"
        }

        if let lastEvent = session.events.last {
            if lastEvent.isComplete || lastEvent.completionUnconfirmed {
                return "\(prefix) · \(lastEvent.displayName): \(lastEvent.summary)"
            }
            return "\(prefix) · \(L10n.toolRunning(lastEvent.displayName))"
        }

        if !session.statusText.isEmpty {
            return "\(prefix) · \(session.statusText)"
        }

        return "\(prefix) · \(session.status.displayName)"
    }

    static func projectTickerText(for session: AgentSession?) -> String {
        guard let session else { return L10n.noActivity }
        return "\(session.agentType.shortName) · \(session.workspaceName)"
    }

    static func collapsedTickerText(
        for session: AgentSession?,
        mode: CollapsedTickerContentMode,
        now: Date = Date()
    ) -> String {
        switch mode {
        case .activity:
            return activityTickerText(for: session)
        case .project:
            return projectTickerText(for: session)
        case .automatic:
            let rotationIndex = Int(now.timeIntervalSince1970 / CollapsedTickerContentMode.rotationInterval) % 2
            if rotationIndex == 0 {
                return activityTickerText(for: session)
            }
            return projectTickerText(for: session)
        }
    }

    var body: some View {
        contentWithInteractionObservers
    }

    // 拆分泛型修饰链，避免较旧Swift编译器在整段body上类型推断超时。
    private var islandSurface: some View {
        let limits = IslandSizeCalculator.expandedHeightRange(for: state, panelMaxHeight: panelMaxHeight,
            activityLogExpanded: activityLogExpanded, showsReply: manager.quickReply.selected != nil)
        return ZStack(alignment: .top) {
            let scheme = themeManager.resolvedScheme
            IslandSwitchBackground(
                topRadius: notchTopCornerRadius, bottomRadius: notchBottomCornerRadius,
                fillColor: NSColor(IslandStyle.surface(for: scheme)),
                strokeOpacity: IslandStyle.strokeOpacity(for: scheme) + (isHoveringPill ? 0.15 : 0)
            ) { style in
                IslandStyle.shell(style, for: scheme)
            }
            .frame(width: shapeWidth, height: shapeHeight)

            expandedContent
                // 先按面板宽度和内容上限排版，再测量。外层负责动画，不能把当前窗口高度反馈给测量层。
                .frame(minHeight: limits.lowerBound, maxHeight: limits.upperBound, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .onPreferenceChange(TemporarySessionLayoutKey.self) { hasTemporaryLayout = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height in
                    guard isExpanded, height.isFinite, height > 0, measuredPanelHeight != height else { return }
                    measuredPanelHeight = height
                }
                .frame(width: panelWidth, height: expandedHeight, alignment: .top)
                .clipped()
                .opacity(showContent ? 1 : 0)
                .allowsHitTesting(showContent)
                .accessibilityHidden(!showContent)
                .zIndex(1)

            ZStack(alignment: .top) {
                CollapsedPillView(obscuredByNotch: islandObscuredByNotch, isExpanded: isExpanded) {
                    if case .expand(let target) = IslandExpansionRouter.decide(.click, expansionContext) {
                        expand(to: target)
                    }
                }
                .frame(width: shapeWidth, height: collapsedShapeHeight)

                if showCollapsedTicker {
                    collapsedTickerView
                }
            }
            .frame(width: shapeWidth, height: collapsedOuterHeight)
            .offset(magneticOffset)
            .opacity(showContent || !handoffContentVisible ? 0 : 1)
            .allowsHitTesting(!showContent)
            .accessibilityHidden(showContent)
            .zIndex(0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .contentShape(Rectangle())
        .onHover { _ in pollMousePosition() }
        .contextMenu {
            Button {
                audio.isMuted.toggle()
            } label: {
                Label(audio.isMuted ? L10n.unmute : L10n.soundMute,
                      systemImage: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            Divider()
            Toggle(L10n.taskAttention, isOn: $taskAttentionEnabled)
            if taskAttentionEnabled {
                Toggle(L10n.taskAttentionOnCompletion, isOn: $taskAttentionOnCompletion)
                Toggle(L10n.taskAttentionOnInteraction, isOn: $taskAttentionOnInteraction)
                Toggle(L10n.taskAttentionAcrossSpaces, isOn: $taskAttentionAcrossSpaces)
            }
            Toggle(L10n.approvalContextMap, isOn: $approvalContextMapEnabled)
            if approvalContextMapEnabled {
                Button(L10n.approvalGraphMCPConfigure) {
                    AppDelegate.shared?.requestApprovalGraphMCPConfiguration(force: true)
                }
            }
            Divider()
            Button(L10n.prefsEllipsis) {
                openSettingsWindow()
            }
            if isExpanded {
                Divider()
                Button(L10n.dismissAll) {
                    for s in manager.visibleSessions {
                        manager.dismissSession(s)
                    }
                }
            }
            Divider()
            Button(L10n.quitApp) {
                NSApp.terminate(nil)
            }
        }
        .accessibilityIdentifier(TestAccessibility.islandRoot)
        .environment(\.taskAttentionPresented, taskAttentionPresented)
        .preferredColorScheme(themeManager.resolvedScheme)
    }

    private var contentWithLayoutObservers: some View {
        islandSurface
        .onChange(of: hasUnreviewedTaskAttention) { _, hasAttention in
            if !hasAttention { notchWindow?.releaseTaskAttentionProtection() }
        }
        .onChange(of: taskAttentionEnabled) { _, enabled in
            if !enabled { notchWindow?.releaseTaskAttentionProtection() }
        }
        .onChange(of: approvalContextMapEnabled) { _, enabled in
            if enabled {
                AppDelegate.shared?.requestApprovalGraphMCPConfiguration()
            } else {
                Task { await ZeroConfigManager.setApprovalGraphMCPEnabled(false) }
            }
        }
        .onChange(of: isReadyForLinkedPreview, initial: true) { _, _ in
            updateLinkedPreviewReadiness()
        }
        .onChange(of: CGSize(width: expandedWidth, height: expandedHeight)) { _, size in
            if isExpanded {
                cachedExpandedShapeHeight = max(collapsedShapeHeight + 1, size.height)
                reportSize()
            }
        }
        .onChange(of: state) { _, newState in
            cancelAutoCollapse()
            Self.handleIslandStateChange(newState, manager: manager)
        }
        .onChange(of: autoCollapseEnabled) { _, _ in
            cancelAutoCollapse()
        }
        .onChange(of: pointerExitCollapseDelay) { _, _ in
            cancelAutoCollapse()
        }
        .onChange(of: manager.activeSessions.count) { _, _ in
            reportSize()
        }
        .onChange(of: showActivityTicker) { _, _ in
            reportSize()
        }
        .onChange(of: pillWidth) { _, _ in
            if !isExpanded { reportSize() }
        }
        .onChange(of: collapsedShapeHeight) { _, _ in
            if !isExpanded { reportSize() }
        }
        .onChange(of: manager.visibleSessions.count) { oldCount, newCount in
            reportSize()
            if autoHideWhenNoActiveSessions {
                if newCount == 0 && oldCount > 0 {
                    let generation = collapseGeneration
                    let windowGeneration = notchWindow?.handoffState.generation
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        if manager.visibleSessions.isEmpty, !manager.quickReply.protectsPanel, generation == collapseGeneration,
                           let window = notchWindow, windowGeneration == window.handoffState.generation,
                           !window.isSwitchingApps, window.handoffState.pendingPreparation == nil {
                            window.orderOut(nil)
                        }
                    }
                } else if newCount > 0 && oldCount == 0 {
                    if let window = notchWindow,
                       !window.isHiddenByIslandSwitch, !window.isSwitchingApps,
                       window.handoffState.pendingPreparation == nil {
                        window.orderFrontRegardless()
                    }
                }
            }
        }
    }

    private var contentWithLifecycleObservers: some View {
        contentWithLayoutObservers
        .onAppear {
            if let w = notchWindow {
                islandObscuredByNotch = w.isObscuredByPhysicalNotch()
            }
            let initialState = notchWindow?.handoffState.pendingPreparation == nil
                ? Self.initialIslandState(for: manager) : .collapsed
            state = initialState
            Self.handleIslandStateChange(initialState, manager: manager)
            if initialState != .collapsed {
                showContent = true
                cachedExpandedShapeHeight = max(collapsedShapeHeight + 1, expandedHeight)
            }
            if let window = notchWindow { installHandoffHandler(on: window) }
            reportSize()
            startHoverPolling()
            let collapseToken = NotificationCenter.default.addObserver(forName: .xislandCollapse, object: nil, queue: .main) { _ in
                collapse()
            }
            let toggleToken = NotificationCenter.default.addObserver(forName: .xislandToggleActivityLog, object: nil, queue: .main) { _ in
                toggleActivityLog()
            }
            notificationTokens = [collapseToken, toggleToken]
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandDidFinishInteractivePreview)) { notification in
            guard let window = notchWindow, notification.object as AnyObject? === window else { return }
            updateTaskAttentionPresentation()
            flushHandoffWindowResize()
            resumeDeferredInteractionExpansion()
            startHoverPolling()
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandTaskAttention)) { notification in
            guard let window = notchWindow, notification.object as AnyObject? === window,
                  taskAttentionEnabled,
                  let event = notification.userInfo?["event"] as? TaskAttentionEvent,
                  manager.isCurrentTaskAttention(event) else { return }
            // 完成提醒不打开详情；并行审批到达时仍优先保留真实交互面板。
            guard !event.kind.isPassive || manager.hasInteraction else { return }
            cancelAutoCollapse()
            if manager.hasInteraction {
                autoExpandForInteraction()
            } else {
                // 仅能观察等待状态的客户端回到总览，通过原有跳转入口处理。
                expand(to: .expanded)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandRequestExpand)) { note in
            guard let window = notchWindow, note.object as AnyObject? === window else { return }
            let event = note.userInfo?["event"] as? TaskAttentionEvent
            if let event, event.kind.isPassive {
                guard manager.isCurrentTaskAttention(event), !manager.hasInteraction,
                      !manager.quickReply.protectsPanel else { return }
                if quickReplyOnCompletion, let session = manager.sessionForNavigation(event.sessionID) {
                    manager.quickReply.present(session, automatic: true)
                }
            }
            // 提醒类事件要求用户立刻看到完整面板，而不是只显示一个提示药丸。
            requestAttentionExpansion()
            // 完成不是必须立刻处理的事项：停留几秒后自动收起，避免面板一直挡着。
            if event?.kind.isPassive == true {
                scheduleAttentionAutoCollapse()
            }
        }
        .onChange(of: manager.quickReply.protectsPanel) { _, editing in
            cancelAutoCollapse()
            if editing { cancelAttentionAutoCollapse() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandScrollDown)) { _ in
            let now = Date()
            var context = expansionContext
            context.secondsSinceLastScrollExpand = now.timeIntervalSince(lastScrollExpandAt)
            guard case .expand(let target) = IslandExpansionRouter.decide(.scroll, context) else {
                return
            }

            lastScrollExpandAt = now
            expand(to: target)
        }
        .onDisappear {
            taskAttentionPresented = false
            notchWindow?.removeHandoffPreparationHandler()
            collapseGeneration += 1
            stopHoverPolling()
            cancelCollapseWatchdog()
            for token in notificationTokens {
                NotificationCenter.default.removeObserver(token)
            }
            notificationTokens = []
        }
    }

    private var contentWithInteractionObservers: some View {
        contentWithLifecycleObservers
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notification in
            guard let window = notchWindow, notification.object as? NotchWindow === window else { return }
            restoreHandoffContentAfterExplicitShow()
            pollMousePosition()
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandDidPresentWindow)) { notification in
            guard let window = notchWindow, notification.object as? NotchWindow === window else { return }
            updateTaskAttentionPresentation()
            flushHandoffWindowResize()
            restoreHandoffContentAfterExplicitShow(didPresentWindow: true)
            startHoverPolling()
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandHandoffLayoutDidUnlock)) { notification in
            guard let window = notchWindow, notification.object as? NotchWindow === window else { return }
            flushHandoffWindowResize()
            restoreHandoffContentAfterExplicitShow()
        }
        .onReceive(NotificationCenter.default.publisher(for: .xislandDidFinishHandoff)) { notification in
            guard let window = notchWindow, notification.object as? NotchWindow === window else { return }
            updateTaskAttentionPresentation()
            resumeDeferredInteractionExpansion()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in
            pollMousePosition()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
            restoreHandoffContentAfterExplicitShow()
            pollMousePosition()
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { clearHoverJellyState(animated: false) }
            pollMousePosition()
        }
        .onChange(of: manager.focusedInteraction) { _, focus in
            guard focus != nil else { return }
            if isExpanded { state = manager.currentIslandState; reportSize() }
        }
        .onChange(of: manager.hasInteraction) { _, hasInteraction in
            if hasInteraction {
                cancelAutoCollapse()
                cancelAttentionAutoCollapse()
                if !manager.quickReply.protectsPanel { manager.quickReply.dismiss() }
                if collapseAnimating {
                    let generation = collapseGeneration
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        guard manager.hasInteraction, generation == collapseGeneration else { return }
                        autoExpandForInteraction()
                    }
                } else {
                    autoExpandForInteraction()
                }
            } else {
                cancelAutoCollapse()
            }
        }
    }

    private func installHandoffHandler(on window: NotchWindow) {
        window.installHandoffPreparationHandler { [weak window] generation in
            guard let window else { return }
            prepareCollapsedForHandoff(window: window, generation: generation)
        }
    }

    private func prepareCollapsedForHandoff(window: NotchWindow, generation: UInt64) {
        guard window.handoffState.pendingPreparation == generation,
              preparedHandoffGeneration != generation else { return }
        preparedHandoffGeneration = generation
        handoffResizePending = false
        cancelAutoCollapse()
        cancelCollapseWatchdog()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            collapseGeneration += 1
            expandPending = false
            collapseAnimating = false
            interactionExpansionAfterHandoff = false
            measuredPanelHeight = nil
            reopenHint = nil
            showContent = false
            state = .collapsed
            lastCollapseAt = Date()
            isHovering = false
            clearHoverJellyState(animated: false)
            previousMouseY = NSEvent.mouseLocation.y
            jumpMouseLocation = nil
            handoffContentVisible = reduceMotion || window.inboundSwitchMotion != nil
            window.islandState = .collapsed
            Self.handleIslandStateChange(.collapsed, manager: manager)
            // 交接只复位展示，保留任务与审批草稿，并包含活动 ticker 的折叠高度。
            window.resizeToFitCollapse(contentWidth: pillWidth, contentHeight: collapsedOuterHeight)
        }
        DispatchQueue.main.async {
            guard preparedHandoffGeneration == generation else { return }
            let usesSlideMotion = window.inboundSwitchMotion != nil
            guard window.completeInboundHandoffPreparation(generation: generation) else {
                restoreHandoffContentAfterExplicitShow()
                return
            }
            let duration = IslandHandoffState.inboundContentDuration(
                reduceMotion: reduceMotion || usesSlideMotion
            )
            if duration == 0 {
                handoffContentVisible = true
            } else {
                withAnimation(.easeOut(duration: duration)) { handoffContentVisible = true }
            }
            resumeDeferredInteractionExpansion()
        }
    }

    private func resumeDeferredInteractionExpansion() {
        guard interactionExpansionAfterHandoff, notchWindow?.isSwitchingApps != true else { return }
        interactionExpansionAfterHandoff = false
        autoExpandForInteraction()
    }

    private func restoreHandoffContentAfterExplicitShow(didPresentWindow: Bool = false) {
        guard let window = notchWindow, window.handoffState.shouldRestoreContent(
            preparedGeneration: preparedHandoffGeneration, isWindowVisible: window.isVisible,
            didPresentWindow: didPresentWindow, hiddenByIslandSwitch: window.isHiddenByIslandSwitch
        ) else { return }
        handoffContentVisible = true
        resumeDeferredInteractionExpansion()
    }

    @ViewBuilder
    private var collapsedTickerView: some View {
        if resolvedTickerContentMode == .automatic {
            // 与其他动画共用时钟，避免收起态存在多路独立唤醒。
            SharedFrameClock(interval: CollapsedTickerContentMode.rotationInterval) { date in
                tickerMarquee(
                    text: Self.collapsedTickerText(
                        for: manager.latestMessagedVisibleSession,
                        mode: resolvedTickerContentMode,
                        now: date
                    )
                )
            }
        } else {
            tickerMarquee(
                text: Self.collapsedTickerText(
                    for: manager.latestMessagedVisibleSession,
                    mode: resolvedTickerContentMode
                )
            )
        }
    }

    private func tickerMarquee(text: String) -> some View {
        MarqueeText(
            text: text,
            font: .system(size: 10, weight: .medium),
            availableWidth: shapeWidth - 28,
            speed: tickerSpeed
        )
        .foregroundStyle(IslandStyle.tertiaryText(for: themeManager.resolvedScheme))
        .frame(width: shapeWidth, height: tickerLineHeight)
        .offset(y: collapsedShapeHeight - 8)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// 程序化展开时 `expandPending` 可能仍在上一段动画中，固定延迟会丢请求；小幅重试直到可以展开。
    private func requestAttentionExpansion(attempt: Int = 0) {
        NSLog("[XIsland] attention expand attempt=%d expanded=%d pending=%d collapsing=%d",
              attempt, isExpanded ? 1 : 0, expandPending ? 1 : 0, collapseAnimating ? 1 : 0)
        guard !isExpanded else { return }
        if expandPending || collapseAnimating {
            guard attempt < 12 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                self.requestAttentionExpansion(attempt: attempt + 1)
            }
            return
        }
        expand(to: .expanded)
    }

    /// 完成提醒的停留时间：默认 6 秒。到时若指针在面板上，把收起交回鼠标离开计时，
    /// 按设置里的「指针离开延迟」执行（可设为 0 秒立即收起），不再固定顺延。
    private func scheduleAttentionAutoCollapse(after seconds: TimeInterval = 6) {
        attentionCollapseWorkItem?.cancel()
        // 提醒计时期间禁用鼠标离开的短计时，否则面板展开后几秒就会被另一套倒计时收起。
        attentionHoldUntil = Date().addingTimeInterval(seconds + 0.5)
        let work = DispatchWorkItem { self.handleAttentionTimeout() }
        attentionCollapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func handleAttentionTimeout() {
        guard state != .collapsed, !manager.quickReply.protectsPanel, !manager.protectsInteraction else { return }
        // 展开/收起动画尚未结束时只重试判定，不重置保持窗口。
        if expandPending || collapseAnimating {
            let work = DispatchWorkItem { self.handleAttentionTimeout() }
            attentionCollapseWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
            return
        }
        if isHovering {
            // 指针仍在面板上：把收起交回鼠标离开计时，遵循设置里的延迟（含 0 秒）。
            attentionHoldUntil = nil
            return
        }
        guard notchWindow?.isInteractiveSwitchPreviewActive != true else { return }
        attentionHoldUntil = nil
        collapse()
    }

    private func cancelAttentionAutoCollapse() {
        attentionCollapseWorkItem?.cancel()
        attentionCollapseWorkItem = nil
        attentionHoldUntil = nil
    }

    private func expand(to newState: IslandState) {
        manager.freezeSessionOrder()
        manager.backfillRecaps()
        guard !expandPending, notchWindow?.isSwitchingApps != true else { return }
        EnergyGovernor.shared.notePanelExpanded(newState != .collapsed)
        notchWindow?.isCollapsedPreviewReady = false
        cancelAutoCollapse()
        collapseGeneration += 1
        let generation = collapseGeneration
        collapseAnimating = false
        // 世代已递增，残留的看门狗即使触发也会因世代不符而退出；显式取消更省一次调度。
        cancelCollapseWatchdog()
        expandPending = true
        clearHoverJellyState(animated: false)

        // 同步状态到窗口层
        if let window = notchWindow {
            window.islandState = newState
        }

        if !isExpanded {
            measuredPanelHeight = nil
            if newState == .expanded, let hint = reopenHint, hint.signature == reopenSignature() {
                measuredPanelHeight = hint.height
            }
            reopenHint = nil
        }
        let timing = transitionTiming
        let target = targetSize(for: newState)
        if newState != .collapsed {
            cachedExpandedShapeHeight = max(collapsedShapeHeight + 1, target.height)
        }
        IslandHapticEngine.fire(.panelExpand)
        onSizeChange?(target.width, target.height, true)
        let runExpansion = {
            guard generation == self.collapseGeneration else { return }
            self.handoffContentVisible = true
            if disableAnimations {
                self.isHovering = false
                self.state = newState
                self.showContent = true
            } else {
                withAnimation(expandSpring) {
                    self.isHovering = false
                    self.state = newState
                }
                withAnimation(contentFade.delay(timing.contentRevealDelay)) {
                    self.showContent = true
                }
            }
            self.expandPending = false
        }

        if timing.expandStartDelay == 0 {
            runExpansion()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + timing.expandStartDelay) {
                runExpansion()
            }
        }
    }

    private func collapse() {
        manager.unfreezeSessionOrder()
        cancelAttentionAutoCollapse()
        if notchWindow?.isInteractiveSwitchPreviewActive == true {
            notchWindow?.cancelIslandSwitchPreview()
            return
        }
        if state == .expanded, let height = measuredPanelHeight, let signature = reopenSignature() {
            reopenHint = (signature, height)
        } else {
            reopenHint = nil
        }
        manager.quickReply.dismiss()
        notchWindow?.isCollapsedPreviewReady = false
        EnergyGovernor.shared.notePanelExpanded(false)
        cancelAutoCollapse()
        collapseGeneration += 1
        let generation = collapseGeneration
        let timing = transitionTiming
        lastCollapseAt = Date()
        collapseAnimating = true
        clearHoverJellyState(animated: false)
        IslandHapticEngine.fire(.panelCollapse)
        if disableAnimations {
            showContent = false
            state = .collapsed
        } else {
            withAnimation(collapseSpring) {
                showContent = false
                state = .collapsed
            }
        }
        // Defer NSWindow frame sync to the next main runloop turn so we are not inside SwiftUI's
        // animation/layout commit (reduces AppKit exceptions in _reallySetFrame: during collapse).
        let finishCollapse = {
            guard generation == self.collapseGeneration, self.state == .collapsed else { return }
            let w = self.pillWidth
            let h = self.collapsedOuterHeight
            DispatchQueue.main.async {
                guard generation == self.collapseGeneration, self.state == .collapsed else { return }
                if let window = notchWindow {
                    window.resizeToFitCollapse(contentWidth: w, contentHeight: h)
                    window.islandState = self.state
                }
                self.collapseAnimating = false
                self.cancelCollapseWatchdog()
            }
        }

        if timing.collapseCompletionDelay == 0 {
            finishCollapse()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + timing.collapseCompletionDelay) {
                finishCollapse()
            }
        }

        // 兜底：正常收尾路径（`finishCollapse`）带 `state == .collapsed` 守卫，
        // 一旦该守卫不成立或回调因异常丢失（窗口重建、runloop 被占满），
        // `collapseAnimating` 会一直为真 —— 而 `reportSize()` 首行即 return，
        // 面板尺寸从此不再上报，表现为「卡住、无法交互」。
        scheduleCollapseWatchdog(generation: generation, normalCompletionDelay: timing.collapseCompletionDelay)
    }

    /// 安排收起看门狗。
    ///
    /// 超时 = 正常收尾时刻 + 弹簧收敛时长。前者是 `finishCollapse` 应当执行的时刻，
    /// 后者给出「弹簧肯定已停」的余量；两者都由参数推导，因此调整动效强度时兜底时机自动跟随。
    private func scheduleCollapseWatchdog(generation: Int, normalCompletionDelay: TimeInterval) {
        cancelCollapseWatchdog()
        let timeout = normalCompletionDelay
            + IslandMotionTokens.settleDuration(for: resolvedAnimationIntensity)
        let workItem = DispatchWorkItem { [self] in
            // 仅当本次收起仍是当前世代、且确实卡在动画中时才介入。
            guard Self.shouldWatchdogForceSettle(
                watchdogGeneration: generation,
                currentGeneration: collapseGeneration,
                collapseAnimating: collapseAnimating
            ) else { return }
            collapseWatchdogWorkItem = nil
            let w = pillWidth
            let h = collapsedOuterHeight
            if let window = notchWindow {
                window.resizeToFitCollapse(contentWidth: w, contentHeight: h)
                window.islandState = state
            }
            collapseAnimating = false
        }
        collapseWatchdogWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: workItem)
    }

    private func cancelCollapseWatchdog() {
        collapseWatchdogWorkItem?.cancel()
        collapseWatchdogWorkItem = nil
    }

    private func reportSize() {
        updateLinkedPreviewReadiness()
        guard !collapseAnimating, notchWindow?.handoffState.pendingPreparation == nil else { return }
        if notchWindow?.isHandoffLayoutLocked == true {
            handoffResizePending = true
            return
        }
        if state == .collapsed, let window = notchWindow {
            window.resizeToFitCollapse(contentWidth: pillWidth, contentHeight: collapsedOuterHeight)
            return
        }
        onSizeChange?(contentWidth, contentHeight, true)
    }

    private func flushHandoffWindowResize() {
        guard handoffResizePending, !collapseAnimating, notchWindow?.isHandoffLayoutLocked != true,
              notchWindow?.handoffState.pendingPreparation == nil else { return }
        handoffResizePending = false
        reportSize()
    }

    private func targetSize(for state: IslandState) -> (width: CGFloat, height: CGFloat) {
        IslandSizeCalculator.targetSize(
            for: state, visibleSessionCount: measuredPanelHeight == nil ? manager.filteredSessions.count : manager.sessions.count,
            panelWidth: panelWidth, panelMaxHeight: panelMaxHeight, activityLogExpanded: activityLogExpanded,
            showsReply: manager.quickReply.selected != nil, measuredHeight: measuredPanelHeight
        )
    }

    /// Spans slightly past the camera housing; kept compact (competitor-style bar).
    private static let collapsedPillWidthNotched: CGFloat = 276
    /// Bottom-only rounding when docked under the notch (top edge flush with screen).
    private var pillWidth: CGFloat { IslandSizeCalculator.pillWidth }

    @ViewBuilder
    private var expandedContent: some View {
        VStack(spacing: 0) {
            expandedHeader

            switch state {
            case .expanded, .permission, .question, .planReview:
                // Agent Flow 区域仅在普通展开态显示，避免与 question/permission/planReview 内联卡片冲突
                if case .expanded = state, manager.quickReply.selected == nil {
                    AgentFlowRegion(
                        projects: agentFlowProjects,
                        onJump: {
                            // 跳转后保持面板打开——鼠标仍在面板上，auto-collapse 会在鼠标移出时自然触发
                        }
                    )
                }

                // 待处理任务（question/permission/planReview）已在 SessionListView 顶部内联显示
                SessionListView(onJump: {
                    // 跳转后保持面板打开——鼠标仍在面板上，auto-collapse 会在鼠标移出时自然触发
                })

                if let session = manager.quickReply.selected {
                    QuickReplyComposer(session: session, onDelivered: collapse)
                        .id(manager.quickReply.presentation)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                } else if activityLogExpanded {
                    activityLogContent
                }

            case .collapsed:
                EmptyView()
            }

            if case .expanded = state, manager.quickReply.selected == nil, !quotaTracker.quotas.isEmpty {
                quotaPills
            }
        }
        .padding(.bottom, IslandSizeCalculator.expandedPanelBottomInset)
        .simultaneousGesture(DragGesture(minimumDistance: 1).onChanged { _ in
            markExpandedInteraction(throttled: true)
        })
    }

    /// Agent Flow 项目聚合：以工作目录分组，识别阻塞并按优先级排序。
    /// 仅消费 `AgentFlowAggregator` 数据接口，不在 View 内重复业务判定。
    private var agentFlowProjects: [AgentFlowProject] {
        AgentFlowAggregator.group(sessions: manager.sessions)
    }

    private var quotaPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(quotaTracker.quotas, id: \.provider) { quota in
                    if let (label, value, color) = quotaDisplayInfo(for: quota) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(color)
                                .frame(width: 5, height: 5)
                            Text(label)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(IslandStyle.secondaryText)
                            Text(value)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(color)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(color.opacity(0.12))
                        )
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 8)
    }

    /// Returns (providerLabel, valueText, accentColor) for a quota entry.
    private func quotaDisplayInfo(for quota: QuotaInfo) -> (String, String, Color)? {
        let label: String
        let color: Color
        switch quota.provider {
        case "Anthropic":
            label = "Claude"
            color = Color(red: 0.85, green: 0.45, blue: 0.25)
        case "OpenAI":
            label = "Codex"
            color = Color(red: 0.2, green: 0.8, blue: 0.4)
        case "Kimi":
            label = "Kimi"
            color = Color(red: 0.95, green: 0.35, blue: 0.45)
        case "DeepSeek":
            label = "DeepSeek"
            color = Color(red: 0.25, green: 0.75, blue: 0.55)
        case "GLM":
            label = "GLM"
            color = Color(red: 0.25, green: 0.45, blue: 0.95)
        default:
            return nil
        }
        if let remaining = quota.tokensRemaining {
            return (label, L10n.quotaTokensRemaining(formatTokens(remaining)), color)
        }
        if let used = quota.tokensUsed {
            return (label, L10n.quotaTokensUsed(formatTokens(used)), color)
        }
        if let balance = quota.balanceText { return (label, balance, color) }
        if let available = quota.apiAvailable {
            let status = available ? L10n.quotaAPIAvailable : L10n.quotaAPIUnavailable
            return (label, "\(status) · \(L10n.quotaUnknown)", color)
        }
        return (label, L10n.quotaUnknown, color.opacity(0.7))
    }

    private func formatTokens(_ count: Int) -> String {
        if count < 1000 { return "\(count)" }
        if count < 1_000_000 { return String(format: "%.1fK", Double(count) / 1000) }
        return String(format: "%.2fM", Double(count) / 1_000_000)
    }

    private var expandedHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
            Button {
                markExpandedInteraction()
                audio.isMuted.toggle()
            } label: {
                    Image(systemName: audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(audio.isMuted
                            ? IslandStyle.tertiaryText(for: themeManager.resolvedScheme)
                            : IslandStyle.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(audio.isMuted ? L10n.unmute : L10n.soundMute)

            Button {
                markExpandedInteraction()
                taskAttentionEnabled.toggle()
            } label: {
                Image(systemName: taskAttentionEnabled ? "bell.badge.fill" : "bell.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(taskAttentionEnabled ? Color.orange : IslandStyle.secondaryText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.taskAttention)
            .accessibilityValue(taskAttentionEnabled ? L10n.taskAttentionOn : L10n.taskAttentionOff)
            .accessibilityIdentifier("island.taskAttentionToggle")
            .help(L10n.taskAttentionDescription)

            Button {
                markExpandedInteraction()
                openSettingsWindow()
            } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(IslandStyle.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.prefsEllipsis)
            }

            Spacer()

            Group {
                if let session = interactionSession {
                    Text(session.displayTitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(IslandStyle.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("\(manager.trulyActiveSessions.count)\(L10n.activeSessions)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(IslandStyle.tertiaryText(for: themeManager.resolvedScheme))
                }
            }

            // 专用状态（permission / question / planReview）下进入 Agent Flow 总览的入口。
            // 仅在存在阻塞项目时显示——避免无阻塞时占用工具栏空间。
            // 点击后切到 .expanded 总览：当前待处理卡片仍由 SessionListView.pendingSessions 内联渲染。
            if Self.shouldShowAgentFlowEntry(
                state: state,
                hasAnyBlocker: AgentFlowRegion.hasAnyBlocker(agentFlowProjects)
            ) {
                Button {
                    markExpandedInteraction()
                    expand(to: .expanded)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "circle.hexagonpath")
                            .font(.system(size: 9, weight: .bold))
                        Text(L10n.agentFlowViewEntry)
                            .font(.system(size: 9, weight: .medium))
                    }
                    .foregroundStyle(IslandStyle.primaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(IslandStyle.insetFill(for: themeManager.resolvedScheme))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.agentFlowViewEntry)
                .accessibilityIdentifier(TestAccessibility.agentFlowViewEntryButton)
            }

            Button {
                markExpandedInteraction()
                collapse()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(IslandStyle.tertiaryText(for: themeManager.resolvedScheme))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.collapsePanel)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var interactionSession: AgentSession? {
        switch state {
        case .permission(let id), .question(let id), .planReview(let id):
            return manager.sessions.first(where: { $0.id == id })
        case .collapsed, .expanded:
            return nil
        }
    }

    private func openSettingsWindow() {
        AppDelegate.shared?.openPreferences()
    }

    private func isAgentTerminalFocused() -> Bool {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return false }
        let terminalBundleIds = [
            "com.googlecode.iterm2", "com.apple.Terminal",
            "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
            "net.kovidgoyal.kitty",
            "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92",
            "com.codeium.windsurf", "com.trae.app", "cn.trae.app", "cn.trae.solo.app"
        ]
        return terminalBundleIds.contains(frontApp.bundleIdentifier ?? "")
    }

    private func autoExpandForInteraction() {
        switch IslandExpansionRouter.decide(.autoInteraction, expansionContext) {
        case .deferUntilHandoff:
            interactionExpansionAfterHandoff = true
        case .ignore:
            return
        case .expand(let target):
            guard target == .expanded else {
                expand(to: target)
                return
            }
            // 未展开时先展开总览，0.18s 后再校正到专用面板（保留原时序）。
            expand(to: .expanded)
            let generation = collapseGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                guard generation == collapseGeneration,
                      let currentTarget = Self.initialAutoExpandedState(for: manager) else { return }
                expand(to: currentTarget)
            }
        }
    }

    private func cancelAutoCollapse() {
        guard autoCollapseCountdown.pointerExitedAt != nil else { return }
        autoCollapseCountdown.reset()
    }

    private func markExpandedInteraction(throttled: Bool = false) {
        guard isExpanded else { return }
        // 用户开始操作后由鼠标离开计时接管，提醒保持窗口立即失效。
        attentionHoldUntil = nil

        let now = Date()
        if throttled, now.timeIntervalSince(lastExpandedInteractionMarkAt) < 0.4 {
            return
        }
        lastExpandedInteractionMarkAt = now
        cancelAutoCollapse()
    }

    private func shouldAutoCollapse(isPointerInside: Bool, now: Date) -> Bool {
        // 提醒刚展开时由 attention 计时负责收起，这里不参与，避免两套倒计时互相打断。
        if let until = attentionHoldUntil {
            if now < until { return false }
            attentionHoldUntil = nil
        }
        let delay = ExpandedAutoCollapsePolicy.delay(
            state: state,
            protectsInteraction: manager.protectsInteraction || manager.quickReply.protectsPanel || expandPending || collapseAnimating,
            isEnabled: autoCollapseEnabled,
            configuredDelay: pointerExitCollapseDelay
        )
        var countdown = autoCollapseCountdown
        let shouldCollapse = countdown.update(isPointerInside: isPointerInside, delay: delay, now: now)
        if countdown != autoCollapseCountdown {
            autoCollapseCountdown = countdown
        }
        return shouldCollapse
    }

    static func hoverHitFrame(windowFrame: CGRect, screenFrame: CGRect?) -> CGRect {
        var hitFrame = windowFrame
        // 实际窗口已包含面板与药丸；屏幕顶端也须可命中，不能用不含菜单栏的 visibleFrame 裁剪。
        if let screenFrame {
            hitFrame.size.height += max(0, screenFrame.maxY - hitFrame.maxY) + 1
        }
        return hitFrame
    }

    private func startHoverPolling() {
        cancelAutoCollapse()
        isHoverPollingActive = true
        previousMouseY = NSEvent.mouseLocation.y
        pollMousePosition()
    }

    private func stopHoverPolling() {
        cancelAutoCollapse()
        isHoverPollingActive = false
        hoverPolling.stop()
        clearHoverJellyState(animated: false)
        isHovering = false
    }

    private func pollMousePosition() {
        updateTaskAttentionPresentation()
        guard isHoverPollingActive else { return }
        if notchWindow?.isInteractiveSwitchPreviewActive == true {
            cancelAutoCollapse()
            return
        }
        guard let window = notchWindow,
              HoverPollingPolicy.canSample(
                windowVisible: window.isVisible,
                windowOccluded: !window.occlusionState.contains(.visible),
                applicationHidden: NSApp.isHidden,
                hiddenByIslandSwitch: window.isHiddenByIslandSwitch
              ) else {
            notchWindow?.cancelIslandSwitchPreview(animated: false)
            cancelAutoCollapse()
            hoverPolling.stop()
            clearHoverJellyState(animated: false)
            isHovering = false
            previousMouseLocation = nil
            lastMouseMovementAt = .distantPast
            return
        }
        guard !window.isDragging else {
            cancelAutoCollapse()
            hoverPolling.update(cadence: .idle) { pollMousePosition() }
            return
        }

        let obscured = window.isObscuredByPhysicalNotch()
        if obscured != islandObscuredByNotch {
            islandObscuredByNotch = obscured
            reportSize()
        }

        let mouse = NSEvent.mouseLocation
        if let previousMouseLocation {
            if mouse != previousMouseLocation { lastMouseMovementAt = Date() }
        } else {
            previousMouseY = mouse.y
        }
        previousMouseLocation = mouse
        let hitFrame = Self.hoverHitFrame(windowFrame: window.frame, screenFrame: window.screen?.frame)
        let cadence = HoverPollingPolicy.cadence(
            isVisible: true,
            isDragging: false,
            pointerLocation: mouse,
            hoverFrame: hitFrame,
            allowsContinuousMotion: !reduceMotion,
            recentPointerMovement: Date().timeIntervalSince(lastMouseMovementAt) < 0.25
        )
        hoverPolling.update(cadence: cadence) { pollMousePosition() }
        let physicallyInside = hitFrame.contains(mouse)
        let handoffSuppressed = window.observeHandoffPointer(isInside: physicallyInside)
        let switching = window.isSwitchingApps || window.swipeRecognizer.consumesHorizontalScroll
        var inside = physicallyInside

        // collapse 动画期间（state 已是 collapsed 但 window.frame 尚未缩回），
        // 强制 inside = false，确保 isHovering 能被及时清除，避免 0.75s 状态不一致。
        if collapseAnimating { inside = false }

        if !handoffSuppressed, !switching, shouldAutoCollapse(isPointerInside: inside, now: Date()) {
            collapse()
            return
        }

        if Self.shouldTriggerHoverJelly(
            isPointerInside: inside,
            isExpanded: isExpanded,
            collapseAnimating: collapseAnimating,
            previousMouseY: previousMouseY,
            currentMouseY: mouse.y,
            isHandoffSuppressed: handoffSuppressed,
            isSwitchingApps: switching
        ) {
            if !isHoveringPill, !reduceMotion {
                isHoveringPill = true
                jellySettled = false
                jellyGeneration += 1
                let generation = jellyGeneration
                withAnimation(IslandMotionTokens.hoverJellyPop) {
                    jellyTrigger = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
                    guard generation == self.jellyGeneration else { return }
                    withAnimation(IslandMotionTokens.hoverJellySettle) {
                        self.jellySettled = true
                    }
                }
            }
        } else if !inside || isExpanded || collapseAnimating || handoffSuppressed || switching {
            clearHoverJellyState()
        }

        previousMouseY = mouse.y

        if reduceMotion || handoffSuppressed || switching {
            if magneticOffset != .zero { magneticOffset = .zero }
        } else {
            let targetMagneticOffset = Self.magneticOffset(
                mouseLocation: mouse,
                windowFrame: window.frame,
                collapsedShapeHeight: collapsedShapeHeight,
                isExpanded: isExpanded,
                collapseAnimating: collapseAnimating,
                isHandoffSuppressed: handoffSuppressed,
                isSwitchingApps: switching
            )
            if abs(targetMagneticOffset.width - magneticOffset.width) > 0.5 {
                withAnimation(IslandMotionTokens.magneticFollow) {
                    magneticOffset = targetMagneticOffset
                }
            } else if targetMagneticOffset == .zero && magneticOffset != .zero {
                withAnimation(IslandMotionTokens.magneticRelease) {
                    magneticOffset = .zero
                }
            }
        }

        if Self.shouldAllowHoverExpansion(
            isPointerInside: inside, isExpanded: isExpanded, collapseAnimating: collapseAnimating,
            isHandoffSuppressed: handoffSuppressed, isSwitchingApps: switching
        ) {
            guard Date().timeIntervalSince(lastCollapseAt) > 0.65 else { return }
            if let savedPos = jumpMouseLocation {
                let dx = mouse.x - savedPos.x
                let dy = mouse.y - savedPos.y
                if dx * dx + dy * dy < 9 { return }
                jumpMouseLocation = nil
            }
            if !manager.visibleSessions.isEmpty {
                // 决策交给路由：悬停会被"已展开""开关关闭""终端聚焦抑制"三者之一拦住。
                // 其中"已展开"在收敛前没有判断，导致鼠标在岛内移动会把审批面板切回总览。
                if case .expand(let target) = IslandExpansionRouter.decide(.hover, expansionContext) {
                    expand(to: target)
                }
            } else if !isHovering {
                // 指针进入后由用户接管，提醒保持窗口立即失效，离开时按设置里的延迟收起。
                attentionHoldUntil = nil
                if disableAnimations {
                    isHovering = true
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) { isHovering = true }
                }
            }
        } else if !inside && isHovering && !isExpanded {
            if disableAnimations {
                isHovering = false
            } else {
                withAnimation(.easeInOut(duration: 0.2)) { isHovering = false }
            }
        }
    }

    private func clearHoverJellyState(animated: Bool = true) {
        guard isHoveringPill || jellyTrigger || jellySettled || magneticOffset != .zero else { return }

        isHoveringPill = false
        jellyGeneration += 1

        if !animated || disableAnimations {
            jellyTrigger = false
            jellySettled = false
            magneticOffset = .zero
            return
        }

        withAnimation(.easeOut(duration: 0.2)) {
            jellyTrigger = false
            jellySettled = false
            magneticOffset = .zero
        }
    }

    private var sortedActivityEvents: [(session: AgentSession, event: ToolEvent)] {
        manager.recentActivityEvents
    }

    private var activityLogContent: some View {
        let allEvents = sortedActivityEvents.prefix(30)
        let taskStatuses = manager.sessions.reduce(into: [UUID: String]()) { states, session in
            states.merge(session.kimiCodeApprovalObservation?.backgroundTaskStatuses(sessionID: session.id) ?? [:]) { _, new in new }
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 10))
                        .foregroundStyle(IslandStyle.secondaryText)
                    Text(L10n.activityLog)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(IslandStyle.primaryText)
                }
                Spacer()
                Text("⌘O")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(IslandStyle.tertiaryText(for: themeManager.resolvedScheme))
            }

            if allEvents.isEmpty {
                Text(L10n.noActivity)
                    .font(.system(size: 11))
                    .foregroundStyle(IslandStyle.tertiaryText(for: themeManager.resolvedScheme))
                    .padding(.top, 4)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(allEvents), id: \.event.id) { item in
                            let failed = item.event.hasFailedOutcome || KimiCodeApprovalObservation.isFailedBackgroundTask(taskStatuses[item.event.id])
                            let uncertain = item.event.completionUnconfirmed || item.event.hasUnknownOutcome
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(item.session.agentType.color.opacity(0.6))
                                    .frame(width: 4, height: 4)
                                Image(systemName: failed ? "xmark.circle.fill" : item.event.wasCancelled ? "minus.circle" : uncertain ? "questionmark.circle" : item.event.isComplete ? "checkmark.circle.fill" : "circle.dashed")
                                    .font(.system(size: 8))
                                    .foregroundStyle(failed ? .red.opacity(0.7) : item.event.wasCancelled || uncertain ? .orange.opacity(0.7) : item.event.isComplete ? .green.opacity(0.5) : IslandStyle.tertiaryText(for: themeManager.resolvedScheme))
                                    .modifier(ToolCompletionSymbolEffect(
                                        isComplete: item.event.isComplete && !failed && !item.event.wasCancelled && !uncertain,
                                        isFailed: failed,
                                        reduceMotion: reduceMotion,
                                        isEnabled: symbolEffectsEnabled
                                    ))
                                Text(item.session.agentType.shortName)
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(item.session.agentType.color.opacity(0.7))
                                Text(item.event.displayName)
                                    .font(.system(size: 9))
                                    .foregroundStyle(IslandStyle.secondaryText)
                                Text(item.event.summary)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(IslandStyle.tertiaryText(for: themeManager.resolvedScheme))
                                    .lineLimit(1)
                                Spacer()
                                Text(item.event.timestamp, style: .time)
                                    .font(.system(size: 8, design: .monospaced))
                                    .foregroundStyle(IslandStyle.tertiaryText(for: themeManager.resolvedScheme))
                            }
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(
                                failed ? Color.red.opacity(0.08) : item.event.isComplete
                                    ? Color.accentColor.opacity(0.15)
                                    : Color.clear
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .modifier(ToolCompletionEffect(
                                isComplete: item.event.isComplete && !failed,
                                reduceMotion: reduceMotion
                            ))
                            .modifier(ActivityLogGlowTrail(
                                isActive: item.event.isRunning,
                                reduceMotion: reduceMotion
                            ))
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 100)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(IslandStyle.insetFill(for: themeManager.resolvedScheme))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func toggleActivityLog() {
        activityLogExpanded.toggle()
        reportSize()
    }
}
