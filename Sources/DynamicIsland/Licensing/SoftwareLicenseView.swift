import AppKit
import MeteorLicenseCore
import SwiftUI

struct SoftwareLicenseView: View {
    @Environment(\.softwareLicenseController) private var controller
    @State private var code = ""
    @State private var confirmsDeactivation = false
    @State private var isRebinding = false

    private var isChinese: Bool { L10n.isChinese }
    private var locale: String { isChinese ? "zh" : "en" }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(isChinese ? "XIsland 软件授权" : "XIsland Software License")
                .font(.title2.bold())
            if controller?.presentationMode == .setup || controller?.presentationMode == .trial {
                Text(isChinese
                     ? "完整试用 7 天。官方构建 ¥12.9 买断永久激活，每份授权最多同时使用 3 台设备，可解绑换机。"
                     : "Try all features for 7 days. The official build is a ¥12.9 one-time purchase (lifetime) for up to 3 devices; deactivate to move to another device.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let controller {
                VStack(alignment: .leading, spacing: 8) {
                    Label(statusTitle(controller), systemImage: controller.allowsAccess ? "checkmark.shield.fill" : "lock.shield")
                        .font(.headline)
                    if controller.presentationMode == .recovering {
                        Text(isChinese ? "正在后台自动验证，恢复后会继续运行。本地数据已保留。"
                             : "Verification will retry automatically. Features resume when access is restored. Your local data is retained.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if case .active(let payload) = controller.state {
                        if payload.kind == .lifetime {
                            // 永久授权没有到期日；expiresAt 只是离线凭证的刷新周期，
                            // 显示成"可离线使用至"会让用户误以为授权要过期。
                            Text(isChinese
                                 ? "永久有效 · 无需续期（联网时自动刷新离线凭证）"
                                 : "Lifetime access · no renewal needed (offline credential refreshes when online)")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            if let expiry = payload.entitlementExpiresAt {
                                Text((isChinese ? "使用期限：" : "Valid until: ") + formattedDate(expiry))
                            }
                            Text((isChinese ? "可离线使用至：" : "Offline access until: ") + formattedDate(payload.expiresAt))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if showsActivationForm(controller) || controller.presentationMode == .unavailable,
                       let error = controller.lastError {
                        Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))

                if showsActivationForm(controller) {
                    HStack {
                        TextField(isChinese ? "输入此软件的激活码" : "Enter the activation code for this product", text: $code)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("xisland.license.code")
                            .onSubmit { activate(controller) }
                        Button(isChinese ? "激活" : "Activate") { activate(controller) }
                            .buttonStyle(.borderedProminent)
                            .disabled(controller.isBusy || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else if controller.offersRebinding {
                    Button(isChinese ? "重新绑定…" : "Bind this device again…") { isRebinding = true }
                        .accessibilityIdentifier("xisland.license.rebind")
                        .disabled(controller.isBusy)
                }
                HStack(spacing: 12) {
                    if controller.isKnownFirstUse {
                        Button(isChinese ? "开启 7 天试用" : "Start 7-day trial") {
                            Task { await controller.requestTrial() }
                        }.disabled(controller.isBusy)
                    }
                    if case .active(let payload) = controller.state, payload.kind != .trial {
                        Button(isChinese ? "解绑本机" : "Deactivate this device", role: .destructive) {
                            confirmsDeactivation = true
                        }.disabled(controller.isBusy)
                    }
                    if controller.isBusy, controller.presentationMode != .licensed {
                        ProgressView().controlSize(.small)
                    }
                }
            } else {
                Text(isChinese ? "此隔离测试窗口未连接授权服务。" : "Licensing is disconnected in this isolated test window.")
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 16) {
                if let controller, showsActivationForm(controller) {
                    Link(isChinese ? "购买 / 续费" : "Buy / Renew", destination: URL(string: "https://www.imagentx.top/\(locale)/products/xisland#pricing")!)
                }
                Link(isChinese ? "管理设备" : "Manage devices", destination: URL(string: "https://www.imagentx.top/\(locale)/account#software-licenses")!)
            }
            if let controller, showsActivationForm(controller) {
                Text(isChinese
                     ? "首次试用、激活和解绑需要联网。已绑定设备会自动验证，无需重复输入激活码；本地数据始终保留。"
                     : "Starting a trial, activation, and deactivation require a connection. Bound devices verify automatically without re-entering a code. Local data is retained.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: controller?.presentationMode) { _, mode in
            if mode == .licensed { isRebinding = false; code = "" }
        }
        .confirmationDialog(isChinese ? "解绑本机后，XIsland 将停止运行主要功能。" : "Deactivating this device will stop XIsland's main features.", isPresented: $confirmsDeactivation) {
            Button(isChinese ? "解绑本机" : "Deactivate this device", role: .destructive) {
                if let controller { Task { await controller.deactivate() } }
            }
            Button(isChinese ? "取消" : "Cancel", role: .cancel) { }
        }
    }

    private func showsActivationForm(_ controller: SoftwareLicenseController) -> Bool {
        Self.showsActivationForm(mode: controller.presentationMode,
                                 offersRebinding: controller.offersRebinding, requestedRebinding: isRebinding)
    }

    static func showsActivationForm(mode: SoftwareLicenseController.PresentationMode,
                                    offersRebinding: Bool, requestedRebinding: Bool) -> Bool {
        mode == .setup || mode == .trial || (requestedRebinding && offersRebinding)
    }

    private func activate(_ controller: SoftwareLicenseController) {
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await controller.activate(code: code) }
    }

    private func formattedDate(_ timestamp: TimeInterval) -> String {
        Date(timeIntervalSince1970: timestamp).formatted(
            .dateTime.year().month(.abbreviated).day().hour().minute()
                .locale(Locale(identifier: isChinese ? "zh_CN" : "en_US"))
        )
    }

    private func statusTitle(_ controller: SoftwareLicenseController) -> String {
        if controller.presentationMode == .recovering {
            return isChinese ? "正在自动恢复授权" : "Restoring license access automatically"
        }
        switch controller.state {
        case .unconfigured: return isChinese ? "此版本尚未配置授权" : "This build is not configured for licensing"
        case .needsConnection: return isChinese ? "请联网开启试用或输入激活码" : "Connect to start a trial or enter your activation code"
        case .expired: return isChinese ? "授权暂不可用" : "License access is unavailable"
        case .blocked: return isChinese ? "授权暂不可用" : "License access is unavailable"
        case .active(let payload):
            switch payload.kind {
            case .trial: return isChinese ? "7 天试用中" : "7-day trial active"
            case .monthly: return isChinese ? "限时授权已激活" : "Time-limited license active"
            case .annual: return isChinese ? "一年授权已激活" : "1 year license active"
            case .lifetime: return isChinese ? "永久授权已激活" : "Lifetime license active"
            }
        }
    }
}
