import SwiftUI

/// 统一灵动岛高度/宽度计算，消除 NotchContentView 中的重复逻辑。
enum IslandSizeCalculator {
    static let expandedPanelHeaderHeight: CGFloat = 48
    static let expandedPanelBottomInset: CGFloat = 16
    /// 交互卡片包含请求说明与操作按钮，不能按一行普通会话估算高度。
    static let interactionContentMinimumHeight: CGFloat = 320
    /// 仅用于首帧预估及保留审批操作空间，正常排版读取输入区的固有高度。
    static let replyHeight: CGFloat = 140
    private static let activityLogHeight: CGFloat = 140
    static let defaultCollapsedShapeHeight: CGFloat = 38.77
    static let collapsedPillWidthNotched: CGFloat = 276
    /// 收起状态默认宽度（未被刘海遮挡时）
    static let defaultCollapsedPillWidth: CGFloat = 261.34

    /// 读取用户设置的收起高度；未设置（0）时返回默认值
    static var collapsedShapeHeight: CGFloat {
        let saved = AppPreferences.defaults.double(forKey: "islandHeight")
        return saved > 0 ? CGFloat(saved) : defaultCollapsedShapeHeight
    }

    /// 读取用户设置的收起宽度；未设置（0）时返回默认值
    static var collapsedPillWidth: CGFloat {
        let saved = AppPreferences.defaults.double(forKey: "islandWidth")
        return saved > 0 ? CGFloat(saved) : defaultCollapsedPillWidth
    }

    // MARK: - Collapsed

    /// 始终使用用户设置的宽度（参考 xnook），未设置时回落到默认值。
    /// 曾接收 islandObscuredByNotch / visibleSessionCount 两个参数，但函数体从不读它们，
    /// 调用方却还在为此计算会话数——形参已删除，免得读代码的人以为宽度随这些因素变化。
    static var pillWidth: CGFloat { collapsedPillWidth }

    // MARK: - Expanded

    static func expandedWidth(for state: IslandState, panelWidth: CGFloat) -> CGFloat {
        switch state {
        case .collapsed: return 0
        case .expanded, .permission, .question, .planReview: return panelWidth
        }
    }

    /// SwiftUI 排版和窗口预展开共用上下限。回复框占用列表预算，活动日志沿用独立的空间。
    static func expandedHeightRange(for state: IslandState, panelMaxHeight: CGFloat,
                                    activityLogExpanded: Bool, showsReply: Bool) -> ClosedRange<CGFloat> {
        guard state != .collapsed else { return 0...0 }
        let limit = max(0, panelMaxHeight)
        let chrome = expandedPanelHeaderHeight + expandedPanelBottomInset
        let interaction = state == .expanded ? 0 : interactionContentMinimumHeight
        let minimum = min(limit, interaction + (showsReply ? replyHeight : 0))
        let log = activityLogExpanded && !showsReply ? activityLogHeight : 0
        return (chrome + minimum + log)...(chrome + limit + log)
    }

    static func expandedHeight(
        for state: IslandState,
        visibleSessionCount: Int,
        panelMaxHeight: CGFloat,
        activityLogExpanded: Bool = false,
        perSessionHeight: CGFloat = 80,
        showsReply: Bool = false,
        measuredHeight: CGFloat? = nil
    ) -> CGFloat {
        guard state != .collapsed else { return 0 }
        let range = expandedHeightRange(for: state, panelMaxHeight: panelMaxHeight,
                                        activityLogExpanded: activityLogExpanded, showsReply: showsReply)
        if let measuredHeight, measuredHeight.isFinite, measuredHeight > 0 {
            return min(range.upperBound, max(range.lowerBound, measuredHeight.rounded(.up)))
        }
        // NSPanel 先于 SwiftUI 展开，只有第一帧尚未测得内容时才需要估算。
        let estimate = CGFloat(visibleSessionCount) * perSessionHeight + 30
        let footer = showsReply ? replyHeight : (activityLogExpanded ? activityLogHeight : 0)
        let initial = expandedPanelHeaderHeight + estimate + footer + expandedPanelBottomInset
        return min(range.upperBound, max(range.lowerBound, initial))
    }

    // MARK: - Target size (for window resize before state updates)

    static func targetSize(
        for state: IslandState,
        visibleSessionCount: Int,
        panelWidth: CGFloat,
        panelMaxHeight: CGFloat,
        activityLogExpanded: Bool = false,
        perSessionHeight: CGFloat = 80,
        showsReply: Bool = false,
        measuredHeight: CGFloat? = nil
    ) -> (width: CGFloat, height: CGFloat) {
        switch state {
        case .collapsed:
            return (pillWidth, collapsedShapeHeight)
        case .expanded, .permission, .question, .planReview:
            return (panelWidth, expandedHeight(
                for: state,
                visibleSessionCount: visibleSessionCount,
                panelMaxHeight: panelMaxHeight,
                activityLogExpanded: activityLogExpanded,
                perSessionHeight: perSessionHeight, showsReply: showsReply, measuredHeight: measuredHeight
            ))
        }
    }

    /// Expanded panel shape height for `.expanded` state, used for caching before state change.
    static func expandedPanelShapeHeight(visibleSessionCount: Int, panelMaxHeight: CGFloat) -> CGFloat {
        expandedHeight(for: .expanded, visibleSessionCount: visibleSessionCount, panelMaxHeight: panelMaxHeight)
    }
}
