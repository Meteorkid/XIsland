# 接入验收与剩余工作

更新日期 2026-12-26。以 [32 个客户端入口能力矩阵](client-capabilities.md) 为准。GLM 按模型来源单列，Windsurf、Continue、Roo Code 和 Amazon Q 只保留历史入口。[验证记录](validation-2026-12-13.md)区分本轮真机、编译桥接、模拟宿主和历史报告。

## 3.0.0 的适配与待验项（2026-12-26 核对）

| 范围 | 此次核对 | 仍需真实客户端验收 |
| --- | --- | --- |
| Codex | 独立 CLI 和随包核心各发现 12 条命令。真实线程读取测试图并续聊原会话，审批用本机桥接回放。 | 用户确认信任后的实际投递、审批消费与桌面同步 |
| Claude Code | 2.1.334 用真实 hooks 读取测试文件，单次允许、带理由拒绝、撤销备用确认、原会话续聊和完成提醒均通过。 | 线上模型、计划和问答 |
| Cursor / Grok Build 智能体窗口 | 独立 CLI、符号链接和窗口版识别，短时续聊通过真实桥接与模拟宿主往返。 | 两种客户端的实际加载、原生提交回执和审批 |
| Grok Terminal UI | 个人目录合并、回退与 14 个观察事件通过，结束事件能关闭主会话。 | 终端加载、真实回合、继承去重 |
| Copilot | 新版 VS Code 与 CLI 共用个人 hooks，重复投递合并。旧 Local 仅为对应宿主保留。 | 登录后的真实客户端活动，远程模式 |
| WorkBuddy 和豆包工作 | WorkBuddy 随包 CLI 实测载入导出插件、工具结果、提醒次数和续聊。豆包只握手不再显示任务已接通。 | 日常桌面端导入、重启及实际标签同步 |
| Pi、Qwen、Gemini 与 Kimi | Pi 随包 0.58.0 实读通过。其余按契约与历史证据单列。 | 当前机器缺少可运行的后三款 CLI，需要可用版本再验证 |

启用审批地图 MCP 的客户端分别核对任务事件与握手。检查结果涵盖两个通道的到达顺序、首扫及重启、配置变化、取消核验和撤销后重新授权。界面渲染使用测试行。详细范围见[离线验收记录](offline-acceptance-2026-12-26.md)。

复核时在独立工作目录使用新的 Swift scratch 路径，按锁文件为 Sources/XIslandVSCode 安装测试依赖并运行 npm test。运行 swift test 后，用下方命令确认矩阵中的每个测试类实际执行过通过用例。仅在独立测试目录执行，避开日常客户端的 HOME、配置和接收服务。

~~~bash
python3 -B Scripts/check-client-capabilities.py --swift-log "$LOG"
python3 -B Scripts/test-vscode-transport.py --bridge-path "$SCRATCH/debug/DIBridge"
python3 -B Scripts/test-workbuddy-plugin.py --binary "$SCRATCH/debug/DIBridge"
~~~

## 2.4.3 快捷回复与 Muse 桌面版

- [快捷回复](quick-reply.md) 已用隔离的 Codex、Claude Code 和 OpenCode 客户端配合本机固定响应核对。线上模型与桌面标签页实时刷新仍待验证。
- Cursor 和 WorkBuddy 在精确链接可用时提供复制并打开，仍由用户在原会话中发送。

- [Muse](muse-setup.md) 使用本机文件上报。已核对 16.1 的应用标识，已用临时文件验证接收与状态。需要用户在真实客户端确认本机写入和对应任务结果，暂不提供直接审批或精确聊天跳转。

## 2.4.1 接入变更

- Codex CLI 0.177.3 只读发现 12 个未信任的用户 hooks。批准、带理由拒绝与交回原生已贯穿桥接子进程、隔离 socket 和 SessionManager。原生授权和客户端实际消费仍待验证。
- Claude Code 2.1.334 从独立配置目录实际送达会话开始、结束。未请求模型，未验工具调用。
- Gemini CLI 与 Tabnine 依据结构化错误显示工具失败。Qwen、Qoder 新增压缩摘要和拒绝理由，分发版原生加载待实测。
- 旧通用模板无权代替插件、ACP、CLI 包装器或专用事件。Kilo 只自动修复可以完整识别的旧路径模板。

## 2.4.0 接入变更

- [TRAE](../integrations/trae-hooks.md) 和 [Qoder](qoder-setup.md) 分发行版准备。双版本共存时分别核对文件，接入状态仍按品牌归并。验证两端都已加载需要各发一条带不同标记的真实任务。
- [Hermes Agent](hermes-setup.md) 使用需手动启用的 Python 插件。待验证当前配置的原生启用、真实工具前后事件、失败和中断。
- [Antigravity](antigravity-setup.md) 的并行工具优先按调用标识归并。仍需登录后测试同一轮并行工具。
- 接入批处理在每项写入后只检查目标配置，整批结束再统一扫描。界面中的配置状态、客户端信任和活动上报仍分别判断。

### 2026-12-12 隔离验证

| 场景 | 已验证的结果 | 仍需核对 |
| --- | --- | --- |
| 首次接入 | TRAE 与 Qoder 各安装两个版本的夹具一次处理四份文件，同时准备 Hermes 导出入口。首尾共两次发现扫描，再次准备没有重复写入 | 实际客户端加载，Codex 的独立原生信任检查 |
| 撤销和重试 | 单项重试只处理所选品牌。批量重试保留手动精简的事件。关闭 TRAE、Qoder 后阻止迟到消息，取消未处理的审批和队列，不清除其他会话 | 旧项目、自定义目录的文件由用户管理，不会被跨目录扫描或删除 |
| 事件收发 | 在私有 socket 上运行 Release 桥接程序，14 条合成事件覆盖 Hermes 一轮任务、Antigravity 并行工具逆序结束、TRAE 与 Qoder 工具前后事件，以及两次通道关闭后的空决策 | 登录后的真实客户端触发和原生授权界面 |
| 任务提醒 | Hermes 有轮次标识时忽略上一轮迟到的完成和中断。切回客户端没有待查看任务时不读窗口标题，同名、目录名和软件名保留未读 | 系统不给窗口标题或客户端不给轮次标识时无法确认所有归属 |
| 设置 | SwiftUI 中英文、浅深色接入页渲染。离屏设置窗口拖动并确认 0 秒收起延迟在关闭、重新开启与重开窗口后保留 | 真实输入、系统授权与外接屏验证另列 |

可从 [2.4.0 源码](https://github.com/Meteorkid/XIsland/tree/v2.4.0)的仓库根目录运行 `swift test --filter 'HermesHookTests|EditionHookFilesTests|AntigravityHook|IntegrationSetup|CompletionReviewTests|PermissionQueueTests'`。接入页快照单独开启，命令见 [2.4.0 开发速查](https://github.com/Meteorkid/XIsland/blob/v2.4.0/AGENTS.md)。不需要登录真实模型服务。

### 接下来的优化顺序

1. **先验证可用性**。优先在 TRAE 国际版登录后跑一次只读任务，再验 Hermes 和 Qoder CN。各自记录配置路径、客户端确认、任务开始、同一工具的前后事件和中断。复用短任务，避免反复请求模型。
2. **再把版本状态分开**。TRAE 和 Qoder 用户可同时安装两版。等事件里有可靠的发行版标识，再把当前品牌行拆成独立的最近活动记录。缺少来源标识时只显示品牌，不能把某一版的活动归给两版。
3. **减少排错步骤**。接入页下一步可按「配置缺失、等客户端确认、等待活动」分别提供重试动作，增加本地诊断摘要，默认只含事件名、时间和原因，省去用户复制提示词、文件内容或令牌。

## 2.3.7 真实活动复核

2026-12-04 的隔离环境实测确认 [Claude Code](claude-code-setup.md)、[Codex](codex-setup.md)、[Cursor](cursor-setup.md)、[豆包工作](doubao-work-setup.md) 与 [WorkBuddy](workbuddy-setup.md) 均能上报真实活动。Claude Code 的模型最终回复超时，WorkBuddy 另通过两款应用重启后的新任务上报。各结果按已测试的客户端形态记录，当前完整权限、云端和跨平台缺口见下文。 [2.3.7 发布与活动验收](https://github.com/Meteorkid/XIsland/releases/tag/v2.3.7)

2026-12-05 在 macOS 继续验收本机已安装的入口。TRAE CN 3.4.25 通过项目级 Hooks 启用、真实回复和会话活动上报，3.4.28 补验真实 `Read` 前后事件及「已接通」状态。Antigravity App 2.13.0 核对了五类配置。TRAE 国际版 3.5.87 打开了隔离工作区。VS Code 1.110.1 搭配 Copilot Chat 0.38.2 打开了 Local Chat。这三个入口仍需登录后验收实际加载与上报。各版本的授权、回执以及待测范围见 [macOS 原生验收记录](native-agent-validation-2026-12-05.md)。

## 本轮补齐的基础接入

- Kiro：已补齐 CLI 2.31.0 V3 独立配置导出、幂等合并与移除、六类观察事件；真实加载、IDE 与其他引擎版本仍待验。见[使用指南](kiro-setup.md)。
- GLM：已按用户选择接入 Claude Code、OpenCode、Cline、Pi 的模型字段，支持显示、筛选、搜索和历史；客户端身份不变。见[使用指南](glm-setup.md)。
- Kilo Code：已补齐 OpenCode 内核的原生全局插件、源归属校验、会话/工具/等待状态映射；真实 CLI 与 VS Code 扩展加载、权限提示和完整交互仍待验。见[使用指南](kilo-setup.md)。
- 审批审计：已新增本地 append-only JSONL 账本（`~/.xisland/approval-audit.jsonl`），记录批准/拒绝/交回原生/超时/原生已处理/取消、来源、延迟、payload 哈希与前序哈希；审批卡和会话详情显示当前会话最近决定。偏好设置「审批记录」提供最近 500 条全局记录、按决定过滤、按工具/会话/来源搜索、SHA-256 前序链校验、完整 JSONL 导出和 Finder 定位；尚无保留策略/自动轮转/外部 witness，链校验只证明当前文件自洽。
- 拒绝原因：Claude Code 审批卡新增「拒绝并说明」，原因经 Protocol/socket/bridge 写回 `PermissionRequest.decision.message`；空白原因退回普通拒绝，上限 1000 字符，原因不落审计账本。只对 Claude Code 生效，Cursor 仍 deny-only；真实 Claude TUI 的反馈展示未验。
- 修改参数后批准：Claude Code 审批卡新增「修改后批准」，Bash 编辑 `command`，其他工具编辑完整 JSON，经 Protocol/socket/bridge 写回 `PermissionRequest.decision.updatedInput`；修改后的输入仍由 Claude 重新按 deny/ask 规则评估。非法 JSON、NUL、超过 64,000 字节或非对象时保持卡片，不降级为批准原始命令；审计 `payloadHash` 记录实际执行参数。只对 Claude Code 开放，真实 Claude TUI 端到端未验。
- 拒绝并停止本轮：Claude Code 审批卡新增「拒绝并停止」与「拒绝并说明 → 同时停止本轮」，经 Protocol/socket/bridge 写回 `PermissionRequest.decision.interrupt`；官方合同只在 deny 分支读取该字段，allow 绝不携带。它只停止 Claude 当前回合，不承诺终止后台子代理、后台 Bash 任务或已脱离 shell 的进程；其他来源不接受中断并保持卡片。真实 Claude TUI 端到端未验。
- 本会话允许精确 Bash 命令：Claude Code 的 Bash 审批卡新增「本会话允许此命令」，经 Protocol/socket/bridge 写回 `PermissionRequest.decision.updatedPermissions`。岛侧只接受主代理（`originAgentID` 为空）请求，且只接受单条 `addRules`、`behavior=allow`、`destination=session`、`toolName=Bash`、无 `*`/换行、非空且不超过 2,000 字节的精确命令；非 Bash、非 Claude、子代理、非法 JSON 或带持久化 destination 时保持卡片，不降级为普通批准。子代理卡片不显示该入口，避免子代理替父会话扩权。不写 settings 文件、不跨会话、不自动裁决；审计只映射 approved 并保留原始 `toolInput` 哈希，不复制规则正文。真实 Claude TUI 端到端未验。
- 文件改动内联预览：参考 Cline（Apache-2.0）与 Claude Code Manual 模式，`Edit` / `Write` / `MultiEdit` / `NotebookEdit` 审批卡从 `tool_input` 生成只读旧/新行预览，显示 `+N −M`、`replace_all` 和截断提示；请求到达时缓存，不读取目标文件，不改变 allow/deny。`Write` 标注完整写入内容可能覆盖现有文件。限制为 200,000 字节输入、8 个修改块、每侧 12 行、单行 400 字符；没有真实行号、未修改上下文或完整 unified diff。真实 Claude TUI 端到端未验。
- 原生执行回执：已用 Claude `PreToolUse.tool_use_id` + 规范化 `tool_input` 哈希关联 `PermissionRequest`，在对应 `PostToolUse` / `PostToolUseFailure` 到达时精确清卡并记 `nativeResolved`。Claude `Stop` / `SubagentStop` 到达时按 `originAgentID` 兜底清理当前/队列中的 Claude 权限请求，记 `nativeTurnEnded`；不区分允许、拒绝或取消，也不承诺拒绝瞬间清卡。缺失 `tool_use_id`、事件丢失和多子代理歧义仍不自动清卡。

## 候选入口取舍

- **Kilo Code（已接入）**：官方插件在 CLI 与 VS Code 扩展共用，且有公开的 `plugin/` 目录与默认导出契约，具备可验证的本地通道。
- **Roomote**：Roo 团队转向的云端产品，没有经过核实的本地 hooks 或事件文件；不纳入，避免把云 API 只读状态当成本地观察。
- **Zoo Code**：Roo Code 的社区分支，发行渠道与任务 API 尚未按固定版本核对；暂不纳入，等有可复现的本地入口再加。
- **QoderWork / 千问办公**：桌面端合并后的入口没有公开的 hooks 或插件协议；不生成猜测配置。
- **Kilo 的 JetBrains 插件**：与 VS Code 共用部分配置格式，但官方插件文档只声明 CLI 与 VS Code；未验证前不计入覆盖。

## 已有实现仍需完成的验收

| 范围 | 已有证据 | 下一步与限制 |
| --- | --- | --- |
| Claude Code 2.1.234 | 隔离真实读取与岛上拒绝写入通过；ExitPlanMode 计划审查与 allow 回传 `updatedInput` 已有契约/进程验证；关闭后的未决工具保留“完成未确认” | 并发权限队列、子代理来源标记、310 秒审批租约、本地审计账本、Stop 轮次结束清卡、拒绝原因、修改参数后批准、拒绝并停止、本会话精确 Bash 规则与文件改动内联预览已实现并通过单元测试；继续真实并发、允许/取消/超时、真实子代理、执行失败、TUI 与真实服务商；运行中首提示保存已修复，最终发行原生复验另列；缺失调用 ID 的精确拒绝归属仍有限制 |
| Codex | 12 条命令的原生发现、隔离审批往返、跨回合和关闭后迟到事件 | 需要用户在隔离客户端主动核对信任后，再验 Bash、补丁与 MCP 的真实审批。同一命令也要区分 CLI 与桌面 |
| Cursor | 11 类事件契约；`beforeShellExecution` / `beforeMCPExecution` 的 deny/ask JSON、allow→ask 降级、超时回退与同会话权限队列已过单元/桥进程验证 | 真实 Cursor 版本、多 hooks 组合、文件读取审批与原生问答仍待验；Cursor 宿主只消费 deny/ask，不能把岛上 allow 冒充成原生批准 |
| Kimi Node 2.1.1 | 部分原生生命周期、压缩、拒绝、后台任务与排队场景通过 | 完整任务树、完整回复、通知抑制、自动压缩、岛上控制、真实服务商及旧 Python 入口仍待验；队列取消缺少外部 hook，不能即时修正已观察长度 |
| WorkBuddy | 5.12.2 真实安装、任务与重启上报已有记录。当前导出器通过独立插件脚本 | 5.12.3 原生复测、嵌套代理归属、压缩恢复和并发待补 |
| 其他 CLI / IDE | 各自指定通道的契约、配置或离线进程测试 | 按具体版本验证加载、真实事件、权限、取消、恢复、多窗口与历史；同品牌不同客户端不能共用验收结论 |

## 已修复的实现缺陷

- Claude：新会话和首条用户提示在 Stop 前保存，保存失败可重试。
- Codewhale：子代理真实结果与 failed/cancelled/interrupted/unknown 状态进入历史及导出，失败或取消不再显示成功标识。
- Kiro：接受没有答案正文的 Stop，明确 SessionStart 可恢复同 ID 历史。
- GLM：Pi 补发模型字段，跨客户端保留模型显示、筛选与历史信息。
- 桥接：对端已关闭的 AF_UNIX 短连接上 `SO_RCVTIMEO` 会返回 `EINVAL`，`readFramedMessage` 与 VS Code 观察入口的关闭等待均已改为 `poll` + `MSG_DONTWAIT`，并补 socketpair 回归测试。

厂商未提供的调用身份、控制接口以及不同载体的实机验证继续保留为缺口，不以基础路线完成代替完整验收。

## 全局验收要求

- 配置安装、重复安装、卸载和冲突处理应保留用户已有文件及第三方配置。
- 任务和工具必须按可靠的原生身份关联，迟到事件、重复事件、断线或进程退出不能冒充成功完成。
- 观察通道不得展示无法可靠回传的批准、拒绝或问答能力；需要原生授权的步骤由原客户端处理。
- 发布测试需要对应最终源码和二进制；旧开发构建的测试数字只作历史证据。
- macOS 与 Windows 分别验收，macOS 主机上的构建或浏览器预览不能替代 Windows 目标机器运行。

原始模型请求、运行数据库、客户端输出和本地研究记录保留在维护者的隔离取证目录，不随源码发行；公开摘要保留证据哈希、测试类型、固定版本及未完成范围。
