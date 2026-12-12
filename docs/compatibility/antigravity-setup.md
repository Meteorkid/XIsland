# Google Antigravity 接入 X Island

更新日期 2026-12-12

本指南针对 macOS 上的 X Island 2.3.7 与本地 Antigravity App、CLI 和 IDE。三个入口共用 Antigravity 的全局 hooks 文件。Gemini CLI 继续使用它自己的用户设置。 [Google Antigravity hooks](https://antigravity.google/docs/hooks)

## 配置

1. 运行实际使用的 Antigravity 入口并完成登录。CLI 可用 `agy --version` 核对。
2. 在 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」中启用 Antigravity，然后按提示准备配置。
3. 核对 `~/.gemini/config/hooks.json` 顶层的 `xisland` 命名分组，其中包含 `SessionStart`、`PreInvocation`、`PreToolUse`、`PostToolUse` 和 `Stop`。命令引用本机桥接程序的绝对路径，并带 `--agent antigravity`。应用会合并这个分组，保留其他分组。
4. 保留当前工作区的 `.agents/hooks.json` 和插件原有配置。全局文件适合在本机几个 Antigravity 入口共用，工作区 hooks 另有自己的作用范围。

## 在原客户端确认

- **CLI**。在交互会话中输入 `/hooks`，核对全局 `xisland` 分组及其启用状态。
- **IDE**。在 Agent 侧栏的「… → Customizations → Hooks」核对已启用的条目。
- **App**。核对全局 `~/.gemini/config/hooks.json` 后开启一条本地会话。App 也会读取工作区根目录的 `.agents/hooks.json`，请检查是否有重复的 `xisland` 命令或 `enabled: false`。原客户端出现信任或启用提示时，先审阅命令与来源，再在原处确认。

X Island 通过这条入口观察活动。工具权限、审批与问答在 Antigravity 中处理。 [Antigravity 各客户端的 hooks 管理](https://antigravity.google/docs/hooks)

## 验证收到第一条真实活动

1. 在实际使用的本地 Antigravity App、CLI 或 IDE 中新开会话，发送「只回复 ANTIGRAVITY-XISLAND-CHECK-01，请勿调用工具或改文件」。
2. 回到 X Island，查找同一条 Antigravity 会话，再查看来源是否显示「已接入」。如果同时使用多个 Antigravity 入口，分别换一个标记验收。
3. `Stop` 表示本轮停止生成，单凭它不能判定任务成功。核对具体活动及客户端结果。

2.4.0 在同一步并行调用工具时，优先按 `toolCall.id` 配对开始和结束。旧版没有该标识时按 `stepIdx` 尝试配对。可用两次并行只读调用核对，检查两条记录是否各自完成。缺少调用标识时，不能据此保证并行归属准确。

**验收状态（2026-12-05）**。在 macOS 确认 Antigravity App 2.13.0 可启动，全局已有五类 X Island hooks。验收时将五类测试命令配置为指向隔离接收端。客户端停在登录页，实际加载和活动上报仍待验。CLI 和 IDE 分别验收。当前官方事件表还列出 `PostInvocation`，2.3.7 未配置该事件。 [实机记录](native-agent-validation-2026-12-05.md#antigravity-app-2130) · [官方事件列表](https://antigravity.google/docs/hooks#supported-events)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 「未检测到 Antigravity」 | 打开本机实际使用的 App 或 IDE，或在终端核对 `command -v agy` 和版本。回 X Island 点「重新检查」。 |
| App 停在 **Sign in** | 使用 App 提供的 **Continue with Google** 或 **Use business account** 完成登录。回到客户端后打开本地会话，再验证活动。 |
| 「待配置」或文件内没有 `xisland` | 核对文件是 `~/.gemini/config/hooks.json`。确认桥接程序可执行及目录可写，然后重试准备。格式有误时先备份并修正相应内容。 |
| 文件有分组，实际未加载 | 在对应客户端复核启用状态、原生确认及工作区策略。CLI hooks 走全局 hooks 文件，CLI 自身的 `~/.gemini/antigravity-cli/settings.json` 用于其他设置。确认后开启新会话。 |
| 有回复、岛仍无活动 | 核对启用的 `xisland` 分组是否引用当前桥接绝对路径。保持 X Island 运行，在同一实际客户端用新标记重试。 |
