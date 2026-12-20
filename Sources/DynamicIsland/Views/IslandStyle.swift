import SwiftUI

/// Visual chrome aligned with the physical notch / camera housing strip.
/// Text colors use SwiftUI semantic colors (.primary/.secondary) which
/// automatically adapt when NSApp.appearance is set by ThemeManager.
/// Background/decoration colors are custom per-scheme.
enum IslandStyle {

    // MARK: - Text colors (auto-adapt via NSApp.appearance)

    /// Primary text — full contrast heading / label.
    /// Resolves to white in dark mode, black in light mode.
    static var primaryText: Color { .primary }

    /// Secondary text — body / description.
    /// Resolves to gray-white in dark mode, gray-black in light mode.
    static var secondaryText: Color { .secondary }

    /// Tertiary text — timestamps, meta, hints.
    /// Needs explicit scheme because SwiftUI has no tertiary semantic color.
    static func tertiaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.48) : .black.opacity(0.48)
    }

    // MARK: - Background / decoration (per-scheme)

    /// Capsule + expanded panel background.
    static func surface(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .black : Color(white: 0.96)
    }

    /// Session cards — subtle lift on background.
    static func cardRest(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.055) : Color(white: 0.995)
    }

    static func cardHover(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.095) : Color(white: 0.945)
    }

    /// Card stroke — subtle hairline per scheme.
    static func cardStrokeColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : .black
    }

    static func cardStrokeRest(for scheme: ColorScheme) -> CGFloat {
        scheme == .dark ? 0.09 : 0.08
    }

    static func cardStrokeHover(for scheme: ColorScheme) -> CGFloat {
        scheme == .dark ? 0.16 : 0.15
    }

    /// Nested rows (permission copy, question options, jump chip).
    static func insetFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.055) : .black.opacity(0.045)
    }

    /// Code / diff / markdown wells.
    static func codeWell(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.04) : .black.opacity(0.035)
    }

    /// Recap / summary inset container — neutral surface without colored glow.
    static func recapWell(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.045) : .black.opacity(0.032)
    }

    static func recapStroke(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.07) : .black.opacity(0.06)
    }

    /// Divider / separator.
    static func divider(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : .black
    }

    static func dividerOpacity(for scheme: ColorScheme) -> CGFloat {
        scheme == .dark ? 0.07 : 0.07
    }

    /// Capsule stroke color and opacity.
    static func strokeColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : .black
    }

    static func strokeOpacity(for scheme: ColorScheme) -> CGFloat {
        scheme == .dark ? 0.14 : 0.12
    }

    /// 使用内描边保持轮廓，避免外投影在紧贴胶囊的透明窗口边界被截断。
    static func shell(_ style: IslandSwitchBackgroundStyle, for scheme: ColorScheme) -> some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: style.topRadius,
            bottomLeadingRadius: style.bottomRadius,
            bottomTrailingRadius: style.bottomRadius,
            topTrailingRadius: style.topRadius,
            style: .continuous
        )
        return shape.fill(surface(for: scheme))
            .overlay {
                shape.strokeBorder(strokeColor(for: scheme).opacity(style.strokeOpacity), lineWidth: 0.5)
            }
    }

    /// Accent color — calm macOS blue instead of harsh neon cyan.
    static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.44, green: 0.72, blue: 1.0)
            : Color(red: 0.0, green: 0.44, blue: 0.88)
    }

    static func accentFill(for scheme: ColorScheme) -> Color {
        accent(for: scheme).opacity(scheme == .dark ? 0.14 : 0.10)
    }

    static func accentStroke(for scheme: ColorScheme) -> Color {
        accent(for: scheme).opacity(scheme == .dark ? 0.24 : 0.18)
    }

    // MARK: - Backward-compatible static properties (dark defaults)

    static var surface: Color { surface(for: .dark) }
    static var cardRest: Color { cardRest(for: .dark) }
    static var cardHover: Color { cardHover(for: .dark) }
    static var insetFill: Color { insetFill(for: .dark) }
    static var codeWell: Color { codeWell(for: .dark) }
}
