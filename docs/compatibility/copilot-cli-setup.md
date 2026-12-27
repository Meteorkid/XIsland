# GitHub Copilot 接入 X Island（VS Code 与 CLI）

更新日期 2026-12-26

本指南适用于 X Island 3.0.0。VS Code 新版 Copilot 与独立 CLI 的个人 hooks 共用一个入口。旧 Local 仍有[独立指南](vscode-copilot-setup.md)，远程、容器和云端环境需另验。参阅[微软迁移说明](https://code.visualstudio.com/docs/agent-customization/hooks#existing-local-hooks)和 [GitHub 配置参考](https://docs.github.com/en/copilot/reference/hooks-configuration)。

## 配置

1. 使用编辑器时先检查 VS Code 或 Insiders 是否有 GitHub 的内置 Copilot Chat 扩展，确认实际使用的会话类型。使用终端时检查 `command -v copilot` 和 `copilot --version`。单独的编辑器启动器不证明 CLI 已安装。在「软件接入与授权」开启 **Copilot (VS Code / CLI)**，按提示准备。两端共存时只配置一次。
2. 核对 X Island 生成的用户级 `~/.copilot/hooks/xisland.json`。如果 X Island 进程继承了绝对路径 `COPILOT_HOME`，则目标是 `$COPILOT_HOME/hooks/xisland.json`。CLI 和 X Island 应使用同一个配置目录。在启动 CLI 的终端可用 `printf '%s\n' "${COPILOT_HOME:-$HOME/.copilot}/hooks/xisland.json"` 核对实际路径。
3. 文件由 X Island 合并管理，包含 `version: 1`、12 类 camelCase 观察事件和指向本机 `~/.xisland/bin/di-bridge` 的命令。命令使用 `--agent copilot_cli`。保持其他用户级、仓库级和组织托管配置。 [GitHub Copilot CLI hooks 位置与格式](https://docs.github.com/en/copilot/reference/hooks-reference)

## 在原客户端核对与授权

在编辑器重新加载窗口，进入新版 Copilot 会话。使用 CLI 时另开一次 `copilot`。在正在使用的客户端完成登录和必要的工作区信任，只确认审阅过的配置。X Island 观察任务和工具，权限与组织策略仍在 Copilot 中处理。详见 [GitHub 用户指南](https://docs.github.com/en/copilot/how-tos/copilot-cli/use-copilot-cli/overview)。

## 验证收到真实活动

1. 保持 X Island 运行。编辑器发送「请只回复 XI-VSC-CHECK-01」，独立 CLI 另发「请只回复 XI-CLI-CHECK-02」。只测试实际使用的一端也可以。
2. 逐条核对新标记、会话和时间。两端在 X Island 使用一个来源，不能靠一端的「已接入」推断另一端也已上报。再让客户端读取一个测试文件，确认同一条工具记录只出现一次。
3. `agentStop` 或后台空闲只提供回合观察。会话关闭以相应的主会话结束事件为准。

2026-12-26 验证了 VS Code 1.151.1 内置清单、独立 CLI 启动器识别、两端共用注册及 12 类观察事件的配置契约。模拟宿主通过真实桥接进程和隔离的 X Island 接收器核对了重复投递、工具归属和结束状态。本机无可独立运行的 CLI，未在真实账号发起任务。

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 未检测到独立 CLI | 在实际终端确认 `copilot` 路径、版本和登录状态，再点「重新检查」。VS Code 扩展可以按它自己的指南接入。 |
| 待配置或检查失败 | 比较两边的 `COPILOT_HOME` 和实际 hooks 文件，核对 JSON 可解析、桥接程序可执行及目录权限。先备份并解决冲突，再点「准备接入」。 |
| 目录信任或团队政策提示 | 核对当前项目以及实际被加载的用户与仓库 hooks，按 Copilot 的原生流程和组织策略处理。 |
| CLI 已回复，X Island 仍等待活动 | 查看 CLI 的 hook 读取或执行诊断，确认是本机新会话、路径无误。修改后重开 CLI，发送新的标记。 |

可向本机 Agent 复制[GitHub Copilot CLI 配置提示](llm-setup-prompts.md#github-copilot-cli)。
