# Codex 接入指南

更新日期 2026-12-13

桥接程序缺失时，先按[桥接排查说明](README.md#桥接程序缺失时)确认是否已准备。

本指南适用于 macOS 版 X Island 2.4.1。原生信任始终由用户在 Codex 中决定。

X Island 2.4.3 增加了[原会话快捷回复](quick-reply.md)。需要本机 Codex CLI 或包含配套命令行工具的桌面客户端、相同的配置目录，以及新桥接程序收到的原生会话标识。若仅有历史记录，可复制并打开有效的原会话链接。切换配置目录后请先发起新任务核对接入。

## 准备配置

1. 在本机打开 X Island 和已可用的 Codex。打开 X Island 的「设置 → 代理（Agent 配置） → 软件接入与授权 → 查看与处理」，启用 Codex，按提示选择「自动完成配置」或 Codex 行的「准备接入」。
2. 默认目标是 `~/.codex/hooks.json`。核对生成的 12 条命令均指向本机 `~/.xisland/bin/di-bridge` 的绝对路径并带 `--agent codex`。保留第三方 hooks。
3. 确认 Codex 实际加载了该文件。CLI 可在启动 Codex 的同一个终端查看版本和用户级配置路径。

```bash
codex --version
printf '%s\n' "${CODEX_HOME:-$HOME/.codex}/hooks.json"
```

Codex 从 `$CODEX_HOME/hooks.json` 读取用户级钩子，未指定时使用默认目录。2.4.0 正式版的 hooks 自动准备以默认目录为目标。2.4.1 在准备、检查、修复、移除时使用 **X Island 进程继承的绝对 `CODEX_HOME`**。Finder 启动的应用可能看不到终端中的变量。两边路径不一致时先对齐运行环境；无效目录不会回退写入默认账户。换目录后，重新按该目录完成信任和活动检查。[Codex hooks 位置](https://learn.chatgpt.com/docs/hooks#where-codex-looks-for-hooks)

审批任务图 MCP 有独立的同意和验证步骤。其自动注册写入 `config.toml`，并按 X Island 进程继承的绝对 `CODEX_HOME` 确定目标。 [审批任务图 MCP 指南](approval-graph-mcp.md)

## 在 Codex 中确认授权

1. 在桌面端打开输入区的「审查钩子 / Review hooks」，也可从 Codex 设置中的 Hooks 页进入。使用 CLI 时，在交互会话中输入 `/hooks`。 [Codex 原生信任说明](https://learn.chatgpt.com/docs/hooks#review-and-trust-hooks)
2. 核对命令来源与桥接程序路径，逐项选中 X Island 的条目。桌面端用「允许所选项 / Allow selected」，CLI 按交互界面的信任选项确认。X Island 负责读回授权结果，你在 Codex 中完成信任。
3. 回到 X Island 的「软件接入与授权」，点「重新检查」。Codex 显示「等待活动」或「已接入」后，再用一条新任务验收。客户端按当前定义保存信任，钩子被修改或撤销信任后，按相同步骤重新审阅。

## 实测验证

2026-12-26 补测两套本机核心 0.177.3 和 0.180.0-alpha.5.1。在独立的 `CODEX_HOME` 里分别发现 12 条命令，未确认信任。固定响应服务核对到真实 `view_image` 返回的完整测试图，双会话只续聊指定线程。开始和完成由测试程序重放，不能据此判断原生 hooks 已获信任、已收到日常活动或桌面标签自动刷新。

打开一个本机 Codex 新会话，发送一条简短请求，例如「只回复 `XI-CODEX-CHECK`，不使用工具，不修改文件」。在 X Island 找到刚发出的 Codex 会话，核对提示标记或时间，再查看接入窗口是否显示「已接入」。

2026-12-04，X Island 2.3.7 在 macOS 隔离环境完成了真实 Codex CLI 验收。用户在 CLI 审阅后，只读回查确认 12 条 hooks 均已启用并获信任。真实回显任务到达 X Island，接入状态更新为「已接入」。这次任务验证覆盖 CLI 的活动回传。桌面端入口以 Codex 原生界面为准，权限审批和其他事件的验收范围见[接入总览](README.md)。

## 验证权限请求

2.4.1 的审批卡同时展示操作与申请原因。只有 Codex 发出 `PermissionRequest` 才会出现卡片。用一项你能核对内容、无需改动项目的操作验证现有权限策略。若没有弹窗，先确认任务是否本来就不需要授权。不要为验收放宽策略。

- 点「批准」只回答当前请求。
- 点「拒绝并说明」，核对 Codex 收到了拒绝理由。
- 点「交回 Codex 确认」，由 Codex 的原生流程继续处理。这里不发送修改参数、会话规则或停止本轮字段。
- 若请求缺少当前回合、事件名或操作内容，回到客户端核对原始请求和版本。检查 `PreToolUse` 和 `PermissionRequest` 是否分别使用同名入口。

本轮 CLI 0.177.3 在空白隔离目录读到全部 12 条命令，信任数为 0。桥接与会话管理器的往返使用合成请求，未验证原生决定消费。[官方权限合同](https://learn.chatgpt.com/docs/hooks#permissionrequest) · [验证证据](validation-2026-12-13.md)

## 失败后怎么重试

| 看到的状态 | 处理方法 |
| --- | --- |
| 待配置，或找不到 `hooks.json` | 核对本机 Codex 是否可启动、X Island 是否启用 Codex，以及两个应用使用的目录。确认 `~/.xisland/bin/di-bridge` 存在且可执行，然后重新准备 Codex。原文件有解析或结构错误时，先备份并修正相应内容。 |
| 待确认，或 Codex 报告钩子有变化 | 回到 Codex 原生审查界面，核对当前命令并确认 X Island 项，再回 X Island 点「重新检查」。 |
| 检查失败，或「打开 Codex 确认」无法打开客户端 | 在实际终端运行 `codex --version`，确认当前 CLI 可用。仅使用 CLI 时，直接在终端进入 `/hooks`。核对是否有重复的 X Island 命令或组织策略限制用户级 hooks，再重新检查。 |
| 已看到首条活动，仍显示等待活动 | 先点「重新检查」等当前授权结果更新，再发一条带新标记的简短任务。2.3.7 的实测曾遇到活动先于授权回查到达，回查后重试完成接入。 |
| 已启用审批任务图 MCP，仍在等待活动 | 核对同一客户端是否已加载 `xisland_approval_graph`，按其原生信任提示处理并完成一次真实调用。当前启用 MCP 的配置需要对应的 MCP 回执。 [审批任务图 MCP 指南](approval-graph-mcp.md) |

## 复制给 LLM

```text
请帮我验证本机 X Island 与 Codex 的接入。按本指南先核对客户端版本、Codex 实际读取的 hooks.json 和桥接程序。使用默认目录时优先让 X Island 准备配置。自定义目录下先备份目标，只合并已核对的 X Island 条目，保留第三方 hooks、项目策略和其他配置。

准备后告诉我在哪里审阅 X Island 条目，桌面端使用 Review hooks，CLI 使用 /hooks。等我在 Codex 中完成确认，再在 X Island 重新检查，显示「等待活动」或「已接入」后发一条只回显唯一标记的任务。按配置准备、原生授权和 X Island 收到活动逐项报告结果。某一步失败时保留当前配置，并说明从哪一步继续。
```
