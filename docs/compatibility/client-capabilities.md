# X Island 客户端能力矩阵

核对日期 2026-12-26。适用平台 macOS。基于 2.5.2 的未发布适配，共 32 个客户端入口。原生列沿用 12 月 16 日的历史证据，12 月 26 日补测项在各行单列。GLM 是模型来源，Muse 文件上报为实验功能。

## 如何读这张表

- **公开依据**按覆盖程度区分。直接表示官方文档或源码说明了使用的接口。部分表示只覆盖某版、某一端或部分字段。间接表示只找到平台或标准协议，缺少客户端专属事件合同。
- **本轮原生**记录当前证据。仅版本表示只调用版本或帮助命令。仅发现表示客户端已列出配置。仅生命周期表示收到了真实的开始、结束事件。本地实读表示客户端用本机固定响应执行了真实文件读取。随包 CLI 实读不证明桌面窗口已同步。待信任、超时、待实测都没有通过本轮活动验收。
- **岛上操作**表示已有代码和回归用例。原客户端仍可能要求确认。仅观察包括只显示等待状态的入口。
- **[快捷回复](quick-reply.md)** 列出当前源码支持的最高能力。直发需要当前会话的有效回执通道。缺少通道时只提供复制或精确跳转。本轮原生一栏仍指活动验收，续聊证据见快捷回复说明。
- 「已接入」要求收到匹配当前接入定义的活动。安装、写文件、导出插件、信任命令各自只证明一个步骤。没有一项据此认定为全版本、全功能兼容。

[12 月 26 日离线验证](offline-acceptance-2026-12-26.md) · [早期验证记录](validation-2026-12-13.md) · [机器可读清单](client-capabilities.json) · [历史接入记录](README.md)

| 客户端与指南 | 接入方式 | 岛上操作 | 快捷回复 | 公开依据 | 本轮原生 |
| --- | --- | --- | --- | --- | --- |
| [Claude Code CLI](claude-code-setup.md) | 原生 hooks · settings.json，支持 CLAUDE_CONFIG_DIR | 允许、拒绝、拒绝理由、修改参数、本会话规则、结束本轮、问答、计划审查 | 原会话发送 | 直接 | 本地实读 |
| [Codex CLI / 桌面核心](codex-setup.md) | 原生 hooks · hooks.json，支持 CODEX_HOME | 允许、拒绝、拒绝理由、交回原生 | 原会话发送 | 直接 | 仅发现 |
| [Gemini CLI](gemini-cli-setup.md) | 原生 hooks · 用户 settings.json，仅观察 | 仅观察 | 复制 | 直接 | 待信任 |
| [Antigravity App / CLI / IDE](antigravity-setup.md) | 原生 hooks · 全局 config/hooks.json，按调用标识关联 | 仅观察 | 复制 | 直接 | 待实测 |
| [Cursor CLI / IDE](cursor-setup.md) | 原生 hooks · Cursor CLI 与编辑器共用用户级入口，项目加载另验 | 拒绝、交回原生 | 原会话发送 | 部分 | 仅版本 |
| [Grok Terminal UI](grok-terminal-setup.md) | 原生 hooks · ~/.grok/hooks/xisland.json | 仅观察 | 复制 | 直接 | 待实测 |
| [TRAE CN / 国际版](../integrations/trae-hooks.md) | 原生 hooks · 按发行版分别准备目录，专用观察适配器 | 仅观察 | 复制 | 部分 | 待实测 |
| [豆包工作](doubao-work-setup.md) | MCP 连接器 · 本地电脑模式，手动导入 STDIO 连接器 | 仅观察 | 复制 | 间接 | 待实测 |
| [Muse 桌面版](muse-setup.md) | 本机文件上报 · 用户主动开启后，按任务编号与序号观察独立 JSON 报告 | 仅观察 | 复制 | 间接 | 仅识别应用 |
| [OpenCode](opencode-setup.md) | 插件 · 专用插件，关联实例和请求 ID | 允许、拒绝、问答 | 原会话发送 | 直接 | 待实测 |
| [Factory Droid](droid-setup.md) | 原生 hooks · 优先 .factory/hooks.json，兼容已有 settings.json | 仅观察 | 复制 | 直接 | 待实测 |
| [Qoder CLI / Qoder CN CLI](qoder-setup.md) | 原生 hooks · 按已安装发行版合并 settings.json，支持 QODERCN_CONFIG_DIR | 允许、拒绝、拒绝理由、计划审查 | 复制 | 直接 | 待实测 |
| [VS Code Copilot Local](vscode-copilot-setup.md) | 原生 hooks · VS Code Local，内置扩展仅识别和引导 | 仅观察 | 复制 | 直接 | 待实测 |
| [CodeBuddy Code CLI](codebuddy-code-setup.md) | 原生 hooks · 用户 settings.json，固定十类观察事件 | 仅观察 | 复制 | 部分 | 待实测 |
| [WorkBuddy 桌面端 / 随包 CLI](workbuddy-setup.md) | 插件 · 导出后由用户导入并启用观察插件 | 仅观察 | 原会话发送 | 部分 | 随包 CLI 实读 |
| [Qwen Code](qwen-setup.md) | 原生 hooks · 用户 settings.json，独立的权限与计划入口 | 允许、拒绝、拒绝理由、计划审查 | 复制 | 直接 | 本地实读 |
| [Kimi Code CLI](kimi-setup.md) | 原生 hooks · 按运行时解析，Node 入口支持 KIMI_CODE_HOME | 仅观察 | 复制 | 直接 | 待实测 |
| [DeepSeek-TUI / Codewhale](codewhale-setup.md) | 原生 hooks · 仅固定版本 Codewhale 原生 hooks | 仅观察 | 复制 | 部分 | 待实测 |
| [Kiro CLI V3](kiro-setup.md) | 原生 hooks · 按 2.31.0 的 CLI V3 格式导出观察配置 | 仅观察 | 复制 | 直接 | 待实测 |
| [Amp](amp-setup.md) | 插件 · TypeScript 观察插件 | 仅观察 | 复制 | 直接 | 待实测 |
| [Pi](pi-setup.md) | 扩展 · TypeScript 扩展，支持 PI_CODING_AGENT_DIR | 仅观察 | 复制 | 直接 | 本地实读 |
| [Kilo Code CLI / VS Code](kilo-setup.md) | 插件 · Kilo 专用插件标识及独立会话前缀 | 仅观察 | 复制 | 直接 | 待实测 |
| [Hermes Agent](hermes-setup.md) | 插件 · 导出 Python 插件，需要用户自行启用 | 仅观察 | 复制 | 直接 | 待实测 |
| [Aider](aider-setup.md) | 进程通知 · 显式 xisland-aider 包装器，按进程区分 | 仅观察 | 复制 | 直接 | 超时 |
| [Devin CLI / Desktop](devin-setup.md) | 原生 hooks · 独立配置及 approve / block 决定 | 允许、拒绝 | 复制 | 直接 | 待实测 |
| [Tabnine CLI](tabnine-setup.md) | 原生 hooks · 旧版 agent/settings.json，毫秒超时 | 仅观察 | 复制 | 部分 | 待实测 |
| [Sourcegraph Cody](cody-setup.md) | JSON-RPC 代理 · 显式包装 @sourcegraph/cody 5.5.26 的 JSON-RPC stdio | 仅观察 | 复制 | 部分 | 待实测 |
| [Cline VS Code](cline-setup.md) | 原生 hooks · VS Code 扩展的用户级事件脚本 | 仅观察 | 复制 | 部分 | 待实测 |
| [GitHub Copilot（VS Code / CLI）](copilot-cli-setup.md) | 原生 hooks · 共享 ~/.copilot/hooks/xisland.json 或 COPILOT_HOME 下对应文件 | 仅观察 | 复制 | 直接 | 待实测 |
| [PearAI](pearai-setup.md) | 扩展 · 默认关闭的配套 VS Code 观察扩展 | 仅观察 | 复制 | 部分 | 待实测 |
| [Zed 外部 Agent](zed-setup.md) | ACP 代理 · 显式选择外部 ACP 包装器 | 仅观察 | 复制 | 直接 | 待实测 |
| [JetBrains AI Assistant 外部 Agent](jetbrains-ai-setup.md) | ACP 代理 · 显式选择外部 ACP 包装器 | 仅观察 | 复制 | 直接 | 待实测 |

## 逐项依据与验收

信号列出 X Island 实际配置的事件或插件与包装器的代表性消息。多运行时按各自的指南拆分。

### Claude Code CLI

用户级命令 hooks 提供权限决定、单题问答和生命周期事件。 [code.claude.com](https://code.claude.com/docs/en/hooks) · [code.claude.com](https://code.claude.com/docs/en/env-vars)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure`、`PermissionRequest`、`Notification`、`Stop`、`SessionEnd`、`SubagentStart`、`SubagentStop`、`PreCompact`
- **已有证据**　12 月 26 日用 2.1.334 和独立 CLAUDE_CONFIG_DIR 实测文件读取、单次允许、带理由拒绝。双会话只向 A 续聊，隔离接收器重启后状态恢复且收到新任务。
- **限制**　本机固定响应。未连接线上模型，未验证全部权限模式、桌面插件、问答和计划决定。
- **下一步**　单独验证交互式终端的问答、计划审查和客户端前台同步。
- **回归**　`QuickReplyTests`、`QuickReplyTransportTests`、`ClaudeLifecycleIdentityTests`、`ClaudePlanReviewTests`、`DIBridgeQuestionResponseTests`、`NativeTurnEndedTests`、`PermissionQueueTests`、`IntegrationSetupManagerTests`、`VerifiedReplyTests`

### Codex CLI / 桌面核心

PermissionRequest 与 PreToolUse 使用不同响应。允许或拒绝可决定请求，空对象交回原生流程。 [learn.chatgpt.com](https://learn.chatgpt.com/docs/hooks) · [github.com](https://github.com/openai/codex/blob/main/codex-rs/hooks/schema/generated/permission-request.command.input.schema.json)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PermissionRequest`、`Stop`、`SessionEnd`、`SubagentStart`、`SubagentStop`、`Interrupt`、`PreCompact`、`PostCompact`
- **已有证据**　12 月 26 日用 CLI 0.177.3 和桌面内置 0.180.0-alpha.5.1 分别在独立目录发现 12 条命令，均未授予信任。合成审批通过真实桥接进程、SocketServer 与 SessionManager 往返，覆盖批准、带理由拒绝、交回和错目录回退。2.3.7 曾在用户确认后收到真实 CLI 回显。 两套核心各用本机固定响应实测两条独立线程，view_image 回传与测试图逐字节相同，原会话续聊一次。完成事件来自隔离回放。
- **限制**　未改用户信任，未验证真实 Codex 消费这三种决定。桌面端未单独验收。
- **下一步**　人工核对信任后，触发无副作用的需确认操作，分别验证允许、带理由拒绝、交回和断连。
- **回归**　`QuickReplyTests`、`QuickReplyTransportTests`、`CodexHookTrustProbeTests`、`CodexLifecycleStateTests`、`CodexLifecycleIdentityTests`、`DIBridgeQuestionResponseTests`、`PermissionQueueTests`、`IntegrationSetupRecoveryTests`、`VerifiedReplyTests`

### Gemini CLI

BeforeTool、AfterTool 使用工具专属字段，AfterAgent 可重试，时间单位是毫秒。 [geminicli.com](https://geminicli.com/docs/hooks/reference/)

- **信号**　`SessionStart`、`BeforeAgent`、`BeforeTool`、`AfterTool`、`Notification`、`AfterAgent`、`SessionEnd`、`PreCompress`
- **已有证据**　本轮官方 0.73.0 在新建目录要求工作区信任并退出，退出码 55。编译桥接已单独验证结构化错误。
- **限制**　未授予工作区信任。未收到真实客户端事件，没有证明加载成功或审批可用。
- **下一步**　由使用者自行决定是否信任测试工作区，再核对 BeforeTool、AfterTool 和关闭事件。
- **回归**　`NativeHookProfileTests`、`NativeHookPipelineTests`、`NativeHookBoundaryTests`

### Antigravity App / CLI / IDE

命名 hooks 组使用独立字段与调用标识。 [antigravity.google](https://antigravity.google/docs/hooks)

- **信号**　`SessionStart`、`PreInvocation`、`PreToolUse`、`PostToolUse`、`Stop`
- **已有证据**　历史 App 2.13.0 停在登录页。12 月 26 日核对 App 2.43.0 安装信息，未做受控任务验收。
- **限制**　桌面、agy 和 IDE 分别验收。没有审批回传证据。
- **下一步**　登录后在各端分别执行两次并发只读调用，以调用标识匹配前后事件。
- **回归**　`AntigravityHookConfigurationTests`、`AntigravityHookAdapterTests`

### Cursor CLI / IDE

Grok Build 的 Agents Window 沿用 .cursor/hooks.json，Terminal UI 另用 .grok/hooks/*.json。两者不可互换。 [docs.grok.com](https://docs.grok.com/build/agents-window/hooks) · [docs.grok.com](https://docs.grok.com/build/features/hooks) · [cursor.com](https://cursor.com/docs/hooks) · [forum.cursor.com](https://forum.cursor.com/t/cursor-cli-2026-11-05-macos-user-level-cursor-hooks-json-is-never-loaded-project-level-cursor-hooks-json-works/177989/7)

- **信号**　`sessionStart`、`beforeSubmitPrompt`、`preToolUse`、`postToolUse`、`postToolUseFailure`、`afterAgentResponse`、`stop`、`preCompact`、`sessionEnd`、`beforeShellExecution`、`beforeMCPExecution`
- **已有证据**　2.3.7 曾通过 CLI 2026.11.05-86047df 项目信任和真实 Ask 上报。本机 CLI 2026.12.02-8b70b6c 仅核对版本与命令入口。 12 月 26 日补测独立 cursor-agent、指向它的 agent 链接及编辑器共存识别。 同回合单次回复、错会话、错代次、超时、无回执保留草稿已做离线回归。
- **限制**　窗口版与独立 Grok Terminal UI 分开。CLI 隔离配置未登录，stop 续聊默认关闭，目前只有协议和状态机测试，未取得真实提示回执。
- **下一步**　先测仅用户级 hooks，再用隔离项目复核 Shell、MCP 的拒绝及交回。
- **回归**　`CursorHookAdapterTests`、`PermissionQueueTests`、`IntegrationSetupDiscoveryTests`、`IntegrationSetupManagerTests`、`CursorReplyTests`、`IntegrationHealthTests`

### Grok Terminal UI

独立终端使用 PascalCase 事件和 camelCase 载荷，与 Agents Window 分开配置。 [docs.grok.com](https://docs.grok.com/build/features/hooks) · [docs.grok.com](https://docs.grok.com/build/agents-window/hooks)

- **信号**　`SessionStart`、`SessionEnd`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure`、`PermissionDenied`、`Stop`、`StopFailure`、`Notification`、`SubagentStart`、`SubagentStop`、`PreCompact`、`PostCompact`
- **已有证据**　12 月 26 日验证配置往返、继承副本过滤、会话与工具归属、压缩开始和结束、最终完成。编译桥接回放 14 种事件。
- **限制**　本机没有可用的 grok 终端，未实测真实任务。只观察，不接管审批。
- **下一步**　在独立的 Grok 终端确认命令，运行两条不同标记的只读任务，核对是否与 Agents Window 重复。
- **回归**　`GrokTerminalHookTests`、`NativeHookProfileTests`、`IntegrationHealthTests`

### TRAE CN / 国际版

CN 的配置参考列出六类项目事件。国际版同名页面未取得可比的完整事件正文。 [docs.trae.cn](https://docs.trae.cn/ide_hook-configuration-reference) · [docs.trae.ai](https://docs.trae.ai/ide/hook-configuration-reference)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`Stop`、`Notification`
- **已有证据**　2.3.7 与 TRAE CN 3.4.25 曾完成原生启用与会话上报。3.4.28 补验了同一 Read 的前后事件及接入状态。国际版 3.5.87 等待登录。
- **限制**　本轮未重跑。品牌行不能证明两版都可用。内置六事件没有审批决定，Solo 单独核实。
- **下一步**　两版各自启用项目 Hooks，发不同标记任务，核对接收端及只读工具的前后记录。
- **回归**　`TraeHookAdapterTests`、`EditionHookFilesTests`

### 豆包工作

可查到豆包开放平台插件说明和 MCP 传输规范，未找到豆包工作公开的全局任务 hooks 合同。 [open.doubao.com](https://open.doubao.com/apps-plugin/docs/overview/introduction) · [modelcontextprotocol.io](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)

- **信号**　`initialize`、`tools/list`、`tools/call`、`xisland_activity`
- **已有证据**　2.3.7 曾完成桌面导入和显式活动实测。 12 月 26 日补测连接器握手不计为任务，重复握手不覆盖已有活动时间。
- **限制**　仅显示调用工具时上报的活动。静默、云电脑、完整任务结束与审批都不由连接器推断。
- **下一步**　重新导入后显式调用 xisland_activity 并核对唯一标记，闲置期间不应出现完成。
- **回归**　`DoubaoWorkConnectorConfigurationTests`、`DoubaoWorkMCPTests`、`IntegrationSetupManagerTests`

### Muse 桌面版

Meta 说明桌面应用可按用户要求处理 Mac 文件。Muse Code 的命令行 hooks 是另一种产品接口。以下文件格式由 X Island 自行定义。 [www.meta.com](https://www.meta.com/help/superintelligence/1126304576638594/) · [www.meta.com](https://www.meta.com/help/superintelligence/1687253048996149/) · [dev.meta.ai](https://dev.meta.ai/docs/muse-code/extending)

- **信号**　`running`、`waiting`、`approval`、`completed`、`failed`
- **已有证据**　本机 LaunchServices 确认 Muse 16.1（com.meta.endo）。临时文件验证了状态映射、去重、停用、后台排队及历史恢复。人工验收窗口内未收到指定文件。
- **限制**　报告不能证明写入者身份。未验证 Muse 真实写回，无全局任务订阅、对话级跳转、权限决定或答案回传。
- **下一步**　在 Muse 中确认一项可写本机文件的任务，核对测试报告、后续状态和实际结果。仅识别应用不能证明上报。
- **回归**　`MuseIntegrationTests`、`SessionCheckpointPipelineTests`、`SessionManagerMirrorIsolationTests`

### OpenCode

插件事件与实例 API 提供会话、工具和权限接口，具体问题回传按 SDK 版本验证。 [opencode.ai](https://opencode.ai/docs/plugins/) · [opencode.ai](https://opencode.ai/docs/build/api)

- **信号**　`session.created`、`prompt.submitted`、`tool.started`、`tool.completed`、`permission.asked`、`question.asked`、`interaction.resolved`、`session.idle`、`session.error`、`session.deleted`
- **已有证据**　历史 1.19.3 使用隔离本地模拟模型，验证了原生权限和部分问答。
- **限制**　历史模拟模型不能证明当前实例、远端服务或所有插件版本。
- **下一步**　在新实例逐项复测允许、拒绝和问答，检查原生端已处理时能否撤卡。
- **回归**　`QuickReplyTests`、`QuickReplyTransportTests`、`OpenCodePluginConfigurationTests`、`OpenCodeHookAdapterTests`

### Factory Droid

原生命令 hooks 区分真正完成的工具与未产生结果的调用，不接收 PermissionRequest。 [docs.factory.com](https://docs.factory.com/harness/hooks)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`Notification`、`Stop`、`SessionEnd`、`SubagentStop`、`PreCompact`
- **已有证据**　隔离验证配置位置、通知和子代理结束边界。
- **限制**　没有独立审批入口。失败或取消可能缺少后置事件，不能猜测成功或子代理身份。
- **下一步**　核对客户端实际采用的文件，分别测试读取成功、取消、子代理和显式结束。
- **回归**　`DroidLifecycleBoundaryTests`、`NativeHookProfileTests`、`NativeHookBoundaryTests`

### Qoder CLI / Qoder CN CLI

两套 CLI 均记录了 PermissionRequest、失败工具事件及压缩后的摘要。 [docs.qoder.com](https://docs.qoder.com/cli/hooks) · [docs.qoder.cn](https://docs.qoder.cn/en/cli/hooks-reference)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure`、`PermissionRequest`、`Notification`、`Stop`、`SessionEnd`、`SubagentStart`、`SubagentStop`、`PreCompact`、`PostCompact`
- **已有证据**　本轮编译桥接验证带理由拒绝、手动和自动压缩摘要。
- **限制**　两套 CLI 未分别实测。组织要求本人确认的请求可能直接交回原生。
- **下一步**　在两版各执行一次只读任务、拒绝和压缩，分别核对目录与回执。
- **回归**　`QoderLifecycleIdentityTests`、`EditionHookFilesTests`、`NativeHookBoundaryTests`

### VS Code Copilot Local

VS Code Local hooks 支持命令事件，兼容格式与 Copilot CLI 的字段不同。 [code.visualstudio.com](https://code.visualstudio.com/docs/agent-customization/hooks#existing-local-hooks)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`Stop`、`SubagentStart`、`SubagentStop`、`PreCompact`
- **已有证据**　历史 VS Code 1.110.1 与 Copilot Chat 0.38.2 可选择 Local，停在 GitHub 登录。 12 月 26 日核对 VS Code 1.151.1 内置清单和隔离发现逻辑，未发起会话。
- **限制**　这是旧 Local 独立入口。新版共享 hooks 见 GitHub Copilot（VS Code / CLI）。未使用真实登录状态，未验收 Remote。
- **下一步**　先确认会话类型，分别验证 Local 和新 Copilot 运行时。新运行时应单独核对配置来源及事件去重。
- **回归**　`VSCodeHookAdapterTests`、`VSCodeHookInstallationTests`、`VSCodeHookSettingsTests`、`IntegrationSetupDiscoveryTests`

### CodeBuddy Code CLI

公开文档列出工具、会话及权限事件。未取得全部事件的稳定入参与决定合同。 [www.codebuddy.ai](https://www.codebuddy.ai/docs/cli/hooks) · [www.codebuddy.cn](https://www.codebuddy.cn/docs/cli/hooks)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`Notification`、`Stop`、`SubagentStop`、`PreCompact`、`PostCompact`、`SessionEnd`
- **已有证据**　编译桥接与配置合并测试通过，使用合成事件。
- **限制**　未接管 PermissionRequest，PostToolUseFailure 等尚缺完整字段样本。WorkBuddy 和 IDE 另验。
- **下一步**　在 CLI 采集成功和失败工具的脱敏原生事件，确认错误字段、工具 ID 和版本。
- **回归**　`CodeBuddyHookAdapterTests`

### WorkBuddy 桌面端 / 随包 CLI

官方提供插件系统。CLI 的插件参考仅说明格式，桌面事件范围还依赖具体客户端。 [www.codebuddy.cn](https://www.codebuddy.cn/docs/workbuddy/Plugins) · [www.workbuddy.ai](https://www.workbuddy.ai/docs/zh/cli/plugins-reference)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure`、`Stop`、`FinalStop`、`SessionEnd`、`SubagentStart`、`SubagentStop`、`Notification`
- **已有证据**　5.12.2 有历史桌面验收。12 月 26 日在 WorkBuddy 5.13.2 随包 CLI 2.185.0 加载真实导出插件。实际收到 Read、FinalStop 与原会话续聊。隔离接收进程重启后状态保留，新会话只提醒一次。 候选窗口验证单次与重复加载。同一原生回合的相同提示只记录一次，两个同名聊天均能定向续聊。
- **限制**　本轮使用随包命令行及隔离 hooks，未在日常桌面端安装插件或确认标签页同步。仅通过末轮身份核对的顶层任务可直发，其他保留复制与跳转。
- **下一步**　在插件市场核对启用状态，发唯一任务，重启两端后核对新标记和 FinalStop。
- **回归**　`WorkBuddyHookAdapterTests`、`WorkBuddyPluginExportTests`、`WorkBuddySessionTests`、`IntegrationSetupArtifactsTests`、`VerifiedReplyTests`、`ProductionPeerPolicyTests`、`IntegrationHealthTests`

### Qwen Code

官方定义结构化权限决定、工具失败、子代理和压缩成功事件。 [qwenlm.github.io](https://qwenlm.github.io/qwen-code-docs/en/users/features/hooks/)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure`、`PermissionRequest`、`Notification`、`Stop`、`SessionEnd`、`SubagentStart`、`SubagentStop`、`PreCompact`、`PostCompact`
- **已有证据**　本轮官方 0.29.6 加载用户级 hooks，并用本机固定响应执行 read_file。接收六类回调，前后使用相同 tool_use_id。本次止于 Stop。
- **限制**　未收到 SessionEnd，保留完成未确认。带理由拒绝和压缩摘要通过桥接回放，未在真实 CLI 中触发。
- **下一步**　交互环境复核权限回执、压缩及显式退出，不将 Stop 视作工具或会话完成。
- **回归**　`QwenLifecycleIdentityTests`、`NativeHookProfileTests`、`NativeHookBoundaryTests`

### Kimi Code CLI

Node 与 Python 运行时有独立的 TOML hooks 和事件集合。 [github.com](https://github.com/MoonshotAI/kimi-code/blob/main/docs/en/customization/hooks.md) · [moonshotai.github.io](https://moonshotai.github.io/kimi-cli/en/customization/hooks.html)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PostToolUseFailure`、`Stop`、`StopFailure`、`SessionEnd`、`SubagentStart`、`SubagentStop`、`PreCompact`、`PostCompact`、`Notification`、`UserPromptQueued`、`TurnStarted`、`PermissionRequest`、`PermissionResult`、`SessionHeartbeat`、`TaskStarted`、`Interrupt`
- **已有证据**　历史 Node 2.1.1 的 ACP 与 Web API 使用本地模拟模型，覆盖 20 类事件。
- **限制**　权限请求和结果只用于状态同步。旧 Python、真实服务和其他版本独立验收。
- **下一步**　在各运行时核对各自配置，验证队列、结果顺序、失败和原生接管。
- **回归**　`KimiHookAdapterTests`、`KimiCodeHookAdapterTests`、`KimiRuntimeConfigurationTests`、`KimiCodeApprovalObservationTests`

### DeepSeek-TUI / Codewhale

依据第三方 Codewhale 0.10.0 的 hooks 约定，运行方式决定是否发出工具事件。 [github.com](https://github.com/codewhale-hq/Codewhale/blob/v0.10.0/docs/HOOKS.md)

- **信号**　`session_start`、`session_end`、`message_submit`、`tool_call_before`、`tool_call_after`、`mode_change`、`on_error`、`turn_end`、`subagent_spawn`、`subagent_complete`、`session_busy`、`session_idle`、`session_error`、`waiting_for_user`
- **已有证据**　编译桥接验证事件转换、错误与等待状态。
- **限制**　未验证旧 DeepSeek-TUI 或其他使用 DeepSeek 模型的宿主。无头、ACP 与交互式入口不同。
- **下一步**　先核对版本与启动模式，再测试交互提问、工具前后、等待输入和结束。
- **回归**　`DeepSeekHookAdapterTests`、`DeepSeekHookInstallationTests`

### Kiro CLI V3

新引擎以事件触发命令或提示，旧版自定义 Agent 配置需要迁移。 [kiro.dev](https://kiro.dev/docs/hooks/) · [kiro.dev](https://kiro.dev/docs/cli/v3/hooks-migration/)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`Stop`、`SessionEnd`
- **已有证据**　隔离导出、合并、移除和桥接测试。
- **限制**　真实 CLI 加载、超时单位、IDE、经典引擎和网页端未验。
- **下一步**　导入后用 /config 核对来源，触发会话与工具调用，确认未向模型注入观察输出。
- **回归**　`KiroHookAdapterTests`、`KiroHookConfigurationTests`、`KiroSessionTests`

### Amp

插件 API 提供会话、Agent 和工具结果事件。tool.call 涉及执行决策。 [ampcode.com](https://ampcode.com/docs/plugin-api)

- **信号**　`session.start`、`agent.start`、`tool.result`、`agent.end`
- **已有证据**　通过模拟插件宿主及桥接转换测试。
- **限制**　不订阅需返回执行决定的 tool.call。结束一轮不代表线程关闭。
- **下一步**　加载插件后检查原生线程 ID、工具结果和错误，核实不同运行端的事件范围。
- **回归**　`AmpHookAdapterTests`、`AmpPluginConfigurationTests`

### Pi

TypeScript 扩展可订阅 Agent、工具、会话与稳定状态事件。 [github.com](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/extensions.md) · [github.com](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/configuration.md)

- **信号**　`session_start`、`before_agent_start`、`agent_start`、`tool_execution_start`、`tool_execution_end`、`agent_end`、`agent_settled`、`session_shutdown`
- **已有证据**　本轮官方 1.3.0 自动发现临时目录的扩展，执行真实 read，八类插件事件经桥接到达。本机固定响应，调用结果和会话关闭已核对。 12 月 26 日另测 OpenClaw 随包 Pi 0.58.0，RPC 模式执行真实 read，到达 6 条事件。
- **限制**　仅验收一个本地交互链路。未使用真实模型服务，未验证其他版本及窗口切换。
- **下一步**　在用户选定的环境中验证正常对话、会话切换和关闭事件归属。
- **回归**　`PiHookAdapterTests`、`PiPluginConfigurationTests`

### Kilo Code CLI / VS Code

插件可以查看会话、工具前后及状态事件，与 OpenCode 部分 API 相似。 [kilo.ai](https://kilo.ai/docs/automate/extending/plugins)

- **信号**　`session.created`、`prompt.submitted`、`tool.started`、`tool.completed`、`session.idle`、`session.error`、`session.deleted`
- **已有证据**　插件源码、模拟运行与专用适配器测试。仅自动修复完整匹配本应用旧模板的桥接路径。
- **限制**　仅观察，未把 OpenCode 的审批和问答结论套用到 Kilo。两端未实测。
- **下一步**　CLI 与扩展分别加载插件，发送不同标记并核对接收端不会出现 OpenCode 会话。
- **回归**　`KiloPluginConfigurationTests`、`KiloPluginBehaviorTests`、`KiloHookAdapterTests`

### Hermes Agent

插件回调可观察模型请求、工具与轮次结束。部分事件返回值由宿主忽略。 [hermesagent.com](https://hermesagent.com/docs/user-guide/features/plugins) · [hermesagent.com](https://hermesagent.com/docs/user-guide/features/hooks)

- **信号**　`pre_llm_call`、`on_tool_start`、`post_tool_call`、`on_session_end`
- **已有证据**　隔离测试生成插件、事件关联和失败边界。
- **限制**　未验证原生发现及启用。on_session_end 可能只表示一轮结束，不能视为关闭整个会话。
- **下一步**　在 Hermes 内启用并核对目录，执行一次工具和一次中断，检查同一回合的状态。
- **回归**　`HermesHookTests`、`IntegrationSetupArtifactsTests`

### Aider

原生 notifications-command 只提供需要关注的时点。 [aider.chat](https://aider.chat/docs/usage/notifications.html)

- **信号**　`processStart`、`notifications-command`、`processExit`
- **已有证据**　编译包装器与模拟子进程的七个场景通过。真实 0.86.2 隔离尝试在 20 秒超时，未到达本机固定响应端。
- **限制**　没有真实通知送达证据。进程退出与单独通知均不证明任务成功。
- **下一步**　保留超时样本，先排查终端启动和初始交互，再验证原生通知命令与退出顺序。
- **回归**　`AiderWrapperTests`

### Devin CLI / Desktop

本地 CLI hooks 包含 PermissionRequest、PostCompaction 和 SessionEnd。 [docs.devin.ai](https://docs.devin.ai/cli/extensibility/hooks/overview)

- **信号**　`SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`PermissionRequest`、`Stop`、`PostCompaction`、`SessionEnd`
- **已有证据**　合成输入、编译后拒绝和不可用路径已验。
- **限制**　桥接不可用时返回 block，不能套用 Codex 的空对象。Desktop、云端和旧 Windsurf 未验证。
- **下一步**　在本地 CLI 验证允许、拒绝和断连，核对继承 Claude hooks 时没有重复事件。
- **回归**　`DevinHookAdapterTests`、`NativeHookPipelineTests`

### Tabnine CLI

旧 CLI 文档定义 BeforeTool、AfterTool 与通知，其他运行时不沿用这套入口。 [docs.tabnine.com](https://docs.tabnine.com/main/getting-started/tabnine-cli/features/hooks)

- **信号**　`SessionStart`、`BeforeAgent`、`BeforeTool`、`AfterTool`、`Notification`、`AfterAgent`、`SessionEnd`、`PreCompress`
- **已有证据**　本轮验证原生名称、结构化错误和权限通知边界。
- **限制**　仅限识别该配置的旧运行时。新版或 IDE 不自动继承兼容结论。
- **下一步**　核对版本及设置来源，验证模型回合、工具错误和真实关闭。
- **回归**　`NativeHookPipelineTests`、`NativeHookProfileTests`、`NativeHookBoundaryTests`

### Sourcegraph Cody

官方公布了产品退场安排。历史 CLI 包中的 Agent 协议仅限指定版本，未确认当前通用 IDE hooks。 [sourcegraph.com](https://sourcegraph.com/blog/sunsetting-cody-future-of-code-intelligence) · [www.npmjs.com](https://www.npmjs.com/package/%40sourcegraph/cody?activeTab=versions)

- **信号**　`webview/postMessage`、`webview/postMessageStringEncoded`、`transcript`
- **已有证据**　本轮真实包装进程与模拟对端验证透传、错误输出和退出状态。
- **限制**　未运行受支持的企业 Agent。普通聊天窗口和审批不覆盖。
- **下一步**　在可用的企业环境显式选择包装器，核对 transcript 和进程退出状态。
- **回归**　`CodyEventObserverTests`、`CodyMessageFramerTests`、`CodyUnsupportedProtocolTests`

### Cline VS Code

官方源码仓库描述按事件命名的可执行文件，文档、类型定义和发布版接线需要分别验证。 [github.com](https://github.com/cline/cline/blob/main/.clinerules/hooks/README.md)

- **信号**　`TaskStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`TaskComplete`、`TaskCancel`
- **已有证据**　隔离验证六类事件、冲突处理、保留第三方脚本和桥接转换。
- **限制**　未证明安装版本会发出全部事件，特别是 TaskComplete。TaskResume 的类型声明不证明实际触发。CLI 与 SDK 另验。
- **下一步**　在已启用 Hooks 的扩展中创建、完成和取消任务，记录实际发出的事件名。
- **回归**　`ClineHookAdapterTests`

### GitHub Copilot（VS Code / CLI）

新版 VS Code 与 CLI 使用相同的个人 hooks 路径和 camelCase 事件。旧 Local 仍走独立入口。 [docs.github.com](https://docs.github.com/en/copilot/reference/hooks-reference) · [code.visualstudio.com](https://code.visualstudio.com/docs/agent-customization/hooks) · [docs.github.com](https://docs.github.com/en/copilot/reference/hooks-configuration)

- **信号**　`sessionStart`、`sessionEnd`、`userPromptSubmitted`、`preToolUse`、`postToolUse`、`postToolUseFailure`、`agentStop`、`subagentStart`、`subagentStop`、`errorOccurred`、`preCompact`、`notification`
- **已有证据**　12 月 26 日核对 VS Code 1.151.1 的内置扩展，回放共享事件、工具参数和重复投递。CLI 启动器不计作安装。
- **限制**　当前只验证共享协议和配置。来源不能精确区分宿主，不注册 permissionRequest，不将通知当作可批准请求。
- **下一步**　本机 CLI 先验证通知与工具事件，再用无副作用样本核对请求标识和决定回执。
- **回归**　`CopilotCliHookAdapterTests`、`IntegrationSetupDiscoveryTests`、`IntegrationHealthTests`

### PearAI

官方仓库存在 Roo fork 3.15.3。发行版是否导出了相同的任务 API 需要实测。 [github.com](https://github.com/trypear/PearAI-Roo-Code/blob/main/package.json) · [github.com](https://github.com/trypear/pearai-app/blob/main/CONTRIBUTING.md)

- **信号**　`taskCreated`、`taskStarted`、`taskCompleted`、`taskAborted`、`taskPaused`、`taskUnpaused`
- **已有证据**　本轮编译 TypeScript 观察扩展，在模拟 PearAI 宿主生成消息，Swift 协议解码与观察序号通过。
- **限制**　未在实际 PearAI 宿主加载，不覆盖 Continue fork 和审批。
- **下一步**　核对扩展 ID 和 API 版本，启动同名任务，核对完成、取消和去重。
- **回归**　`VSCodeObservationCommandTests`、`NativeMessageHistoryTests`

### Zed 外部 Agent

Zed 支持外部 ACP Agent，协议通过会话更新与权限请求传递状态。 [zed.dev](https://zed.dev/docs/ai/external-agents) · [agentclientprotocol.com](https://agentclientprotocol.com/protocol/tool-calls)

- **信号**　`session/new`、`session/load`、`session/prompt`、`session/update`、`session/request_permission`
- **已有证据**　本轮 ACP 代理六个隔离场景通过，与 JetBrains 共用协议测试。
- **限制**　只观察经过包装器的 Agent。Zed 内置助手和实际授权留在编辑器。
- **下一步**　在 Zed 选择测试 Agent，新建和恢复会话，核对工具更新与取消。
- **回归**　`ACPCustomAgentConfigurationTests`、`ACPEventObserverTests`

### JetBrains AI Assistant 外部 Agent

AI Assistant 可接入外部 ACP Agent，授权由宿主与 Agent 处理。 [www.jetbrains.com](https://www.jetbrains.com/help/ai-assistant/acp.html) · [agentclientprotocol.com](https://agentclientprotocol.com/protocol/tool-calls)

- **信号**　`session/new`、`session/load`、`session/prompt`、`session/update`、`session/request_permission`
- **已有证据**　本轮通过 ACP 代理和独立配置用例，没有启动 JetBrains IDE。
- **限制**　未覆盖内置 AI Assistant、所有 Junie 入口或远程开发环境。
- **下一步**　在兼容 IDE 中选用已包装的 Agent，验证请求进入原生确认及多会话隔离。
- **回归**　`ACPCustomAgentConfigurationTests`、`ACPEventObserverTests`
