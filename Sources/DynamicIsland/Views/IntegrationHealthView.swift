import SwiftUI

struct IntegrationHealthView: View {
    let scan: () async -> [IntegrationHealthCheck.Item]
    let openGuide: (AgentType) -> Void
    var locate: ((AgentType) -> Void)?
    var preview: [IntegrationHealthCheck.Item]?
    @State private var latest: [IntegrationHealthCheck.Item]?
    @State private var refresh = 0
    @Environment(\.dismiss) private var dismiss

    private var items: [IntegrationHealthCheck.Item]? { latest ?? preview }
    private func text(_ zh: String, _ en: String) -> String { L10n.isChinese ? zh : en }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(text("接入体检", "Connection health")).font(.title2.weight(.semibold))
                Spacer()
                if let items {
                    let count = items.filter(\.issue.needsAttention).count
                    Text(text("\(count) 项需核对", "\(count) to review"))
                        .font(.callout).foregroundStyle(count == 0 ? Color.secondary : .orange)
                }
            }
            Text(text("仅检查当前配置。修改配置、停用插件或授权都需要你另行操作。",
                      "Read-only check. No settings, plugins or permissions are changed."))
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            if let items {
                if items.isEmpty {
                    Text(text("没有检测到已开启的客户端。", "No enabled clients detected."))
                    Spacer()
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(items) { item in
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: item.issue.needsAttention ? "exclamationmark.circle" : "info.circle")
                                        .foregroundStyle(item.issue.needsAttention ? Color.orange : .secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).fontWeight(.semibold)
                                        Text(summary(item.issue)).font(.callout).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    if let agent = item.agent {
                                        if let locate, item.issue.needsAttention {
                                            Button(text("去查看", "Review")) { locate(agent) }
                                                .controlSize(.large)
                                                .accessibilityLabel(text("查看 ", "Review ") + item.title)
                                        } else {
                                            Button(text("指南", "Guide")) { openGuide(agent) }.buttonStyle(.link)
                                                .accessibilityLabel(item.title + text(" 接入指南", " setup guide"))
                                        }
                                    }
                                }
                                .padding(.vertical, 12)
                                .accessibilityElement(children: .contain)
                                Divider()
                            }
                        }.padding(.trailing, 8)
                    }
                }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack {
                Button(text("再次体检", "Check again")) { latest = nil; refresh += 1 }
                    .disabled(items == nil)
                Spacer()
                Button(text("完成", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24).frame(width: 580, height: 496)
        .task(id: refresh) {
            guard preview == nil else { return }
            let result = await scan()
            if !Task.isCancelled { latest = result }
        }
    }

    private func summary(_ issue: IntegrationHealthCheck.Issue) -> String {
        switch issue {
        case .bridgeMissing:
            return text("本机桥接程序不可执行。请核对正在运行的 X Island 副本和安装目录。",
                        "The local bridge is missing or not executable. Check the running app and installation.")
        case .unavailable:
            return text("无法安全核对配置。请先检查格式、权限和实际路径，保留原文件。",
                        "Cannot safely inspect this setup. Check its format, permissions and path. Keep the original file.")
        case .verified(let count):
            return text("已核对 \(count) 条命令。是否已收到任务请看接入状态。",
                        "\(count) commands verified. Check the connection status for task activity.")
        case .preview(let before, let after, let kept):
            return text("修复预览 · X Island 命令 \(before) → \(after) 条，保留其他命令 \(kept) 条。请先确认是否手动精简过。",
                        "Preview · \(before) → \(after) X Island commands, \(kept) others retained. Check intentional edits before retrying.")
        case .plugin(let enabled, let stale, let redirected, let variant):
            if !issue.needsAttention {
                return text("检测到一个已启用的观察插件。请用新任务验证上报。",
                            "One enabled observer. Start a task to verify delivery.")
            }
            let name = variant ?? text("旧插件", "old plugins")
            return text("启用了 \(enabled) 个插件，\(redirected) 条命令指定了接收地址，\(stale) 条未找到接收端。请在 WorkBuddy 核对 \(name)。",
                        "\(enabled) plugins enabled. \(redirected) commands specify a socket, \(stale) cannot find it. Check \(name) in WorkBuddy.")
        case .checkFailed:
            return text("上次配置或授权检查失败。请查看接入项中的原因，再重新检查。",
                        "The last configuration or trust check failed. Review the connection details and retry.")
        case .missingMap:
            return text("任务命令已就绪。请单独核对审批地图的 MCP 配置。", "Task hooks are ready. Check the MCP configuration for approval maps.")
        case .connector: return text("请在本地电脑模式调用一次 xisland_activity。", "Call xisland_activity in local computer mode.")
        case .manual: return text("需在原客户端核对文件或插件。", "Verify the files or plugin in the client.")
        case .waiting: return text("已有配置，等待当前客户端上报活动。", "Configured. Waiting for activity from the client.")
        case .authorizedOnly: return text("已有接入记录。请用新任务复核当前版本。", "An earlier connection was recorded. Verify this version with a new task.")
        case .awaitingAuthorization: return text("请在原客户端审阅并确认信任后再检查。", "Review and confirm trust in the client, then check again.")
        }
    }
}
