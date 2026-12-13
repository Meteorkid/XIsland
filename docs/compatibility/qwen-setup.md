# Qwen Code 接入 X Island

更新日期 2026-12-13

**2.4.1 验证范围**　官方 Qwen Code 0.29.6 已加载隔离配置。一次 `read_file` 的前后事件使用相同的 `tool_use_id`，与模型传入的 `tool_call_id` 不同。本轮收到 `Stop`，未收到 `SessionEnd`，因此保留完成未确认。拒绝理由与压缩摘要只完成了桥接测试。[本轮证据](validation-2026-12-13.md)

本指南针对 macOS 上的 X Island 2.3.7 与本地 Qwen Code CLI。X Island 通过 Qwen Code 的用户级 hooks 接收会话、工具及已核对的权限和计划审查事件。

**2.4.1**　自动准备新增 `PostCompact`，共 13 类事件。可在测试会话中执行 `/compress`，核对收到的压缩摘要没有变成新的助手回复。使用「拒绝并说明」时，核对原生客户端显示的解释。当前已有桥接测试，真实审批与压缩待验。[官方事件合同](https://qwenlm.github.io/qwen-code-docs/en/users/features/hooks/) · [验证记录](validation-2026-12-13.md)

## 配置

1. 用 `qwen --version` 确认启用的是 Qwen Code CLI。在 Qwen Code 内完成账号或已有服务商配置，先确认本地交互会话可用。
2. 打开 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」，启用 Qwen Code，按该行提示准备配置。
3. 核对 `~/.qwen/settings.json` 下的 `hooks`。X Island 2.3.7 合并 12 类事件，命令引用本机桥接程序的绝对路径，并带 `--agent qwen`。原有模型、权限和可合并的第三方 hooks 会保留。
4. 若同意注册可选的审批任务图 MCP，按它的独立指南核对客户端是否加载并能真实调用。 [审批任务图 MCP](approval-graph-mcp.md)

## 在 Qwen Code 确认

打开 Qwen Code 的本地交互会话，用 `/hooks` 核对用户级 X Island 条目和记录的来源。正常接入优先用用户级位置。工作区 `.qwen/settings.json` 里的 hooks 有独立的原生确认或目录信任策略。若出现提示，先核对项目和命令，再由用户在原客户端确认。 [Qwen Code 原生 hooks 与项目确认](https://qwenlm.github.io/qwen-code-docs/en/users/features/hooks/)

权限卡和计划审查取决于当前 Qwen Code 的原生事件与已实现的回传合同。遇到尚未核对的权限或问答场景时，在原客户端处理该请求。

## 验证收到第一条真实活动

1. 保持 X Island 运行，在刚核对的 Qwen Code 环境发起新会话。
2. 发送「只回复 QWEN-XISLAND-CHECK-01，不调用工具，不修改文件」。
3. 在 X Island 找到新出现的 Qwen Code 活动并核对提示标记。点开「软件接入与授权」，确认 Qwen Code 显示「已接入」。另记客户端是否返回该标记。

**已有证据**。已核对钩子及审批合同，并用合成事件验证桥接、隔离应用和 SQLite。当前缺少可引用的真实 Qwen Code CLI 版本的加载、工具审批及完整问答验收。 [历史验证记录](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| X Island 未检测到客户端 | 核对 `command -v qwen` 和实际版本，先启动正确的 CLI，再在 X Island 点「重新检查」。 |
| 显示「待配置」或「检查失败」 | 核对用户级配置的 `hooks` 结构、写权限和桥接程序路径。先备份再修正格式，重试「自动完成配置」。 |
| `/hooks` 显示工作区 hooks 待确认或被停用 | 先核对用户级和项目级来源。若原生策略或启动模式暂时关闭 hooks，请用允许此配置的工作区或交互模式验收，保留原有安全策略。 |
| CLI 回复了标记，X Island 仍在「等待活动」 | 核对 `/hooks` 中实际启用的 X Island 命令、是否指向当前运行实例。若已同意审批任务图 MCP，也验该客户端的真实调用。处理后新开会话，用新标记重试。 |
