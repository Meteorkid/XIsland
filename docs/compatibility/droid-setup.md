# Factory Droid 接入 X Island

更新日期 2026-12-05

本指南以 macOS 上的 X Island 2.3.7 和本地 Factory Droid 为基线。X Island 通过 Droid 原生 hooks 观察会话和工具活动，工具权限与问答继续由 Droid 管理。

## 配置

1. 运行 `droid --version`，确认本地 CLI 可用并在 Droid 内完成登录。
2. 打开 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」，启用 Factory Droid，按提示准备配置。
3. 在 Droid 的用户级配置中核对新增的 9 类 X Island 事件。命令引用本机 `~/.xisland/bin/di-bridge` 的绝对路径，并带 `--agent droid`。

| 用户目录状态 | X Island 2.3.7 写入位置 |
| --- | --- |
| 已有 `~/.factory/hooks.json`，或者两个文件都没有 | `~/.factory/hooks.json`，事件是 JSON 顶层键 |
| 只有 `~/.factory/settings.json` | `~/.factory/settings.json` 下的 `hooks`，保留原本的配置位置 |

Droid 还可以从项目、运行时、插件及组织配置加载 hooks。个人接入使用上面的用户级位置。实际加载结果以 Droid 为准。 [Factory hooks 配置和优先级](https://docs.factory.com/harness/hooks)

## 在 Droid 确认

在本地交互会话中输入 `/hooks`，核对 User 与 Effective 中实际加载的桥接命令。需要时按客户端提示审阅该命令、启用条目或确认工作区。组织和项目的安全策略保持原样，Droid 内的工具授权仍由用户处理。

## 验证收到第一条真实活动

1. 保持 X Island 运行，在本地 Droid 发一条简短请求，例如「只回复 DROID-XISLAND-CHECK-01，不调用工具、不修改文件」。
2. 在岛上核对同一条 Factory Droid 会话，再确认接入窗口中该来源为「已接入」。
3. 如果只看到停止或空闲状态，进一步核对客户端的实际任务结果。Droid 的 `Stop` 可以续跑，空闲通知也可能来自取消。

**已有证据**。已用含 Droid 来源的合成事件验证桥接、隔离应用和历史状态。当前没有可引用的真实 Factory Droid 客户端加载与活动验收结果。 [历史验证记录](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| X Island 显示「未检测到」 | 检查 `command -v droid` 与 `droid --version`，确认能从日常终端启动，再去 X Island 点「重新检查」。 |
| 有文件但 Droid 没加载 | 用 `/hooks` 对照实际来源。检查独立文件是否采用顶层事件映射，或回退文件是否写在 `hooks` 内。备份原文件再修正读取问题，保留其他命令。 |
| 条目出现在配置中但不在 Effective | 检查该层的 hooks 开关、组织策略和客户端提示。处理后检查当前 Droid 版本是否已重新加载，必要时开启新会话。 |
| Droid 返回了文本，X Island 仍在「等待活动」 | 核对 Effective 中实际命令的路径及对应的 X Island 实例，再用新标记重试。 |
