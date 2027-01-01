[English](README.md) · 简体中文

<img src="Assets/app-icon.png" width="82" alt="X Island 应用图标">

# X Island

在 Mac 屏幕顶部跟踪多个 AI 编程任务。点开一条会话，查看它刚改了什么、正在等谁确认，或者把下一条指令回到原来的聊天。鼠标离开后，小岛可以自动收起。

**[下载 3.2.1](https://github.com/Meteorkid/XIsland/releases/download/v3.2.1/XIsland-3.2.1.dmg)** · [版本说明与校验码](docs/releases/3.2.1.md) · [完整使用手册](docs/guide/zh.md) · [按客户端查接入](#接入目录) · [官网](https://www.imagentx.top/zh/products/xisland) · [社区](https://www.imagentx.top/zh/products/xisland/community)

**Apple Silicon · macOS 14 及以上 · 7 天试用**　正式版使用长期自签名证书，未经 Apple 公证。首次打开前请先核对下载来源和 SHA-256。本项目由 Meteorkid 维护，官方渠道为本仓库与 `imagentx.top`，与 `xisland.app` 等同名项目无关。

## 在同一个面板里完成三件事

| 先看哪些任务需要你 | 再核对要批准的变更 | 最后继续原对话 |
| --- | --- | --- |
| <img src="Assets/screenshots/3.0-two-tasks.png" width="280" alt="两条任务时，回复区紧跟最后一张卡片"> | <img src="Assets/screenshots/3.0-map-expanded.png" width="300" alt="上下文地图按新建、修改和删除汇总，当前待审批组已展开"> | <img src="Assets/screenshots/3.0-direct.png" width="300" alt="快捷回复显示目标软件、标题、会话末六位和发送操作"> |
| 用吉祥物区分客户端和聊天，点开查看工具、子任务与最后回复。 | 按类型筛选文件，展开任务和计划，查看差异后再决定。 | 核对会话编号。能直发时等客户端回执，否则复制或定位后手动发送。 |

以上是使用示例数据的 macOS 原生界面。第一张为隔离候选窗口，其余为组件渲染。另可观看[早期工作流演示](https://github.com/Meteorkid/XIsland/releases/download/v2.0.16/XIsland-AgentFlow-demo.mp4)。

## 第一次使用

1. 从 [GitHub Releases](https://github.com/Meteorkid/XIsland/releases/latest) 下载 DMG，核对摘要后将 **X Island.app** 拖入「应用程序」。从菜单栏打开设置。已激活的用户可沿用原授权。
2. 打开 **设置 → 代理 → 软件接入与授权 → 查看与处理**。选择要用的软件。支持自动配置时点「自动完成配置」，需要插件或连接器时查看该行步骤。
3. 到原客户端审阅相关命令、启用插件或确认信任。以 [Codex](docs/compatibility/codex-setup.md) 为例，在支持的 CLI 里用 `/hooks` 检查本机 X Island 命令。无需把密码或密钥发给任何人。
4. 在原客户端开一个新任务，例如「只回复 XI-OK-01，不调用工具」。小岛应出现对应会话。点开核对标题和最后结果。普通模型调用可能消耗账号额度。
5. 若没有活动，先做[接入体检](#接入体检)，再按提示重试。任务到达和审批地图连接分别判断。

也可以用 Homebrew 安装。已安装的用户可将第二行的 `install` 改为 `upgrade`。

```bash
brew tap meteorkid/tap
brew install --cask meteorkid/tap/x-island
```

[官方 Cask](https://github.com/Meteorkid/homebrew-tap/blob/main/Casks/x-island.rb) · [安装、更新、权限与回退](docs/guide/zh.md#install)

## 更新到 3.2.1

从菜单栏选择「检查更新」，或打开 **设置 → 关于**，点一次「更新至 3.2.1 并重启」即可。从 3.2.0 起默认会在后台下载并验签，还可选开启「空闲时自动安装」。若旧版无法联网，可[直接下载 3.2.1](https://github.com/Meteorkid/XIsland/releases/download/v3.2.1/XIsland-3.2.1.dmg)，安装前核对[校验值](docs/releases/3.2.1.md#checksums)。[详细更新](docs/releases/3.2.1.md) · [使用说明](docs/guide/zh.md#install)

## 3.2.1 的变化

- **修复 Android 局域网扫码连接被 Mixed Content 拦截（`1.0.0-debug.7`，`versionCode=8`）**：Android 本地资产壳（`https://appassets.androidplatform.net`）仅对内网、loopback、Tailscale（`100.64.0.0/10`）、链路本地、`.local` 及 IPv6 ULA/链路本地地址放行局域网 `http://` / `ws://` 配对；公网明文地址继续拦截。
- **支持 `debug.6` 应用内自动升级**：同步上传 Ed25519 签名的 `XIsland-Companion-Android.manifest.json` / `.sig`（同调试证书，保留配对直接覆盖升级）。
- **同步内嵌 PWA（`sw.js` `xisland-pwa-v14`）**：Mac 端重打包同步包含上述 `bridge-v2.mjs` / `app.js` 修复。

[详细更新与已知限制](docs/releases/3.2.1.md) · [历次更新](CHANGELOG.md) · [手机查看端说明](companion-48h/README.md)

## 3.0.0 的变化

- **接入体检**列出命令是否齐全、配置是否读得出、WorkBuddy 是否启用重复插件。「已配置」和「已收到任务」分别显示。
- **快捷回复**为符合条件的 WorkBuddy 原会话增加直发，Cursor 增加默认关闭的 18 秒回复窗口。同名会话的草稿按各自身份保留。
- **面板自适应高度**同时考虑任务数和正文。隔离实测的两条短任务从 688 点缩至 429 点，回复框上方间距降至 12 点。长列表保留滚动。
- **客户端适配**新增独立 Grok 终端，区分共享 Copilot 和旧版 Local，修复仅安装 Cursor CLI 时漏识别，以及 WorkBuddy 重复加载导致同一轮重复显示的问题。

[详细更新与已知限制](docs/releases/3.0.0.md) · [历次更新](CHANGELOG.md) · [本机固定响应验收](docs/compatibility/offline-acceptance-2026-12-26.md)

## 接入体检

在接入窗口底部点击「接入体检」。检查只读取配置。示例中的 WorkBuddy 有两个观察插件，TRAE 有一组命令差异，Codex 等待用户信任。点「去查看」定位对应条目，处理后点「再次体检」。

<img src="Assets/screenshots/3.0-zh-health-dark.png" width="540" alt="接入体检示例，展示 WorkBuddy 插件、TRAE 命令预览、Codex 信任与已核对的配置">

| 看到的状态或现象 | 下一步 |
| --- | --- |
| 已核对命令，仍没有任务 | 检查实际用户目录，重新加载客户端，开一条带新标记的任务。 |
| 任务待验证 | 已看到地图连接。再触发一次任务活动。豆包工作需要调用 `xisland_activity`。 |
| 地图待验证 | 任务已收到。需要地图时再确认 MCP 配置和客户端授权。 |
| 命令数或插件数有差异 | 先确认是否做过有意删减，核对保留的第三方命令、发行版及接收地址。 |
| 只有「复制」或「复制并打开」 | 直接发送需要当前原会话的证据。手动粘贴前核对目标，已发出但缺回执时先查原聊天。 |

## 功能与组件索引

| 想做什么 | 去哪里 | 能做什么 |
| --- | --- | --- |
| 同时看多个会话 | [小岛与会话列表](docs/guide/zh.md#island) | 最近任务、吉祥物、滚动文字、工具详情、子任务、搜索、分组和精确跳转 |
| 继续上一轮 | [快捷回复](docs/guide/zh.md#reply) | 区分发送与复制，编辑常用短语，确认回执，保留未确认的草稿 |
| 审查风险操作 | [审批、问答与计划](docs/guide/zh.md#decide) | 对照参数与文件预览，按所用客户端支持的方式做决定 |
| 阅读项目结构 | [上下文地图与 MCP](docs/guide/zh.md#map) | 原因与范围、变更类型筛选、批注、快照对比、保留或撤回提议节点 |
| 调整面板手感 | [通用、权限、显示](docs/guide/zh.md#appearance) | 自动收起、面板宽高、主题、果冻动效、触感、摘要和隐私授权 |
| 切换设备或工作区 | [联动与远端](docs/guide/zh.md#links) | X Nook 横滑切换、SSH 隧道、配额、伴端预览与连接边界 |
| 减少打扰 | [声音、通知与自动化](docs/guide/zh.md#alerts) | 事件音效、静默规则、系统通知、推送、离开提醒和防休眠 |
| 验收与复盘 | [历史、审批记录与统计](docs/guide/zh.md#records) | 搜索和导出、记录校验、用量趋势、保留期、诊断与授权状态 |
| 了解实现 | [组件与数据流](docs/guide/components.md) | macOS 应用、桥接程序、共享协议、更新验证器、编辑器与手机端的边界 |

## 接入目录

3.2.1 提供 **32 个客户端入口**。表中列出实现范围。仅观察的来源在原客户端处理审批。全部入口都可起草回复，直接发送还要核对原会话、最新回合和投递通道。点击名称可查看配置、授权、验证和重试步骤。

[逐项能力和实测状态](docs/compatibility/client-capabilities.md) · [让 Agent 帮忙配置](docs/compatibility/llm-setup-prompts.md) · [回复通道和限制](docs/compatibility/quick-reply.md) · [排查手册](docs/guide/zh.md#trouble)

| 客户端与独立指南 | 接入方式 | 可处理的请求 | 续聊 |
| --- | --- | --- | --- |
| [Claude Code CLI](docs/compatibility/claude-code-setup.md) | 用户级 hooks，支持自定义目录 | 权限、改参、会话规则、问答、计划 | 核验后直发 |
| [Codex CLI / 桌面核心](docs/compatibility/codex-setup.md) | 按 CODEX_HOME 核对信任 | 允许、拒绝并说明或交回 | 核验后直发 |
| [Gemini CLI](docs/compatibility/gemini-cli-setup.md) | 用户 settings.json | 仅观察 | 复制 |
| [Antigravity App / CLI / IDE](docs/compatibility/antigravity-setup.md) | 全局 hooks，按调用标识配对 | 仅观察 | 复制 |
| [Cursor CLI / IDE](docs/compatibility/cursor-setup.md) | 用户 hooks，项目范围单验 | 拒绝或交回原生 | 可选，18 秒 |
| [Grok Terminal UI](docs/compatibility/grok-terminal-setup.md) | 独立终端 hooks，不与窗口混用 | 仅观察 | 复制 |
| [TRAE CN / 国际版](docs/integrations/trae-hooks.md) | 分发行版核对六类事件 | 仅观察 | 复制 |
| [豆包工作](docs/compatibility/doubao-work-setup.md) | 手动导入本机 STDIO 连接器 | 仅观察 | 复制 |
| [Muse 桌面版](docs/compatibility/muse-setup.md) | 手动开启本机文件报告，实验性 | 仅观察 | 复制 |
| [OpenCode](docs/compatibility/opencode-setup.md) | 实例内插件 | 允许、拒绝、问答 | 临时通道 |
| [Factory Droid](docs/compatibility/droid-setup.md) | 优先 .factory/hooks.json | 仅观察 | 复制 |
| [Qoder CLI / Qoder CN CLI](docs/compatibility/qoder-setup.md) | 分开核对国际和中国版配置 | 权限、拒绝理由、计划 | 复制 |
| [VS Code Copilot Local](docs/compatibility/vscode-copilot-setup.md) | 旧 Local 会话，按编辑器版本核对 | 仅观察 | 复制 |
| [CodeBuddy Code CLI](docs/compatibility/codebuddy-code-setup.md) | CLI 用户 hooks，10 类事件 | 仅观察 | 复制 |
| [WorkBuddy 桌面端 / 随包 CLI](docs/compatibility/workbuddy-setup.md) | 导出并启用观察插件，直发需随包 CLI | 仅观察 | 核验后直发 |
| [Qwen Code](docs/compatibility/qwen-setup.md) | 用户配置文件与计划事件 | 权限、拒绝理由、计划 | 复制 |
| [Kimi Code CLI](docs/compatibility/kimi-setup.md) | Node 与 Python 路径分别核对 | 仅观察 | 复制 |
| [DeepSeek-TUI / Codewhale](docs/compatibility/codewhale-setup.md) | 限定版本的 Codewhale hooks | 仅观察 | 复制 |
| [Kiro CLI V3](docs/compatibility/kiro-setup.md) | 导出 CLI V3 观察配置 | 仅观察 | 复制 |
| [Amp](docs/compatibility/amp-setup.md) | TypeScript 插件 | 仅观察 | 复制 |
| [Pi](docs/compatibility/pi-setup.md) | 扩展，支持 PI_CODING_AGENT_DIR | 仅观察 | 复制 |
| [Kilo Code CLI / VS Code](docs/compatibility/kilo-setup.md) | 独立插件标识和会话前缀 | 仅观察 | 复制 |
| [Hermes Agent](docs/compatibility/hermes-setup.md) | 导出 Python 插件，手动启用 | 仅观察 | 复制 |
| [Aider](docs/compatibility/aider-setup.md) | 显式启动 xisland-aider | 仅观察 | 复制 |
| [Devin CLI / Desktop](docs/compatibility/devin-setup.md) | 独立客户端配置 | 允许、拒绝 | 复制 |
| [Tabnine CLI](docs/compatibility/tabnine-setup.md) | 旧版 CLI，按安装版本确认 | 仅观察 | 复制 |
| [Sourcegraph Cody](docs/compatibility/cody-setup.md) | 显式 JSON-RPC stdio 包装器 | 仅观察 | 复制 |
| [Cline VS Code](docs/compatibility/cline-setup.md) | 用户级事件脚本 | 仅观察 | 复制 |
| [GitHub Copilot（VS Code / CLI）](docs/compatibility/copilot-cli-setup.md) | 共享个人 hooks，支持 COPILOT_HOME | 仅观察 | 复制 |
| [PearAI](docs/compatibility/pearai-setup.md) | 可选 VS Code 扩展，默认关闭 | 仅观察 | 复制 |
| [Zed 外部 Agent](docs/compatibility/zed-setup.md) | 显式选择外部 ACP | 仅观察 | 复制 |
| [JetBrains AI Assistant 外部 Agent](docs/compatibility/jetbrains-ai-setup.md) | 显式选择外部 ACP | 仅观察 | 复制 |

[GLM](docs/compatibility/glm-setup.md) 按实际承载模型的客户端接入。Grok Build 的智能体窗口与 Grok 终端分开处理。Windsurf、Continue、Roo Code 和 Amazon Q 的旧记录可在[历史路线说明](docs/compatibility/README.md)中查询。Windows、手机、手表与浏览器伴端的验证范围见[组件手册](docs/guide/components.md#platforms)。

## 本地数据与源码构建

常规任务通过本机桥接和 Unix socket 传递。开启远程摘要、第三方推送、SSH 或设备广播前，请看[数据流和关闭方法](docs/guide/zh.md#privacy)。手动执行 `xisland upgrade` 需要随包 CLI、已登录的 GitHub CLI 与标准应用路径。普通用户也可直接从「关于」检查更新。

使用 macOS 14+ 和 Xcode 16+ 的 Swift 6 工具链，在仓库根目录执行以下命令即可构建并测试。正式打包另需授权服务公钥、更新签名密钥及固定发行身份。详见[构建与测试](docs/guide/components.md#build)。

```bash
scratch="$(mktemp -d)"
swift build --scratch-path "$scratch"
swift test --scratch-path "$scratch"
bash Scripts/run-quality-gates.sh
```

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
