中文 | [English](README.md)

<p align="center">
  <img src="Assets/app-icon.png" width="128" alt="X Island">
</p>

<h1 align="center">X Island</h1>

<p align="center">
  一款 macOS 灵动岛风格的 AI 编程助手控制塔。<br>
  在屏幕顶部的浮动面板中，统一监控 Claude Code、Cursor、Codex、OpenCode、Gemini CLI 等多个 AI Agent。
</p>

> **同名说明** — 本项目与其他名为 X Island / XIsland 的应用无关，包括 `xisland.app`（那是另一位作者的项目）。官方下载只来自本仓库的 Releases 与 `imagentx.top`。

## 演示

<p align="center">
  <img src="Assets/demo.gif" width="560" alt="X Island 演示">
</p>

▶ **[观看 30 秒产品演示](https://github.com/Meteorkid/XIsland/releases/download/v2.0.16/XIsland-AgentFlow-demo.mp4)** · 1080p · 32 秒

| 收起（刘海屏） | 收起（外接屏） | 展开状态 | 阻塞诊断 |
|:---------:|:---------:|:-------:|:-------:|
| <img src="Assets/screenshots/notch-collapsed.png" width="220" alt="刘海屏收起"> | <img src="Assets/screenshots/external-collapsed.png" width="220" alt="外接屏收起"> | <img src="Assets/screenshots/notch-expanded.png" width="220" alt="展开状态"> | <img src="Assets/screenshots/notch-question.png" width="220" alt="阻塞诊断"> |

## 功能介绍

X Island 以一个紧凑的药丸形状悬浮在屏幕顶部。当 AI Agent 工作时，它会实时显示状态。鼠标悬停即可展开，查看所有活跃会话的详细信息。

**核心功能：**

- **统一面板** — 在一个地方查看所有 AI 编程助手的状态，无论它们运行在哪个终端或 IDE 中
- **实时状态** — 状态指示灯（蓝色 = 工作中，绿色 = 已完成，橙色 = 等待输入，红色 = 出错）
- **原生 Agent hooks** — 为检测到且已启用的受支持客户端自动准备 hooks。各客户端保留自己的启用和信任确认
- **权限审批** — 直接在灵动岛中批准或拒绝文件/命令权限，无需切换窗口；Claude Code 的拒绝可附一段原因，经 `decision.message` 回传给 Agent；Claude Code 还支持先修改命令或 JSON 参数，再经 `decision.updatedInput` 批准；经 `decision.interrupt` 拒绝并停止当前回合；经 `decision.updatedPermissions` 仅为本会话允许一条完全相同、无通配符的 Bash 命令；`Edit` / `Write` / `MultiEdit` / `NotebookEdit` 请求会在批准前显示只读内联 diff 预览
- **审批上下文地图** — 审批前速览任务、计划、文件变更与原因范围，并支持节点批注和较上一轮差异
- **审批审计账本** — 本地 append-only JSONL 记录每次允许/拒绝/交回原生/超时/原生已处理决定，并带 SHA-256 前序哈希；Claude `Stop` / `SubagentStop` 还会按子代理来源清卡并记 `native_turn_ended`；偏好设置「审批记录」可校验链完整性、筛选最近决定并导出原始 JSONL；只存 payload 哈希，不复制命令内容
- **审批任务图 MCP** — 智能体可在本地提交任务/步骤节点，用户逐节点保留或撤回；不授予命令、文件或审批权限
- **引导式 MCP 配置** — 首次统一确认后自动配置支持的本地客户端；各客户端自己的信任确认仍独立保留
- **问题回答** — 在灵动岛中直接回答 Agent 提出的问题
- **计划审查** — 内联审查和批准 Agent 的执行计划
- **音效通知** — 8-bit 风格的音效提醒（可按事件类型单独配置）
- **多会话支持** — 同一 Agent 的多个对话窗口独立追踪
- **[快捷回复](docs/compatibility/quick-reply.md)** — 在完成提醒或会话卡片里输入下一步。Codex、Claude Code 和 OpenCode 可在已核实的原会话中续聊。未发布源码还支持 WorkBuddy，并提供默认关闭的 Cursor 短时回复。没有可靠回执时保留草稿，可复制或打开原会话。
- **窗口跳转** — 点击会话卡片跳到终端标签页、IDE 窗口或聊天；终端标签在 iTerm2/Terminal/WezTerm/Kitty 且会话带 ID 时精确，Ghostty 在 AppleScript 暴露 TTY 时按 TTY，否则只用唯一 CWD，tmux 先切换 client 到 pane 所在 session/window、选中 pane，再聚焦外层标签页。Warp 读取本地 pane 数据库并用 `Cmd+1…9` 切标签；遇到歧义 pane、多窗口或没有对应快捷键的标签时直接拒绝，不做猜测。Claude Desktop 的 Code/Cowork 用应用自己的 `local_*` 会话索引换 `claude://` 链接；Claude Code VS Code 仅在已完成状态使用官方会话链接（上游尚不能聚焦已打开的忙碌标签），VS Code 集成终端由 1.1.0+ 伴生扩展按精确 TTY 显示。其他 IDE 先打开项目，再按标题做严格的唯一 AX 行/标签匹配；同名多个直接放弃。
- **水平拖动** — 可沿屏幕顶部左右拖动灵动岛位置
- **智能标题** — 显示首条用户提问作为标题，工作目录文件夹名作为副标题
- **多语言** — 支持简体中文、英文、韩文、日文、法文
- **配额追踪** — 查看 Kimi、DeepSeek、GLM API 的剩余额度
- **外接显示器** — 灵动岛自动跟随鼠标在屏幕间切换
- **流式思考展示** — Agent 推理时显示实时动画思考状态
- **活动日志** — 按时间线展示所有会话的工具调用记录
- **工具事件详情** — 每次工具调用的测试结果解析和行数统计
- **SSH 远程管理** — 在灵动岛中直接连接和监控远程服务器
- **面板尺寸自定义** — 可调整面板宽度和最大高度 (320–600/700 px)
- **定时勿扰** — 基于时间的自动静音，支持跨午夜时段
- **右键上下文菜单** — 快速访问静音、偏好设置、关闭所有会话、退出
- **Session 回顾** — 已完成的 session 显示可展开的 AI 生成摘要
- **自定义静音规则** — 基于正则表达式的静音规则，可匹配 Agent 类型、工具名或工作目录
- **Bypass/自动模式** — 自动批准所有权限、问题和计划审查
- **Subagent 嵌套可视化** — 子 Agent session 缩进显示，支持展开/收起
- **编辑器扩展桥接** — 观察固定版本 Roo Code 与实验性 PearAI fork 的原生任务和消息
- **语言手动切换** — 偏好设置中手动选择语言（自动检测 或 中/英/韩/日/法）

**AI 软件适配目标：**

当前源码的 [32 个客户端入口](docs/compatibility/client-capabilities.md)分别标明已实现功能、实测范围与重试方法。新增的 Grok 终端、共享 Copilot 和快捷回复改进尚未发布。详见[离线验证记录](docs/compatibility/offline-acceptance-2026-12-26.md)与[2.5.2 发行说明](docs/releases/2.5.2.md)。GLM 按模型来源单列，历史入口保留供查询。

| 软件 | 接入路线 | 当前状态 |
|---|---|---|
| Claude Code | 用户级 settings hooks | CLI 2.1.334 配合本机固定响应完成文件读取、允许、带理由拒绝及双会话续聊 |
| [Codex CLI / 桌面核心](docs/compatibility/codex-setup.md) | 原生 hooks.json | 两种核心分别发现 12 条命令，固定响应下精确续聊通过。审批往返仅用回放，尚未验证原生授权 |
| Gemini CLI（企业版/付费 API Key） | 原生 settings hooks；后续 ACP | 个人版已于 2026-06-18 停止服务；企业版与付费 Key 契约通过，待真实客户端联调 |
| Antigravity（App / CLI / IDE） | `~/.gemini/config/hooks.json` 命名分组全局 hooks | 五类官方事件契约已测；PreToolUse 只回中性 allow；真实客户端加载待验 |
| [Cursor / Grok Build 智能体窗口](docs/compatibility/cursor-setup.md) | 原生 hooks | 支持独立 CLI 发现。短时回复默认关闭，协议回放通过，真实客户端回执待验 |
| [Grok Terminal UI](docs/compatibility/grok-terminal-setup.md) | 独立终端 hooks | 14 类观察事件已回放，实际终端待验 |
| TRAE CN／国际版 | 按发行版准备 IDE hooks（[配置指南](docs/integrations/trae-hooks.md)） | CN 3.4.28 实测项目工具事件。2.4.0 新增国际版用户配置，待原生验收。Solo 单独核对 |
| [Muse 桌面版](docs/compatibility/muse-setup.md) | 手动开启本机文件上报 | 2.4.3 实验功能。已识别 16.1，隔离文件上报通过，客户端写回待验。审批留在 Muse |
| 豆包工作 | STDIO 自定义连接器 → MCP 活动上报（[指南](docs/compatibility/doubao-work-setup.md)） | 仅观察；无原生 hooks、不接管审批；真实客户端加载待验 |
| OpenCode | 专用插件 / 实例 SDK | 1.19.3 配合本地模拟模型验证部分审批和问答，真实服务待验 |
| Factory Droid | 原生 hooks.json 或 settings 回退 | 契约测试通过，待真实客户端联调 |
| [Qoder CLI／Qoder CN CLI](docs/compatibility/qoder-setup.md) | 按命令区分用户设置 | 2.4.0 新增 qodercn 及自定义目录，待真实客户端联调 |
| [Hermes Agent](docs/compatibility/hermes-setup.md) | 导出本地观察插件 | 2.4.0 新增。用户在 Hermes 启用，审批与问答留在原客户端。真实加载待验 |
| [VS Code Copilot Local](docs/compatibility/vscode-copilot-setup.md) | 旧 Local 专用 hooks | 正式版与 Insiders 分开核对，仅有内置扩展时不自动写入旧配置 |
| CodeBuddy Code | CLI 原生 settings hooks | CLI 十类观察事件已测，IDE 另验 |
| [WorkBuddy](docs/compatibility/workbuddy-setup.md) | 手动导入观察插件 | 5.13.2 随包 CLI 实测插件加载、文件读取、按会话提醒和续聊，桌面标签同步待验 |
| Qwen Code | 原生 settings hooks | 0.29.6 在本地固定响应下实际读取文件，前后事件匹配。审批和压缩待实测 |
| Kimi Code CLI | Node 和 Python 独立 TOML hooks | Node 2.1.1 曾配合本地模拟模型验收，审批决定留在客户端 |
| DeepSeek-TUI／Codewhale | Codewhale 0.10.0原生hooks；旧版另验 | 固定版契约测试通过，实机/交互仍待验收 |
| Kiro CLI／IDE | CLI 2.31.0 V3 独立观察配置导出 | 基础契约通过；真实客户端、IDE及其他版本待验 |
| Amp | 专用Plugin API | 契约测试通过，待真实客户端联调 |
| [Pi](docs/compatibility/pi-setup.md) | TypeScript 扩展 | 已用本地固定响应核对 1.3.0 与随包 0.58.0 的真实文件读取 |
| GLM 模型 | Claude Code、OpenCode、Cline、Pi 模型元数据 | 显示、筛选和历史契约通过；真实服务商待验 |
| Aider | 显式xisland-aider进程包装器＋原生通知 | 离线/PTY契约通过，实机及完整交互待验收 |
| Windsurf（已停用） | 原 Cascade hooks | 2026-06-02 更名 Devin Desktop；旧会话保留，新接入请用 Devin Desktop |
| Devin CLI；云端另列 | 原生hooks；云API只读状态 | 契约测试通过，待真实客户端联调 |
| Amazon Q CLI（已并入 Kiro） | 原 qchat 1.19.7 包装观察 | 2025-11-17 更名 Kiro CLI；仅保留历史 |
| Tabnine（Tricentis） | 旧版 CLI JSON hooks | 2026-07-30 被收购；6.x CLI 为 OpenCode 分支，自动配置仅覆盖旧版 |
| Cody（2027-01-31 停止支持） | 显式 jsonrpc-stdio Agent 观察 | 仅企业版可继续注册；Amp 已独立，不共享通道 |
| Cline VS Code／SDK CLI | VS Code事件文件；SDK插件另验 | 扩展契约测试通过，独立CLI/SDK及实机待验收 |
| Continue（已停用） | 原限时 cn serve 状态观察 | 2026-06 被 Cursor 收购；改接 Cursor，旧会话保留 |
| [GitHub Copilot（VS Code / CLI）](docs/compatibility/copilot-cli-setup.md) | 共享个人 hooks | 检测内置扩展和独立 CLI，合并重复投递。账号任务待验 |
| Roo Code（已停运） | 原固定 3.54.0 任务 API 扩展 | 2026-05-15 停运；改接 Cline 或 Kilo Code |
| Kilo Code CLI／VS Code | OpenCode 内核上的原生全局插件 | 插件源码与适配器契约通过；真实 CLI/扩展加载、权限状态及完整交互待验 |
| PearAI Agent／Continue fork | Roo fork实验性观察扩展 | 默认关闭；契约通过，实际发行包与其他形态待验收 |
| Zed外部Agent与内置Agent | 显式外部ACP v1/v2包装器 | 外部观察契约通过；内置AI、完整交互及实机待验收 |
| JetBrains AI／Junie／外部Agent | 显式外部ACP v1/v2包装器 | 外部观察契约通过；内置形态与实机待验收 |

## 安装

### 方式一：下载 DMG 安装（推荐）

1. 前往 [Releases](https://github.com/Meteorkid/XIsland/releases) 下载最新的 `.dmg` 文件
2. 打开 DMG，将 **X Island** 拖入应用程序文件夹
3. 启动 X Island

从 2.3.4 起，每个 Release 还会提供 `XIsland-<version>.manifest.json` 和 `XIsland-<version>.manifest.sig`。应用内更新会先验证 Ed25519 签名，再挂载 DMG；仍可手动安装 DMG。

> **macOS 安全提示**
> 自 2.5.1 起，正式包使用 X Island 专属的固定自签名，未经 Apple 公证。请先核对[发行说明](docs/releases/2.5.1.md)中的 SHA-256。若系统阻止打开，在确认来源可信后，前往「系统设置 → 隐私与安全性」为 X Island 选择「仍要打开」。

### 辅助功能与会话定位

部分终端和聊天窗口的定位会使用 macOS 辅助功能。可在 **设置 → 权限** 检查当前运行副本的权限。[快捷回复](docs/compatibility/quick-reply.md)走原生通道或由你主动复制，无需授权辅助功能，也不会模拟键盘输入。

更新时不再自动清除授权。首次从旧签名升级，macOS 可能要求确认一次。详见[辅助功能权限说明](docs/accessibility-permission.md)。

### 通过 Homebrew 安装

官方 Tap 为 [meteorkid/tap](https://github.com/Meteorkid/homebrew-tap/blob/main/Casks/x-island.rb)。Apple Silicon Mac 可执行以下命令。

```bash
brew tap meteorkid/tap
brew install --cask meteorkid/tap/x-island
```

如 Homebrew 提示第三方来源需要信任，请先核对上面的 Cask。决定信任后可用 `brew trust --cask meteorkid/tap/x-island` 仅确认此应用。只想下载校验时用 `brew fetch --cask meteorkid/tap/x-island`。

### CLI 升级

X Island 会安装一个配套命令行工具到 `~/.xisland/bin/xisland`。

如果这个目录已经加入 `PATH`，你可以直接通过 GitHub Releases 升级：

```bash
xisland upgrade
```

前提：
- 已安装并登录 `gh`
- X Island 已安装在 `/Applications/X Island.app`

如果提示找不到 `xisland`，可以把下面这行加入 shell 配置：

```bash
export PATH="$HOME/.xisland/bin:$PATH"
```

执行 `bash Scripts/build.sh` 后，也会根据你当前使用的 shell，提示应该把这行配置写到哪个文件里。

### 方式二：从源码构建

**环境要求：** macOS 14.0+、Xcode 16+（Swift 6 工具链，Swift 5 语言模式）

```bash
git clone https://github.com/Meteorkid/XIsland.git
cd xisland
bash Scripts/build.sh
open ".build/X Island.app"
```

### Agent 配置

1. 打开 **设置 → Agent 配置 → 软件接入与授权 → 查看与处理**。启用要接入的客户端，出现「自动完成配置」时点击准备。
2. 按对应行的提示，在原客户端完成信任、启用或插件导入，再运行一条简短任务确认 X Island 收到活动。
3. 如果某一项还在等待，按该行提示处理后点「重新检查」。豆包工作需要在客户端内手动添加 STDIO 连接器。 [豆包工作接入指南](docs/compatibility/doubao-work-setup.md)

受支持的 hooks 通过 `~/.xisland/bin/di-bridge` 发送事件。同一个目录下的 `xisland` 命令用于升级应用。

配置、授权、上报验证及失败重试见 [WorkBuddy](docs/compatibility/workbuddy-setup.md)、[Codex](docs/compatibility/codex-setup.md)、[Claude Code](docs/compatibility/claude-code-setup.md) 和 [Cursor](docs/compatibility/cursor-setup.md) 的独立指南。 其他客户端的独立指南与验收范围见[接入路线表](docs/compatibility/README.md#接入路线)。

如果希望让 Agent 代你配置，可把[LLM 配置提示库](docs/compatibility/llm-setup-prompts.md)中对应软件的整段提示复制给 Claude Code、Codex、Cursor 等能操作本机的 Agent。客户端内的启用与信任仍需你本人确认。

## 架构

```
┌─────────────────────────────────────────────────┐
│                X Island App                      │
│                                                  │
│   NotchWindow (NSPanel)                          │
│   ├── CollapsedPillView (状态指示)                │
│   └── 展开视图                                    │
│       ├── SessionListView (会话卡片)              │
│       ├── PermissionApprovalView (权限审批)        │
│       ├── QuestionAnswerView (问题回答)            │
│       └── PlanReviewView (计划审查)                │
│                                                  │
│   SessionManager ← Unix Socket ← di-bridge      │
│   AudioEngine (8-bit 音效合成)                    │
│   ZeroConfigManager (自动配置 Agent)              │
└─────────────────────────────────────────────────┘

Agent hook 触发 → di-bridge 编码消息 → Unix Socket → SessionManager
```

**核心组件：**

- **`XIsland`** — 主应用。SwiftUI 视图托管在 `NSPanel` 中，实现浮动灵动岛 UI
- **`DIBridge`** — 轻量 CLI 工具，由 Agent hook 调用。读取 stdin JSON，编码为 `DIMessage`，通过 Unix Socket 发送
- **`DIShared`** — 共享协议定义（`DIMessage`、Socket 配置）

## 项目结构

```
Sources/
├── DIShared/          # 共享协议与 Socket 配置
│   └── Protocol.swift
├── DIBridge/          # Bridge CLI 工具
│   └── DIBridge.swift
└── DynamicIsland/     # 主应用
    ├── XIslandApp.swift
    ├── AppDelegate.swift
    ├── NotchWindow.swift
    ├── Models/
    │   ├── AgentSession.swift
    │   ├── AgentType.swift
    │   ├── ToolEvent.swift
    │   ├── MuteRule.swift
    │   └── QuotaInfo.swift
    ├── Managers/
    │   ├── SessionManager.swift
    │   ├── AudioEngine.swift
    │   ├── SocketServer.swift
    │   ├── ZeroConfigManager.swift
    │   ├── TerminalJumpManager.swift
    │   ├── UpdateManager.swift
    │   ├── AppUpdater.swift
    │   ├── L10n.swift
    │   ├── QuotaTracker.swift
    │   └── SSHRemoteManager.swift
    └── Views/
        ├── NotchContentView.swift
        ├── CollapsedPillView.swift
        ├── SessionListView.swift
        ├── ExpandedSessionView.swift
        ├── AgentActivityView.swift
        ├── PermissionApprovalView.swift
        ├── QuestionAnswerView.swift
        ├── PlanReviewView.swift
        └── PreferencesView.swift

Sources/XIslandUITestDriver/     # UI 测试驱动与场景运行器
Tests/
├── TowerIslandTests/            # Swift XCTest 测试
├── Fixtures/                    # 测试数据
└── TestUtilities/               # 共享测试辅助

Scripts/
├── build.sh           # Release 构建 + .app 打包
├── test-all.sh        # 全量测试 (Swift + CLI)
├── test.sh            # 集成测试套件
├── package-dmg.sh     # DMG 打包
└── xisland            # CLI 辅助脚本
```

## 测试

项目包含 Swift XCTest 和 bash 集成测试两套体系：

```bash
# Swift 测试（无需运行 app）
swift test

# 全量 bash 集成测试（需 app 正在运行）
bash Scripts/test-all.sh

# 运行指定模块
bash Scripts/test.sh M1 M15 M17
```

建议启用本地 git hook 强制此流程：

```bash
bash Scripts/install-git-hooks.sh
```

安装后，每次 `git commit` 会自动执行 `bash Scripts/test-all.sh`。

测试模块覆盖：消息编码、会话生命周期、Agent 身份隔离、权限/问题/计划流程、多会话支持、完成音效去重、可配置保留时长等。

## 设置选项

所有设置可在 X Island 设置面板中调整：

| 设置项 | 默认值 | 说明 |
|--------|-------|------|
| 语言 | 自动 | 手动选择语言（自动/中文/English/한국어/日本語/Français） |
| 自动模式 | 关闭 | 自动批准所有权限、问题和计划审查 |
| 自动收起延迟 | 3 秒 | 交互完成后面板保持展开的时间 |
| 完成会话显示 | 2 分钟 | 已完成的会话保留多久（10秒–5分钟或永不消失） |
| 智能抑制 | 开启 | Agent 终端聚焦时不自动展开 |
| 面板宽度 | 420px | 展开时的面板宽度（320–600，步长 20） |
| 面板最大高度 | 480px | 面板列表最大高度（320–700，步长 20） |
| 声音 | 开启 | 总声音开关 |
| 音量 | 1.0 | 音效音量滑动条 |
| 定时勿扰 | 关闭 | 基于时间的自动静音，可设置起止时间 |
| 静音规则 | 无 | 基于正则表达式的按事件静音规则 |
| 事件音效 | 按事件 | 可单独开关每种事件的音效 |

## 工作原理

1. **零配置启动**：启动时自动扫描已安装的 Agent，在其配置文件中注入轻量 hook
2. **Hook → Bridge → Socket**：Agent 事件触发（工具调用、权限请求、任务完成）时，hook 调用 `di-bridge`，通过 Unix Socket 发送结构化消息
3. **实时 UI**：主应用通过 `SocketServer` 接收消息，更新 `SessionManager`，SwiftUI 视图即时响应
4. **交互响应**：权限和问题场景下，bridge 进程保持存活等待用户响应，然后将结果写回 stdout 供 Agent 消费

## 致谢

本项目由 Meteorkid 在开源项目 Tower Island（https://github.com/g535879/TowerIsland）基础上接管、重构并持续演进。

致谢原作者：guyubin、leeekyrie（Kunyang Lee）、greatbean/g535879。

上游项目最后更新于 2026-04-16；本仓库自 2026-05-15 起由 Meteorkid 接管。

## 反馈

发现 Bug、想要新功能，或者只是想聊两句？[提一个 Issue](https://github.com/Meteorkid/XIsland/issues)。每一条我都会看。

## 许可证

本项目**按内容类型分层授权**，不同部分适用不同条款：

| 内容 | 许可 | 说明 |
|---|---|---|
| **源代码**<br>`Sources/`、`Scripts/`、`Tests/`、`Package.swift` | 源码可用 — 非商业 | 可阅读、本机运行、学习研究；禁止商用、复制、分叉与再分发。原 MIT，2026-08 起调整 |
| **美术资产**<br>`Assets/`、应用图标、截图、演示视频 | 保留所有权利 | **不随源代码授权**。二次开发必须重绘全部视觉资产 |
| **品牌标识**<br>X Island / XIsland 名称与图标 | 保留所有权利 | 衍生作品必须改名，禁止使用近似名称与近似图标 |
| **音效** | 保留所有权利 | 由程序实时合成，不得单独提取为素材使用 |
| **上游材料**<br>`Sources/TowerIsland/` | MIT | 版权归 Tower Island 原作者，本协议不覆盖 |

**一句话：代码可以读，品牌和视觉不能带走。**

官方构建提供 **7 天完整试用**，**¥12.9 买断**（永久授权）：在软件内输入激活码即可激活，同一激活码最多绑定 **3 台设备**、可解绑换机，签名离线租约最长 7 天。试用或授权到期后软件锁定主要功能，但保留本地数据与激活入口。¥12.9 支付的是官方构建的激活与支持，不包含上述分层许可之外的源码、再分发或商业使用权；上游 MIT 材料仍按 MIT 授权。

完整条款：[`LICENSE`](LICENSE) ｜ 资产细则：[`Assets/LICENSE`](Assets/LICENSE) ｜ 品牌规则：[`TRADEMARK.md`](TRADEMARK.md)

商业授权、定制开发、侵权举报：meteor@stu.gpnu.edu.cn

