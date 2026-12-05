# JetBrains 外部 ACP Agent 接入 X Island

更新日期 2026-12-05

本指南针对 macOS 上 X Island 2.3.7 和 JetBrains IDE 的**自定义外部 ACP Agent**。X Island 观察明确经包装的启动条目。内置 AI Assistant、普通补全、注册表内直接启用的 Agent 和 Junie 的其他入口应各自验收。 [JetBrains AI Assistant 的 ACP 文档](https://www.jetbrains.com/help/ai-assistant/acp.html)

## 配置

1. 启动 X Island，开启 JetBrains AI 观察，确认当前运行实例的用户级桥接 `~/.xisland/bin/di-bridge` 可执行。
2. 在 JetBrains IDE 的 **AI Chat → Add Custom Agent** 打开 `~/.jetbrains/acp.json`。新版界面也可从 Agents 页打开 **Edit acp.json**。找到 `agent_servers` 中现有的自定义 Agent。 [JetBrains Agents 页面](https://www.jetbrains.com/help/air/air-in-ides-manage-agents.html#add-a-custom-acp-agent)
3. 备份实际配置，将待包装的**单个 Agent 条目**存成私有本机目录中的 `agent-entry.json`。沿用该 Agent 已能运行的原程序、参数和环境。以下仅示意结构。

```json
{"command":"/absolute/path/to/agent","args":["acp"],"env":{}}
```

在保存条目的目录生成候选文件。每个注册保留独立而稳定的 `--source`。

```sh
umask 077
out=$(mktemp -d "${TMPDIR:-/tmp}/xisland-jetbrains.XXXXXX") || exit
bridge="$HOME/.xisland/bin/di-bridge"
if test -x "$bridge" &&
    "$bridge" acp-config --host jetbrains_ai --source my-jetbrains-agent < agent-entry.json > "$out/entry.json"; then
  printf '%s\n' "$out/entry.json"
else
  printf '%s\n' '请检查用户级桥接和单个自定义 Agent 条目。' >&2
fi
```

核对候选保留原程序、参数与环境，然后合并回 `agent_servers` 的对应条目。保留其他条目及你的 `default_mcp_settings`。 [共用 ACP 配置与还原说明](acp-setup.md)

## 启用与授权

在 AI Chat 的选择器中启用并选中该自定义 Agent。如需认证或信任，核对实际程序并按 Agent 和 IDE 自己的流程处理。组织禁用自定义 ACP 时，向管理员核对可用范围。工具权限、审批、回答和取消由原编辑器处理。

## 验证真实活动

1. 在 AI Chat 新开一条会话，确认选中的是刚包装的条目。发送「只回复 JETBRAINS-XISLAND-CHECK-01，暂不使用工具」。
2. 在 X Island 中找到同一时段 JetBrains 来源的新会话或活动，必要时点「重新检查」。客户端回复与 X Island 活动各自记录。
3. 如要验证工具权限，另用测试目录中的一个只读操作，并在 JetBrains 的权限界面处理。

**已有验证**包括编译 ACP 包装器的模拟进程联调、字节转发及观察契约。**待实测**包括 JetBrains 实际加载、真实模型任务、其他版本与完整交互。 [历史验证摘要](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 处理与重试 |
| --- | --- |
| 添加自定义 Agent 按钮不见了 | 检查 IDE 版本、AI Chat 功能和组织策略。自定义 ACP 可用时再按该版本入口配置。 |
| AI Chat 选不到条目 | 检查 IDE 实际打开的 `acp.json`、`agent_servers` 层级及 JSON 格式。保存后刷新，如客户端仍未读取，再重新打开 IDE。 |
| Agent 启动失败 | 核对原程序、启动参数和宿主继承的环境，必要时从备份恢复原条目确认它能连接。 |
| 聊天有回复，X Island 无活动 | 核对当前选中的是带 `--host jetbrains_ai` 的自定义条目，以及桥接、X Island 接收开关和当前实例。用新会话和新标记重试。 |

## 复制给 LLM

```text
请帮我验证本机 JetBrains AI Chat 的外部 ACP Agent 与 X Island。先确认已有能用的自定义 Agent 程序、认证状态和 IDE 打开的 acp.json。备份后只为选中的 agent_servers 条目生成 --host jetbrains_ai 的候选，保留其他条目和 MCP 设置。等我审阅后合并，并让我在 AI Chat 选中该条目及完成需要的原生确认。用新任务标记核对 JetBrains 回复与 X Island 活动，逐项写明重试入口。
```
