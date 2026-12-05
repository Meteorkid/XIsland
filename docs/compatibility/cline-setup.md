# Cline 接入 X Island

更新日期 2026-12-05

本指南针对 macOS 上的 X Island 2.3.7 与本地 VS Code 的 Cline 扩展。X Island 生成 Cline 扩展的事件脚本。独立 Cline CLI 和 SDK 有各自的配置位置与输入协议，实际接入需单独验收。 [Cline 扩展与 CLI 的 hook 差异](https://github.com/cline/cline/blob/main/docs/customization/clineignore.mdx)

## 配置

1. 在本机 VS Code 安装并打开 Cline 扩展，确认扩展可以开始本地任务。打开 X Island，在「设置 → 代理 → 软件接入与授权 → 查看与处理」中开启 Cline，然后点「准备接入」。
2. 核对 macOS 文稿目录中的 `Cline/Hooks`（通常为 `~/Documents/Cline/Hooks`）。X Island 写入 `TaskStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`TaskComplete` 和 `TaskCancel` 六个无扩展名的脚本。核对脚本具有执行权限，命令指向本机可执行的 `~/.xisland/bin/di-bridge`，来源标识为 `--agent cline`。
3. 生成程序会保留同名的用户脚本并提示冲突。已有事件脚本需要先确认归属，再决定保留或调整。工作区的 `.clinerules/hooks/` 仍由该项目管理。

## 在 Cline 中确认

在 VS Code 打开 Cline 的设置，进入 **Feature Settings → Enable Hooks**。启用前查看当前全局和工作区的脚本，确认它们属于你信任的来源。Cline 的模型授权与工具审批仍按原生流程处理。X Island 只获得任务和工具活动。 [Cline 官方扩展 hooks 说明](https://github.com/cline/cline/blob/main/.clinerules/hooks/README.md)

## 验证收到真实活动

1. 保持 X Island 运行，按 Cline 的提示重新加载 VS Code 窗口或重新开启 Cline。
2. 在 Cline 开始**新任务**，发送「请只回复 CLINE-XISLAND-CHECK-01，不调用工具、不修改文件。」
3. 在 X Island 中按 **Cline** 来源、任务标记或发生时间确认本轮活动，再到「查看与处理」核对「已接入」。

六类扩展事件的桥接契约、脚本生成与可执行安装已有自动化验证。真实扩展版本的加载和任务上报、独立 CLI/SDK 及完整交互仍待实测。

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 未检测到 Cline | 确认安装的是本机 VS Code 的 Cline 扩展，打开它后回 X Island 点「重新检查」。 |
| 脚本未生成，或检查失败 | 核对 X Island 能访问文稿中的 `Cline/Hooks`，检查是否已有同名脚本。先保留已存在文件并核对归属，再点「准备接入」。 |
| 已生成，任务还没上报 | 检查 Cline 的 Enable Hooks、脚本执行权限与实际路径，以及 X Island 是否运行。重新加载后开一个新任务，用不同编号验证。 |
| 使用 CLI 或别的编辑器，路径不一致 | 先确定实际客户端和配置路径。VS Code 扩展脚本的证据只用于对应路线。 |

可向本机 Agent 复制[Cline 配置提示](llm-setup-prompts.md#cline)。
