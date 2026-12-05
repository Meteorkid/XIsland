# GitHub Copilot CLI 接入 X Island

更新日期 2026-12-05

本指南针对 macOS 上的 X Island 2.3.7 与独立的 `copilot` 命令。使用 VS Code Local 会话时，见 [VS Code Copilot Local 接入](vscode-copilot-setup.md)。

## 配置

1. 在终端执行 `command -v copilot` 和 `copilot --version`，确认本机 CLI 可用。打开 X Island，在「设置 → 代理 → 软件接入与授权 → 查看与处理」中开启 GitHub Copilot CLI，然后点「准备接入」。
2. 核对 X Island 生成的用户级 `~/.copilot/hooks/xisland.json`。如果 X Island 进程继承了绝对路径 `COPILOT_HOME`，则目标是 `$COPILOT_HOME/hooks/xisland.json`。CLI 和 X Island 应使用同一个配置目录。在启动 CLI 的终端可用 `printf '%s\n' "${COPILOT_HOME:-$HOME/.copilot}/hooks/xisland.json"` 核对实际路径。
3. 文件由 X Island 合并管理，包含 `version: 1`、12 类 camelCase 观察事件和指向本机 `~/.xisland/bin/di-bridge` 的命令。命令使用 `--agent copilot_cli`。保持其他用户级、仓库级和组织托管配置。 [GitHub Copilot CLI hooks 位置与格式](https://docs.github.com/en/copilot/reference/hooks-reference)

## 在 CLI 核对与授权

正常启动新的交互式 `copilot` 会话，通过 CLI 登录。如出现目录信任提示，先确认目录和其中能运行的配置，再由你决定是否信任。X Island 的 hooks 观察任务活动，权限请求和组织约束继续由 Copilot CLI 处理。 [GitHub Copilot CLI 使用说明](https://docs.github.com/en/copilot/how-tos/copilot-cli/use-copilot-cli/overview)

## 验证收到真实活动

1. 保持 X Island 运行，在本机 Copilot CLI 发一条「请只回复 COPILOT-CLI-XISLAND-CHECK-01，不调用工具、不修改文件。」
2. 按本轮标记、会话标题或开始时间在 X Island 查找 **GitHub Copilot CLI** 活动，再检查该行显示「已接入」。
3. `agentStop` 或后台空闲只提供回合观察。会话关闭以相应的主会话结束事件为准。

12 类观察事件及合并配置通过契约测试，主 Stop 通过合成载荷的真实桥接、隔离应用和 SQLite 验证。真实 Copilot CLI 版本的加载、工具并发归属及审批回传仍需实测。

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 未检测到独立 CLI | 在实际终端确认 `copilot` 路径、版本和登录状态，再点「重新检查」。VS Code 扩展可以按它自己的指南接入。 |
| 待配置或检查失败 | 比较两边的 `COPILOT_HOME` 和实际 hooks 文件，核对 JSON 可解析、桥接程序可执行及目录权限。先备份并解决冲突，再点「准备接入」。 |
| 目录信任或团队政策提示 | 核对当前项目以及实际被加载的用户与仓库 hooks，按 Copilot 的原生流程和组织策略处理。 |
| CLI 已回复，X Island 仍等待活动 | 查看 CLI 的 hook 读取或执行诊断，确认是本机新会话、路径无误。修改后重开 CLI，发送新的标记。 |

可向本机 Agent 复制[GitHub Copilot CLI 配置提示](llm-setup-prompts.md#github-copilot-cli)。
