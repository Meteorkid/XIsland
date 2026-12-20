import AppKit
import SwiftUI
import UserNotifications

/// 设置页「权限」面板：集中展示每项系统权限的当前状态与授权入口，
/// 避免用户到功能触发时才发现没授权。
struct PermissionsSection: View {
    @State private var accessibility: AccessibilityGrant = .notGranted
    @State private var notificationsGranted = false
    @State private var notificationsKnown = false
    @State private var resetNotice: String?
    @State private var confirmManualReset = false

    private var runningPath: String { Bundle.main.bundlePath }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(
                title: L10n.permissionAccessibility,
                detail: accessibility == .lost
                    ? String(format: L10n.permissionAccessibilityLost, runningPath)
                    : String(format: L10n.permissionAccessibilityDetailPath, runningPath),
                state: accessibility == .granted ? .granted : .missing,
                open: {
                    if AccessibilityGrant.read() == .granted {
                        SystemPrivacySettings.openAccessibility()
                    } else {
                        AccessibilityDragHelper.shared.present()
                    }
                },
                reveal: { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) },
                openTitle: accessibility == .granted ? L10n.permissionOpenSettings : L10n.permissionOpenAndFloat
            )
            divider
            row(
                title: L10n.permissionAutomation,
                detail: L10n.permissionAutomationDetail,
                state: .onDemand,
                open: { SystemPrivacySettings.openAutomation() },
                reveal: nil
            )
            divider
            row(
                title: L10n.permissionNotifications,
                detail: L10n.permissionNotificationsDetail,
                state: notificationsKnown ? (notificationsGranted ? .granted : .missing) : .onDemand,
                open: { SystemPrivacySettings.openNotifications() },
                reveal: nil
            )
            divider
            HStack {
                Text(resetNotice ?? L10n.permissionHint)
                    .font(.system(size: 10))
                    .foregroundStyle(resetNotice == nil ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.permissionRelaunch) { AppRelauncher.relaunch() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                if accessibility == .lost {
                    Button(L10n.permissionResetAccessibility) { confirmManualReset = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Button(L10n.permissionRefresh) { refresh() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.cyan)
            }
            .padding(.top, 8)
        }
        .alert(L10n.permissionResetAccessibility, isPresented: $confirmManualReset) {
            Button(L10n.permissionCancel, role: .cancel) {}
            Button(L10n.permissionResetAccessibility, role: .destructive) { resetAccessibility() }
        } message: {
            Text(L10n.permissionConfirmManualReset)
        }
        .task { refresh() }
        // 从系统设置切回来时立即重新检测：授权生效不需要重启应用。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        // 停在权限页时低频轮询，授权列表里勾选后一两秒内即可看到状态变化。
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            refresh()
        }
    }

    private enum PermissionState {
        case granted, missing, onDemand
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 0.5)
            .padding(.vertical, 8)
    }

    private func row(title: String, detail: String, state: PermissionState,
                     open: @escaping () -> Void, reveal: (() -> Void)?,
                     openTitle: String = L10n.permissionOpenSettings) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                    Text(label(for: state))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(color(for: state))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(color(for: state).opacity(0.12))
                        .clipShape(Capsule())
                }
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                Button(openTitle, action: open)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.cyan)
                if let reveal {
                    Button(L10n.permissionRevealApp, action: reveal)
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func label(for state: PermissionState) -> String {
        switch state {
        case .granted: return L10n.permissionGranted
        case .missing: return L10n.permissionMissing
        case .onDemand: return L10n.permissionOnDemand
        }
    }

    private func color(for state: PermissionState) -> Color {
        switch state {
        case .granted: return .green
        case .missing: return .orange
        case .onDemand: return .secondary
        }
    }

    private func refresh() {
        accessibility = AccessibilityGrant.read()
        if accessibility == .granted {
            resetNotice = nil
            confirmManualReset = false
        }
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            await MainActor.run {
                notificationsKnown = settings.authorizationStatus != .notDetermined
                notificationsGranted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            }
        }
    }

    /// 只允许用户在权限页明确确认。确认期间如果已重新获准，不得清除新授权。
    private func resetAccessibility() {
        guard !AppPreferences.isIsolated, let identifier = Bundle.main.bundleIdentifier,
              AccessibilityGrant.read() == .lost else {
            refresh()
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", identifier]
        do {
            try process.run()
            process.waitUntilExit()
            resetNotice = process.terminationStatus == 0 ? L10n.permissionResetDone : L10n.permissionResetFailed
        } catch {
            resetNotice = error.localizedDescription
        }
        refresh()
    }
}
