# Gemini CLI 接入 X Island

更新日期 2026-12-13

**2.4.1 验证范围**　本轮使用官方 0.73.0 的模型回放入口，独立工作区因缺少用户信任而停下，退出码 55。未修改授权，未确认原生上报。请先在客户端审阅工作区，再核对工具前后的事件。[本轮证据](validation-2026-12-13.md)

本指南针对 macOS 上的 X Island 2.3.7 与本地 Gemini CLI。Google 已于 2026-06-18 停止为个人 Gemini Code Assist、Google AI Pro 和 Ultra 提供这条 CLI 服务。企业 Gemini Code Assist 许可或受支持的付费 API Key 用户可继续使用本指南。个人用户可走 [Antigravity 接入](antigravity-setup.md)。[Gemini CLI 官方迁移说明](https://github.com/google-gemini/gemini-cli/discussions/28017)

## 配置

1. 用 `gemini --version` 确认当前运行的是 Gemini CLI。先在客户端完成适用的认证，使本地交互会话可用。
2. 打开 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」。启用 Gemini CLI，然后按该行提示准备配置。
3. 核对用户级 `~/.gemini/settings.json` 中的 `hooks`。2.3.7 会合并 8 类事件，每类一条 X Island 命令。命令引用本机 `~/.xisland/bin/di-bridge` 的绝对路径，并带 `--agent gemini_cli`。其他用户设置与可合并的第三方 hooks 会保留。
4. 审批任务图 MCP 有独立的同意、配置和验证步骤。只接收活动时先完成本页的 hooks 流程。 [审批任务图 MCP](approval-graph-mcp.md)

## 在 Gemini CLI 确认

用启动时实际使用的账户与项目目录开启一个本地交互会话。支持 hooks 管理的版本可在 `/hooks panel` 中查看条目及启用状态，核对命令来源与桥接路径。遇到客户端或组织策略的确认，先审阅该项再在 Gemini CLI 中处理。工具审批继续由 Gemini CLI 管理。 [Gemini CLI hooks](https://geminicli.com/docs/hooks/) · [CLI 命令参考](https://geminicli.com/docs/reference/commands/#hooks)

## 验证收到第一条真实活动

1. 保持 X Island 运行，在 Gemini CLI 新会话中发送「只回复 GEMINI-XISLAND-CHECK-01，请勿调用工具或改文件」。
2. 在 X Island 中查找同一条 Gemini CLI 会话，再到「查看与处理」确认该来源显示「已接入」。
3. Gemini CLI 的回复、钩子启用和 X Island 收到活动分别核对。重试时更换验收标记。

**已有证据**。模拟 Gemini CLI 事件经桥接、隔离 X Island 和 SQLite 验证通过。实际企业账户或付费 API Key 会话的 hooks 加载、事件上报和具体版本仍待实机核对。 [历史验证记录](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| Gemini CLI 登录后仍拒绝服务 | 先核对客户端显示的认证方式及服务资格。个人账户走 Antigravity。企业用户向管理员核对许可，API Key 用户在原客户端确认使用的是受支持的付费接入。 |
| X Island 显示「未检测到」或「待配置」 | 在日常使用的终端用 `command -v gemini`、`gemini --version` 核对客户端，检查 `~/.xisland/bin/di-bridge` 可执行。回 X Island 点「重新检查」或重试准备配置。 |
| 文件已生成，CLI 面板仍缺少条目 | 核对启动实际使用的用户设置、项目覆盖和 hooks 启用状态。JSON 格式报错时先备份，再只修正相关问题。重新开启 Gemini CLI 会话后再次核对。 |
| CLI 有回复，X Island 仍在「等待活动」 | 核对加载的命令是否确实指向正在运行的 X Island 配套桥接。若已同意配置审批任务图 MCP，也按其指南核对实际加载与调用。再发一个新标记验证。 |
