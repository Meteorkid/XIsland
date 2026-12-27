# Cursor 接入 X Island

更新日期 2026-12-26 · 以下新增发现逻辑为基于 2.5.2 的未发布修复。

桥接程序缺失时，先按[桥接排查说明](README.md#桥接程序缺失时)确认是否已准备。

原生实测记录以 macOS 上的 X Island 2.3.7 为基线。Cursor 的原生 hooks 会把本机会话和工具活动传给 X Island。桌面版可走用户级自动配置，CLI 请按实际工作区核对 hooks 加载结果。云端 Agent 需要单独验收。

## 先确认实际使用的客户端

沿用 Cursor 标识、安装名为 Grok Build 的桌面应用，在接入页显示为 **Grok Build (Cursor)**，沿用同一份配置和会话标识。其 [Agents Window](https://docs.grok.com/build/agents-window/hooks) 使用 Cursor 的 hooks 格式。[Terminal UI](https://docs.grok.com/build/features/hooks) 有独立目录和事件结构，不能把这里的配置直接复制过去。终端请另看 [Grok Terminal UI 接入](grok-terminal-setup.md)。桌面名称识别不代表已验证新客户端的实际任务。

## 配置

1. 启动 X Island，确认桌面版已安装或 Cursor CLI 可用。在「设置 → 代理」开启 Cursor，再进入「软件接入与授权 → 查看与处理」。
2. 点击 Cursor 一行的「准备接入」。如要同时配置多个已开启的来源，可点击「自动完成配置」。
3. 核对 `~/.cursor/hooks.json` 中的 X Island 条目。2.3.7 会在这个用户级文件中合并 11 类事件，每类一条 X Island 命令。命令引用本机 `~/.xisland/bin/di-bridge` 的绝对路径，并带有 `--agent cursor`。合并时保留已有第三方 hooks。

用下面的只读检查确认桥接可执行、配置文件存在，再列出 X Island 管理的事件标记。输出以当前正式安装的实际路径为准。

~~~bash
bridge="$HOME/.xisland/bin/di-bridge"
cursor_hooks="$HOME/.cursor/hooks.json"
if test -f "$bridge" && test -x "$bridge" && test -f "$cursor_hooks"; then
  printf '%s\n' "$bridge" "$cursor_hooks"
  grep -o 'XIsland:Cursor:[[:alnum:]]*' "$cursor_hooks" | sort -u
else
  printf '%s\n' '请检查 X Island 安装、桥接程序和 Cursor 的用户级 hooks 文件。' >&2
fi
~~~

### 用户级与项目级

- 用户级 `~/.cursor/hooks.json` 是自动配置和检查的入口。2.5.2 及更早版本可能漏掉仅安装 CLI 的场景。未发布修复可识别 `cursor-agent` 和解析到它的 `agent` 符号链接。单独的同名命令或编辑器启动脚本不算安装证据。
- 项目级 `.cursor/hooks.json` 位于 **Cursor 实际打开的工作区根目录**。CLI 使用项目级配置时请核对该目录，父目录中的 hooks 文件可能不会加载。如果用户级条目在 CLI 中未触发，可选一个本机专用测试工作区，先备份它的 hooks 文件，再把已核实的 X Island 条目合并到该项目级文件，保留原有条目。含本机绝对路径的测试配置适合留在本地。 [Cursor 支持团队对加载路径的说明](https://forum.cursor.com/t/cursor-cli-2026-11-05-macos-user-level-cursor-hooks-json-is-never-loaded-project-level-cursor-hooks-json-works/177989/7)

## 在 Cursor 确认

- **桌面版**。保存正在编辑的内容，重新加载或重启 Cursor，再打开本地项目。可从命令面板 `Cmd+Shift+P` 搜索 **Open Customize**，在 Hooks 中核对实际加载的设置。如果出现信任或启用提示，审阅桥接命令及项目来源后在 Cursor 内确认。 [Cursor 支持团队对查看 hooks 的说明](https://forum.cursor.com/t/bug-to-agent-acess-ssh/170209/13)
- **CLI**。核对当前目录，再在终端以交互式 Ask 模式启动。例如，在自己的测试工作区执行 `cursor-agent --mode=ask`，命令名以本机 CLI 安装为准。如果出现 **Workspace Trust Required**，请在当前终端核对工作区路径和 hooks 后，只确认该工作区。需要账号登录时，在 Cursor 的原生登录界面完成。 [Cursor CLI Ask 模式说明](https://cursor.com/changelog/cli-jan-16-2026)

Cursor 的 Shell 与 MCP 权限请求仍由 Cursor 作最终决定。对应的 `beforeShellExecution` 和 `beforeMCPExecution` 入口在岛上提供「拒绝」或「交回 Cursor 确认」，桥接不可用时也会交回 Cursor。已有的项目、团队或企业权限继续按 Cursor 自身策略执行。

可选的审批任务图 MCP 走 `~/.cursor/mcp.json` 的 `xisland_approval_graph`。验证会话活动时按上面的 hooks 步骤操作。如果你已在 X Island 同意注册该 MCP，还要按指南在 Cursor 核对服务器启用和握手。 [审批任务图 MCP](approval-graph-mcp.md)

## 验证收到第一条真实活动

1. 保持 X Island 运行，在 Cursor 桌面版的本地 Agent 或 CLI 交互式 Ask 模式中开启一条新会话。
2. 发送「只回复 CURSOR-XISLAND-CHECK-01，请勿调用工具。」重试时更换末尾编号，以便区分新旧活动。
3. 在 X Island 中找到同一条 Cursor 会话活动，再到「查看与处理」核对该来源显示「已接入」。客户端收到回复与 X Island 收到事件分别核对。

2026-12-04 已使用 X Island 2.3.7 与 Cursor CLI 2026.11.05-86047df 完成上述验证。用户审阅并确认隔离工作区后，项目级 hooks 上报了真实 Ask 会话，X Island 显示「已接入」。本次实测覆盖该 CLI 路线的活动接收。桌面版端到端、其他版本及每类权限回传需分别核对。

若启用了审批地图 MCP，接入页会分别记录两类证据。「任务待验证」表示仅收到 MCP 握手，请在客户端发起一次任务。「地图待验证」表示已收到任务，需核对 MCP 是否启用和能否连接。重新检查不会替代真实任务上报。

## 可选的短时回复

基于 2.5.2 的未发布源码增加了「设置 → 行为 → 快捷回复 → Cursor 完成后允许原会话回复」。默认关闭。启用前请确认任务提醒、完成提醒与回复框已开启。旧版 `stop` 只观察，需通过 X Island 核对本机管理的命令，重新加载后再开新会话。

仅首个正常完成且有唯一聊天、工作区和回合标识的 `stop` 最多等待 18 秒。主动发送时，X Island 通过当前调用返回 `followup_message`。短时回复不更改工具权限。关闭、超时、子代理、自动跟进、身份不明时都不自动发送。客户端可能不报告相应的 `beforeSubmitPrompt`，应先在原会话核对草稿是否已到达。详见[快捷回复](quick-reply.md)和[窗口版 hooks](https://docs.grok.com/build/agents-window/hooks)。

2026-12-26 已通过实际生成的命令、编译桥接与隔离接收器回放双会话和错误回执。CLI 2026.12.02-8b70b6c 在独立目录停在账号验证，未完成新版本的客户端回传验收。

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| Cursor 显示「未检测到」或没有「准备接入」 | 核对应用安装位置或在终端运行 `command -v cursor-agent`。确认 CLI 所在目录能被 X Island 发现，再点「重新检查」。 |
| 仍显示「待配置」或「检查失败」 | 核对 `~/.cursor/hooks.json` 是否可读、顶层 `version` 是否为 1、`hooks` 中各事件是否对应数组，以及桥接命令是否指向可执行的绝对路径。先备份并解决格式或权限问题，再点「准备接入」重试。 |
| CLI 提示 `Workspace Trust Required` | 确认当前目录和从该目录加载的 hooks，按 Cursor 原生提示确认后开启新会话。 |
| Cursor 有回复、X Island 仍在「等待活动」 | 保持 X Island 运行，检查实际加载文件和 X Island 方的桥接路径。CLI 可在专用测试工作区用项目级 hooks 重试。如果用的是无交互模式，换成交互式 Ask 会话再发一个新标记。 |
| 旧活动可见，新任务始终不出现 | 检查命令是否仍引用旧安装目录，以及用户级和项目级文件是否同时含有效的同一组 X Island 命令。只针对重复或过期的 X Island 条目核对归属后处理，保留团队和第三方 hooks。 |

## 复制给 LLM

~~~text
请帮我验证本机 Cursor 与 X Island 接入。先查我是用 Cursor 桌面版还是 CLI，再核对实际工作区和已加载的用户级、项目级 hooks。

1. 确认 X Island 正在运行，检查 ~/.xisland/bin/di-bridge 是否可执行。桌面版优先使用 X Island 的「准备接入」，检查 ~/.cursor/hooks.json 中属于 X Island 的 11 类事件。若需编辑，先备份，保留第三方 hooks、原生权限、认证和其他设置。
2. CLI 用户级 hooks 没有触发时，帮我在本机专用测试工作区核对项目级 .cursor/hooks.json，只合并已确认的 X Island 条目，不把带本机路径的文件提交到共享项目。
3. 如需重新加载客户端、启用 hooks 或确认工作区，请列出具体界面与要核对的命令，让我在 Cursor 内确认。Shell 和 MCP 的审批请按原生流程处理。
4. 配置完成后请我发一条带唯一标记的真实只读任务，检查 X Island 是否收到这个 Cursor 会话并显示「已接入」。分别报告文件准备、客户端确认、客户端回复和活动是否到达。一个步骤卡住时，给出实际报错和最小重试步骤。
~~~
