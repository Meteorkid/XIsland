# VS Code Copilot Local 接入 X Island

更新日期 2026-12-26

**先检查会话类型。** 基于 2.5.2 的未发布修复可以在 VS Code 与 Insiders 的应用包内核对 GitHub 的 Copilot Chat 扩展清单。仅发现内置扩展时，X Island 不自动写入旧 Local 配置，也不会将其当成已登录或已收到任务。只有现有 Local 会话适用下方注册方法。新 Copilot 运行时请按[微软的迁移说明](https://code.visualstudio.com/docs/agent-customization/hooks#existing-local-hooks)核对。

此处只适用于 **Local** 会话。新版 VS Code Copilot 和独立 CLI 在未发布源码中共用[个人 hooks 配置](copilot-cli-setup.md)。不要同时为同一会话重复注册两套观察器。SSH、容器、云端和其他宿主需分别核对。

## 配置

1. 在本机 VS Code 或 VS Code Insiders 打开并登录 GitHub Copilot 扩展，确认可打开 Local 会话。打开 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」，开启 VS Code Copilot 后点「准备接入」。
2. X Island 生成 `~/.xisland/hooks/vscode-local.json`。其中八类观察事件调用 `~/.xisland/bin/di-bridge` 的绝对路径，并使用 `--agent copilot --adapter vscode_local`。
3. 在 VS Code 的命令面板打开 **Preferences: Open User Settings (JSON)**，核对实际活动 profile 的用户设置。旧版会在受支持的 Code、Code - Insiders 用户目录和已存在的命名 profile 中注册 `chat.hookFilesLocations` 下的 `"~/.xisland/hooks/vscode-local.json": true`。自动配置会保留其他字段和 JSONC 注释。显式关闭这一条或配置格式损坏时，先审阅对应设置再重试。

VS Code 的上游文档已将 Local 标为弃用，计划于 2027 年 2 月移除。`chat.hookFilesLocations` 是 Local 的发现入口。只有新 Copilot harness 的版本需要分别验证其接入。 [VS Code Local 与 Copilot hooks 说明](https://code.visualstudio.com/docs/agent-customization/hooks#existing-local-hooks)

在本次未发布修复中，自动注册仅作用于检测到用户安装 Copilot 扩展的版本。正式版与 Insiders 同时安装时请按版本分别核对。仅内置扩展的另一版不会收到旧配置。切换版本后需重新验证当前来源的活动。

## 在 VS Code 核对与授权

保存工作后，按 VS Code 提示重新加载窗口或打开新会话，选择本地 **Local**。核对用户级 hooks 执行设置和工作区信任状态。客户端出现启用或信任提示时，先检查设置来源与脚本路径，再在 VS Code 内确认。组织托管策略按 VS Code 原有规则处理。X Island 的这一入口用于活动观察，工具许可仍由 VS Code 处理。

## 验证收到真实活动

1. 保持 X Island 运行，在 VS Code 中打开本地工作区，创建新的 **Local** 聊天。
2. 发送「请只回复 VSCODE-LOCAL-XISLAND-CHECK-01，不调用工具、不修改文件。」
3. 在 X Island 看到这轮 **VS Code Copilot** 新会话后，回到「查看与处理」核对是否显示「已接入」。匹配活动标记或发生时间。主 Stop 和子代理停止按来源区分，主任务以实际结束事件为准。

八类 Local 事件和用户设置注册经过契约测试，主 Stop 曾使用合成载荷验证真实桥接程序、隔离 X Island 和 SQLite 留痕。真实客户端各 harness、远程环境与完整交互仍需单独验收。

**2026-12-05 macOS 核对**。VS Code 1.110.1 搭配 Copilot Chat 0.36.2 会在 Chat 面板提示版本不兼容。官方扩展市场为 1.110.1 安装的 0.38.2 已能打开 Chat 并选中 **Local**。隔离窗口未登录，真实活动仍待验。 [实机记录](native-agent-validation-2026-12-05.md#vs-code-copilot-local)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 未检测到 | 检查本机 VS Code/Insiders 是否装有 GitHub Copilot 或 Copilot Chat 扩展。打开实际使用的 profile，再回 X Island 点「重新检查」。 |
| Chat 提示扩展版本不兼容 | 在扩展面板检查 Copilot Chat 版本，安装官方市场为当前编辑器提供的兼容版本，重载并确认 Chat 可用，再检查 Local 会话。 [官方版本兼容说明](https://marketplace.visualstudio.com/items?itemName=GitHub.copilot#version-compatibility) |
| Chat 显示 **Signed out** | 在 VS Code 点 **Sign in to use AI features** 完成 GitHub 登录。回到 Local 会话后确认工作区信任和 Hooks 设置，再发测试任务。 |
| 自动配置失败 | 核对可执行桥接、`vscode-local.json` 以及各现有用户设置文件是否可解析。若某个 profile 显式关闭该路径，先确认原有选择，再决定是否修改并重试。 |
| 主目录里的配置存在，仍等待活动 | 核对本次会话是否为 Local、是否使用受支持的用户数据目录以及是否受信任或受组织策略管理。重新加载窗口，用不同编号重试。 |
| 当前会话只有 Copilot、Agent Host 或远程运行目标 | 查客户端提供的运行目标。Local 已不可选的版本可记录需要另验的入口，原配置和策略仍可保留。 |

可向本机 Agent 复制[VS Code Copilot 配置提示](llm-setup-prompts.md#vs-code-copilot)。
