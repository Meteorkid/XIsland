# Claude Code 接入 X Island

更新日期 2026-12-13

桥接程序缺失时，先按[桥接排查说明](README.md#桥接程序缺失时)确认是否已准备。

X Island 2.4.3 增加了[原会话快捷回复](quick-reply.md)。本机 Claude Code CLI 需要能在当前项目中恢复对应的会话 UUID，配置目录与上报时一致。收到回显前请勿重复发送。临时配置目录下的两轮本地固定响应已验证，真实账号和交互式终端显示仍需确认。

本指南适用于 macOS 上的本地 Claude Code CLI 和 X Island 2.3.7。接入使用 Claude Code 用户级 hooks，可以显示会话与工具活动。权限请求、问答和计划审查的覆盖范围见兼容性总览。 [X Island 2.3.7 发行说明](https://github.com/Meteorkid/XIsland/releases/tag/v2.3.7) · [兼容性总览](README.md#交互回传边界)

## 1. 准备配置

1. 在终端运行 `claude --version`，确认能启动 Claude Code。使用客户端自己的账号完成登录。
2. 打开 X Island，进入 **设置 → 代理（Agent 配置） → 软件接入与授权 → 查看与处理**。启用 Claude Code。显示「待配置」时，点击「自动完成配置」或 Claude Code 行的「准备接入」。
3. 核对接入文件和桥接程序。X Island 2.3.7 自动准备用户级 `~/.claude/settings.json` 中的 `hooks`，生成的命令指向本机 `~/.xisland/bin/di-bridge` 的绝对路径，来源标识为 `--agent claude_code`。更新已有文件时，在同一目录保存 `settings.json.bak-<时间>`。

可在运行 Claude Code 的终端核对下列前提。命令只显示路径和桥接检查结果。

```bash
claude --version
printf 'Claude Code 读取的用户设置文件 %s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
bridge="$HOME/.xisland/bin/di-bridge"
if test -f "$bridge" && test -x "$bridge"; then
  printf '可执行桥接程序 %s\n' "$bridge"
else
  printf '%s\n' '请检查 X Island 安装，并在接入窗口重试配置。' >&2
fi
```

**自定义配置目录**　Claude Code 从 `CLAUDE_CONFIG_DIR` 指定的目录读取用户设置。2.4.0 正式版的 hooks 自动准备使用默认 `~/.claude/settings.json`。2.4.1 按 X Island 进程继承的绝对目录准备 `settings.json`。如果从 Finder 启动，先核对它和终端是否指向同一目录。不要把另一目录的确认或历史活动当作本次接入证据。[Claude Code 环境变量](https://code.claude.com/docs/en/env-vars) · [设置作用域](https://code.claude.com/docs/en/settings)

2026-12-13 在隔离用户目录对 2.1.334 执行 `--init-only`，观察到同一会话的开始和结束。这一步不发起模型请求，也不能证明工具或审批已通过。[初始化选项](https://code.claude.com/docs/en/cli-reference) · [本轮记录](validation-2026-12-13.md)

审批任务图 MCP 有独立的启用和验证步骤，也有自己的自定义目录规则。 [审批任务图 MCP 指南](approval-graph-mcp.md)

## 2. 在 Claude Code 中核对并授权

1. 新开一个本地 Claude Code 交互会话。如果客户端弹出工作区信任提示，先确认目录和项目规则，再由你决定是否信任。
2. 在会话输入 `/hooks`，检查来源是用户设置、命令指向本机 X Island 桥接程序。此菜单用于查看配置及来源。
3. 正常使用当前权限模式。只有当任务实际触发权限请求时，才在相应界面审阅该次操作。项目或组织管理的 hooks 和权限继续按 Claude Code 的策略处理。 [Claude Code hooks 查看与工作区信任](https://code.claude.com/docs/en/hooks#workspace-trust)

## 3. 验证收到真实活动

2026-12-26 离线实测 CLI 2.1.334。使用独立 `CLAUDE_CONFIG_DIR`、真实命令和本机固定响应，验证了文件读取、单次允许、带理由拒绝、完成提醒和双会话续聊。允许和拒绝均核对到备用确认撤销，拒绝时没有返回文件内容。未使用线上模型。见[离线验收](offline-acceptance-2026-12-26.md)。

在刚打开的 Claude Code 会话发一条简短任务，例如：

> 请只回复「Claude Code 接入验证 C01」。请勿调用工具、读写文件或执行命令。

回到 X Island 的「软件接入与授权」，查看同一时段的 Claude Code 行，并在岛上或会话详情核对该任务标记。必要时点「重新检查」。确认这次接入需要同时看到 **新任务活动** 和 **Claude Code「已接入」**。如果该行提示已同意配置审批任务图 MCP，还要按 MCP 指南核对客户端读取和调用该 MCP 的结果。

2026-12-04 的隔离实机测试使用 X Island 2.3.7 和 Claude Code CLI 2.1.334。X Island 收到了实际任务的唯一标记，并显示「已接入」。该次 CLI 等待最终模型回复 110 秒后退出，已确认的范围是任务活动上报。

## 4. 失败后从哪一步重试

| 看到的现象 | 处理与重试 |
| --- | --- |
| X Island 显示「未检测到」 | 在终端用 `command -v claude` 和 `claude --version` 确认可运行的 CLI。核对路径后重新打开 X Island，点「重新检查」。 |
| 显示「待配置」或「检查失败」 | 核对桥接是否可执行、目标文件与目录是否可访问。检查错误提到的文件路径和 JSON 结构，保留原文件及备份。修正后再次点「自动完成配置」。 |
| 文件已经写入，`/hooks` 没看到 X Island | 确认当前会话加载的是默认目录或实际的 `CLAUDE_CONFIG_DIR`。审阅工作区信任提示并检查项目、组织策略对 hooks 的限制。修正后打开新会话，再用 `/hooks` 确认。 |
| `/hooks` 能看到，X Island 仍在「等待活动」 | 保持 X Island 运行，核对 hook 引用的桥接路径对应当前实例。用一个新的任务标记从同一 Claude Code 会话发出，再检查 X Island。如果审批任务图 MCP 已启用，也核对该 MCP 的连接和调用。 |
| X Island 已收到任务，Claude Code 一直没回复 | 活动上报已经通过。查看 Claude Code 的错误和服务状态，优先确认前一请求是否已经结束，再决定是否重试模型请求。 [Claude Code 排障指南](https://code.claude.com/docs/en/troubleshooting) |

## 复制给 Agent

```text
请帮我把本机的 Claude Code CLI 接入 X Island，并核对真实活动。

1. 核对版本、Claude Code 和 X Island 实际读取的配置目录、用户 settings.json 和桥接程序。2.4.0 正式版默认准备 ~/.claude/settings.json，2.4.1 可使用 X Island 进程继承的绝对 CLAUDE_CONFIG_DIR。
2. 优先使用 X Island 的「自动完成配置」。如果我明确使用自定义目录，备份该目录实际加载的设置，只合并 X Island 生成的 --agent claude_code hooks，并回读校验。保留其他 hooks、模型、凭据和权限。遇到无法确认的格式时保留文件并报告。
3. 指引我在本地 Claude Code 会话处理需要的工作区信任，并用 /hooks 核对设置来源和实际命令。需要重启或确认权限时交给我操作。
4. 用一条简短任务做验证，例如只回复「Claude Code 接入验证 C01」，不调用工具、不读写文件。核对 X Island 是否收到这一轮活动，以及 Claude Code 来源在 X Island 中是否显示「已接入」。
5. 分别报告实际文件和备份路径、客户端待确认事项、X Island 收到的活动、模型是否返回。若某一步失败，给出该步的原因和重试入口。
```
