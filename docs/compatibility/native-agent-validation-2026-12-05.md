# macOS 已安装 Agent 接入验收

日期 2026-12-05 · X Island 2.3.7

验收使用签名校验通过的正式 App 和同版本桥接程序。X Island 打开的会话库、事件套接字和测试项目均位于隔离目录。以原生客户端的执行日志、模型回复和隔离库中的唯一测试标记核对结果。

## TRAE CN 3.4.25

- 用户级 `~/.trae-cn/hooks.json` 已含六类命令。空工作区的 `.trae/hooks.json` 使用同版本桥接，显式指向隔离接收端。同一轮保留已启用的全局 Hooks 及 Claude Code 导入，三处活动均走隔离套接字。
- 项目配置默认关闭。用户在 TRAE CN 的 Hooks 设置审阅首次安全提示并启用该项目的命令，继续使用沙箱运行。日用全局 Hooks 和已导入的配置保持原样。
- 客户端回显 `XISLAND-TRAE-CN-20261205-01`。原生日志显示项目级 `SessionStart`、`UserPromptSubmit`、`Stop` 和 `Notification`（`idle_prompt`）均执行成功。隔离库按会话合并为一条带相同标记的 TRAE CN 记录，最终状态 `idle`。X Island 保存了该时段的 TRAE Hook 接入回执，面板状态行未单独回读。
- 本轮只请求回显标记。后续的工具事件和接入状态见下节。参见 [TRAE 接入指南](../integrations/trae-hooks.md)。

## TRAE CN 3.4.28

- 复用已授权的隔离工作区和沙箱模式。客户端启动后继续使用此前确认的项目 Hooks，未出现新授权提示。保留全局 Hooks 及 Claude Code 导入。
- 真实任务 `XISLAND-TRAE-CN-TOOL-20261205-01` 调用一次 `Read`，读取工作区中的测试文件，并原样回显文件里的独立验收标记。测试文件前后的 SHA-256 一致。
- 项目 Hooks 的六类事件均正常退出。`PreToolUse` 与 `PostToolUse` 的 `session_id`、`tool_use_id`、工具名及目标路径一致，后者结果包含文件标记。X Island 隔离库按该调用 ID 保存一条已完成的 `Read`，结果标记吻合，会话回到 `idle`。
- X Island 2.3.7 的「设置 → 代理」实际显示 **Trae 已接通**，对应「软件接入与授权」面板称为「已接入」的连接状态。原生界面证据取自设置页。
- 本次覆盖本地 IDE 的只读工具事件。全局首次授权、写入工具、审批交互、Solo 和其他系统另验。参见 [TRAE 接入指南](../integrations/trae-hooks.md)。

## Antigravity App 2.13.0

- 本机 `~/.gemini/config/hooks.json` 有 `xisland` 的五类命令。已准备同版本测试桥接路径和隔离接收端。试验后原配置逐字节恢复。
- 原生 App 停在 **Sign in**，提供 **Continue with Google** 和 **Use business account**。本轮未进入会话，实际加载 Hooks、额外授权及活动上报仍待验。
- 在 App 完成原生登录后，重新准备隔离测试，再发一条带唯一标记的本地任务。App、CLI 和 IDE 分别记结果。参见 [Antigravity 接入指南](antigravity-setup.md)。

## TRAE 国际版 3.5.87

- 核对官方英文文档和客户端的全局路径 `~/.trae/hooks.json`。实际打开了带 `.trae/hooks.json` 的独立测试工作区。2.3.7 的自动准备写入 CN 目录。
- 客户端停在「登录」入口。登录后继续核对 Hooks 加载、项目启用及真实活动。参见 [TRAE 接入指南](../integrations/trae-hooks.md)。

## VS Code Copilot Local

- 使用 VS Code 1.110.1。隔离工作区准备了八类 Local Hooks，命令使用正式 2.3.7 同版本桥接，并显式指向隔离接收端。
- 本机 Copilot Chat 0.36.2 在 VS Code 1.110.1 的 Chat 面板报告不兼容。日志指向 `chatParticipantPrivate` 接口版本。通过 VS Code 官方扩展市场在独立配置中安装了 0.38.2，日用扩展保持原样。
- 使用 0.38.2 的窗口已恢复 Chat 输入区，Session Target 显示选中 **Local**。可从命令面板找到 **Chat: Configure Hooks…**。当前窗口显示 **Signed out**，登录后继续查验 Hooks 生效和真实任务回执。参见 [VS Code Copilot Local 接入指南](vscode-copilot-setup.md)。

## 数据核对

验收前后的正式 X Island 数据库及附属文件指纹一致。有关原生日志、进程和运行库的原始证据留在本机。
