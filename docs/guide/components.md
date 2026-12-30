# X Island 3.1.0 组件与数据流 · Components and data flow

[中文操作手册](zh.md) · [English user manual](en.md) · [客户端矩阵](../compatibility/client-capabilities.md) · [Package.swift](../../Package.swift)

一次任务会产生多种消息。下图把观察、需要决定的请求、续聊和可选的任务图分开。客户端是否消费了决定、是否接受下一轮，都要由对应通道确认。

An activity event, a decision, a follow-up and a graph proposal carry different evidence. A running bridge or a successful socket write alone cannot establish all four.

```mermaid
flowchart LR
  C["Client"] -->|hooks or plugin| B["di-bridge"]
  B -->|local socket| S["SocketServer"]
  S --> M["SessionManager"]
  M --> V["Island and settings"]
  V -->|decision for pending ID| S
  S -->|matched reply| B
  B -->|client response| C
  V --> Q["QuickReplyController"]
  Q -->|resume or live channel| C
  C -->|receipt| Q
  C -->|optional MCP| G["Approval graph"]
  G --> S
  M --> H["Local history and export"]
```

## 交付物 · What ships

| 目标与入口 | 职责与核对方法 | Scope |
| --- | --- | --- |
| [XIsland](../../Sources/DynamicIsland/AppDelegate.swift) | 菜单栏应用。负责单实例、设置、授权、历史和岛窗口。到「关于」核对正在使用的版本。 | The menu bar app owns application lifecycle, access, history and UI. |
| [DIBridge](../../Sources/DIBridge/DIBridge.swift) | 包内名称 `di-bridge`。接收 hook 标准输入，按客户端解析事件，等待需要原路回传的决定。接入体检核对程序和命令。 | Short-lived hooks, long-lived adapters and optional local MCP use the same executable. |
| [XIslandUpdateVerifier](../../Sources/UpdateVerifier) | 包内名称 `xisland-update-verify`。校验更新材料。发行前核对这个工具、主程序和桥接程序三者的代码签名。 | Standalone update verification helper, distinct from an agent hook. |
| [xisland](../../Scripts/xisland) 与 [CLI 库](../../Scripts/lib/xisland-cli.sh) | 提供命令行升级。先确认安装路径、GitHub CLI 和可写安装目录。库由脚本读取，其他账户也应能读到。 | Command-line updater. `xisland upgrade` can replace and relaunch the installed app. |
| [DIShared](../../Sources/DIShared) | 协议、请求身份、用户目录映射、插件清单及快捷回复约束。双方使用相同定义。 | Foundation types shared by the app and bridge. |
| [UpdateSecurity](../../Sources/UpdateSecurity) | 读取更新清单，核对签名和版本材料。版本号相同不足以证明两个包相同。 | Shared by the app and update verifier. |
| [MeteorLicenseCore](../../Sources/MeteorLicenseCore) | 校验设备授权、签名租约和状态。授权服务公钥、更新验签公钥和应用签名证书各有用途。 | Licensing library. Product activation does not grant access to a client's account. |
| [CompanionShared](../../Sources/CompanionShared) | 定义移动伴端快照和请求命令。只传协议允许的字段。 | Platform-independent native companion message types. |
| [XIslandUITestDriver](../../Sources/XIslandUITestDriver) | 开发测试工具，运行窗口场景。常规用户无需安装，不作为正式发行包的控制入口。 | A development tool outside the normal installed workflow. |
| [XIslandTests](../../Tests/TowerIslandTests) 与 [MeteorLicenseCoreTests](../../Tests/MeteorLicenseCoreTests) | 测试应用、桥接、协议、隔离、界面和授权边界。可选客户端、长稳和外部服务测试另记条件。 | XCTest targets. A skipped fixture provides no acceptance evidence. |

## 任务从哪里来 · Connections

| 组件 | 行为与边界 |
| --- | --- |
| [发现与版本识别](../../Sources/DynamicIsland/Managers/IntegrationSetupDiscovery.swift) | 结合应用、CLI、扩展和实际配置目录判断入口。区分 TRAE 发行版、Qoder 目录、VS Code 与 Insiders。Discovery is separate from activity verification. |
| [配置与授权](../../Sources/DynamicIsland/Managers/IntegrationSetupManager.swift) | 负责准备、重新检查、错误提示和证据时间。用户逐客户端确认原生信任。The manager tracks activity and MCP separately, including revocation and profile changes. |
| [配置读写](../../Sources/DynamicIsland/Managers/ZeroConfigManager.swift) 与 [导出工件](../../Sources/DynamicIsland/Managers/IntegrationSetupArtifacts.swift) | 直接配置的来源只管理 X Island 条目。导入式客户端先生成插件或连接器，用户另行加载。Existing user plugins are separate from exported files. |
| [体检](../../Sources/DynamicIsland/Managers/IntegrationHealthCheck.swift) 与 [结果窗口](../../Sources/DynamicIsland/Views/IntegrationHealthView.swift) | 读取可执行状态、命令差异、插件数量、接收端和缺失的地图配置。只读结果可定位到原卡片。A preview never grants trust. |
| [目录与事件](../../Sources/DIShared/ClientHookScope.swift) | 自定义用户根目录参与来源标识。使用多个配置时要核对实际目录。Missing or invalid custom roots must not silently redirect edits. |
| [原生适配器](../../Sources/DIBridge) | 不同客户端的工具 ID、前后事件和结束语义不同。Grok 终端、共享 Copilot、WorkBuddy 等分别归一化。An observation route cannot send a permission decision unless its adapter supports it. |
| [传输与接收](../../Sources/DynamicIsland/Managers/SocketServer.swift) | 校验本地对端、解码请求、保留需要回复的连接。A matching request ID routes a response back to the waiting bridge. |
| [Muse 文件观察](../../Sources/DynamicIsland/Managers/MuseReportMonitor.swift) | 仅读取用户开启的本机报告目录。A status report supplies no interactive approval or direct reply channel. |

## 从卡片到决定 · Task UI and decisions

| 组件 | 用户能看到什么，怎样验证 |
| --- | --- |
| [会话管理](../../Sources/DynamicIsland/Managers/SessionManager.swift) | 按会话和回合处理提示、工具、子任务、等待、完成与迟到事件。Two clients in the same folder should retain independent history. |
| [小岛窗口](../../Sources/DynamicIsland/NotchWindow.swift) 与 [内容层](../../Sources/DynamicIsland/Views/NotchContentView.swift) | 收起、展开与交互态共用一个窗口。The content layer reports a bounded natural size before outer animation. |
| [高度约束](../../Sources/DynamicIsland/Views/IslandSizeCalculator.swift) | 管理内容上限、交互下限、日志区和首次估算。Check one task, multiple tasks, a longer reply at the same count, empty search and internal scrolling. |
| [吉祥物](../../Sources/DynamicIsland/Models/AgentMascotFamily.swift) 与 [最近任务](../../Sources/DynamicIsland/Models/CollapsedTaskSelection.swift) | 轮廓表示客户端，任务身份用于颜色，状态用于表情。The collapsed limit changes presentation only. |
| [列表与筛选](../../Sources/DynamicIsland/Views/SessionListView.swift) | 待处理置顶，普通卡片可分组。切换分组后要核对重建的同 ID 会话。Reopening must not reserve space for a closed filter. |
| [会话定位](../../Sources/DynamicIsland/Managers/TerminalJumpManager.swift) | 优先使用精确标识。适配器可结合 TTY、终端、应用链接与可访问性。Ambiguous matches require manual selection. |
| [提醒](../../Sources/DynamicIsland/TaskAttentionPresenter.swift) | 将完成、审批和提问分流到当前小岛。Opening a notification is independent of answering or approving. |
| [回复编辑器](../../Sources/DynamicIsland/Views/QuickReplyComposer.swift) 与 [控制器](../../Sources/DynamicIsland/Managers/QuickReplyController.swift) | 保存分会话草稿，检查当前目标与发送状态，决定按钮含义。A missing receipt keeps the draft available for review. |
| [CLI 续聊](../../Sources/DynamicIsland/Managers/QuickReplyCLI.swift) 与 [临时通道](../../Sources/DynamicIsland/Managers/QuickReplyRelay.swift) | Codex、Claude Code、WorkBuddy 通过原生 CLI 核对身份。OpenCode and eligible Cursor sessions depend on a live channel with its own expiry rules. |
| [权限与预览](../../Sources/DynamicIsland/Views/PermissionApprovalView.swift) | 检查命令、参数和文件预览，针对当前请求作决定。Supported actions vary by client and tool. |
| [问答](../../Sources/DynamicIsland/Views/QuestionAnswerView.swift) 与 [计划](../../Sources/DynamicIsland/Views/PlanReviewView.swift) | 分开处理选项、自定义回答和计划反馈。Only the focused, still-pending request can be answered. |
| [上下文地图](../../Sources/DynamicIsland/Models/ApprovalContextMap.swift) | 把任务、计划、文件操作和请求组织成可折叠的视图，保留可比较的快照。The map summarizes reported events. Verify file contents in the repository. |
| [任务图 MCP](../../Sources/DIBridge/MCPApprovalGraphServer.swift) | `approval_graph_get` 读取图，`approval_graph_write` 原子提交最多 32 个节点。A proposal needs a revision and request ID. Keeping one does not grant file access. |
| [审批审计](../../Sources/DynamicIsland/Models/ApprovalAudit.swift) | 追加决定与请求摘要，检查前序摘要关联。Review the exported JSONL separately from chat history. |

## 后台服务 · Services

| 组件 | 作用及限制 |
| --- | --- |
| [历史保存](../../Sources/DynamicIsland/Managers/SessionPersistenceManager.swift) 与 [保留策略](../../Sources/DynamicIsland/Managers/HistoryRetentionMaintenance.swift) | 会话保存、恢复和例行维护。普通启动可能按既有保留策略处理历史。Use a private home and store for tests. |
| [历史归档](../../Sources/DynamicIsland/Models/HistoryArchiveExporter.swift) 与 [统计](../../Sources/DynamicIsland/Models/HistoryStatistics.swift) | 归档完整历史，按可用数据汇总趋势。Missing usage data makes billing totals incomplete. |
| [额度](../../Sources/DynamicIsland/Managers/QuotaTracker.swift) 与 [摘要](../../Sources/DynamicIsland/Models/SummaryProviderPreset.swift) | 可选服务使用不同来源和凭据。A valid provider connection does not imply a known balance. Check where summaries run. |
| [声音](../../Sources/DynamicIsland/Managers/AudioEngine.swift) 与 [自动化](../../Sources/DynamicIsland/Managers/ASuiteEventRouter.swift) | 路由事件、应用勿扰条件、安排提醒和防休眠。The sound switch and system notification permission are independent. |
| [推送](../../Sources/DynamicIsland/Managers/PushNotifier.swift) 与 [诊断](../../Sources/DynamicIsland/Managers/DiagnosticsExporter.swift) | 推送到显式选择的外部渠道。诊断压缩包由用户导出。Review redacted text and archives before sharing. |
| [X Nook 联动](../../Sources/DynamicIsland/AppSwitcher.swift) | 跟踪对端安装、启动、可见性和切换恢复。The handoff waits for a visible destination before hiding the source. |
| [SSH](../../Sources/DynamicIsland/Managers/SSHRemoteManager.swift) | 管理远端条目、连接检查以及隧道辅助能力。A reachable SSH host still needs a working event path. |
| [设备授权](../../Sources/DynamicIsland/Licensing/SoftwareLicenseController.swift) 与 [更新](../../Sources/DynamicIsland/Managers/AppUpdater.swift) | 前者负责设备有效期和后台重试，后者负责正式版更新。[Signing checklist](../releases/signing-checklist.md). |

<a id="platforms"></a>

## 其他平台 · Separate clients and previews

- [VS Code 扩展](../../Sources/XIslandVSCode/README.md)负责终端定位和支持的事件观察。它有独立的安装与测试流程。It is separate from the GitHub Copilot personal hooks.
- [Windows](../../windows/README.md) 使用 Tauri、Rust 和 TypeScript，构建与测试以子项目为准。The macOS DMG cannot install or verify Windows.
- [iPhone 与 Apple Watch](../../ios/README.md) 使用 [Mac 发布器](../../Sources/DynamicIsland/Managers/CompanionPublisher.swift)和原生共享协议，手表经 iPhone 中转摘要。Broadcast and remote decisions are separate opt-ins. Device-to-device acceptance is tracked separately.
- [浏览器伴端预览](../../companion-48h/README.md)包括 [Mac 主机](../../companion-48h/mac-host)、[配对与信令](../../companion-48h/signaling)、[手机网页](../../companion-48h/pwa)和[结构化审批](../../companion-48h/approval)。These are separate projects in the repository. A macOS release does not certify Safari, QR pairing, NAT traversal, microphone input or remote control.
- [Tower Island](../../Sources/TowerIsland) 保留上游材料与归属。Refer to the [layered license](../../LICENSE) for terms covering source, assets, audio and trademarks.

<a id="build"></a>

## 构建与回归 · Build and verify

在 macOS 14+ 使用 Xcode 16+，Swift 6 工具链。以下命令不安装应用。Use a fresh scratch path and run them at the repository root. Building the editor extension first enables the TypeScript-to-Swift test.

```bash
set -e
scratch="$(mktemp -d)"
(cd Sources/XIslandVSCode && npm ci --ignore-scripts && npm test)
swift build --scratch-path "$scratch" --product DIBridge
swift test --scratch-path "$scratch" > "$scratch/swift.log" 2>&1
python3 -B Scripts/check-client-capabilities.py --swift-log "$scratch/swift.log"
python3 -B Scripts/test-native-hook-bridge.py --binary "$scratch/debug/DIBridge"
python3 -B Scripts/test-workbuddy-plugin.py --binary "$scratch/debug/DIBridge"
python3 -B Scripts/test-vscode-transport.py --bridge-path "$scratch/debug/DIBridge"
bash Scripts/run-quality-gates.sh
```

针对接入或回复排查，可使用 `swift test --scratch-path "$scratch" --filter 'IntegrationHealth|IntegrationSetup|VerifiedReply|CursorReply|InteractionPanelSizing|NotchContentHandoff'`。真实 CLI 离线测试需要已安装对应程序。见[固定响应与复现命令](../compatibility/offline-acceptance-2026-12-26.md)。A replay proves conversion and delivery to the fixture. Check the actual client separately for native prompts, configuration loading and decision receipts.

**应用打包**　`Scripts/build.sh` 要求已配置合法的 [授权服务公钥](../software-licensing.md)。仅做本地构建时，可用以下环境变量避免覆盖现有 bridge 或写入 shell 配置。Do not launch the resulting app against a daily profile for isolated testing. Normal startup can prepare integrations, restore history and run retention.

```bash
X_ISLAND_BUILD_DIR="$(mktemp -d)" \
X_ISLAND_SKIP_BRIDGE_INSTALL=1 \
X_ISLAND_SKIP_PATH_CONFIGURE=1 \
bash Scripts/build.sh
```

**发行检查**　发布机需具备固定证书及配套私钥和独立的更新签名密钥。证书指纹只用于核对。Use [update signing](../update-signing.md) and [release checks](../releases/signing-checklist.md) for the three release assets. Never add private keys or user profiles to a build, fixture or issue.
