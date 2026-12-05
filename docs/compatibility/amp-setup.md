# Amp 接入 X Island

更新日期 2026-12-05

本指南适用于 macOS 上的 X Island 2.3.7 和 Amp 本地插件。X Island 目前观察本地线程开始、模型回合开始、工具结果与回合结束四类事件。工具许可由 Amp 处理。

## 配置与启用

1. 在终端用 `amp --version` 确认本机 CLI 可用。打开 X Island，在「设置 → 代理 → 软件接入与授权 → 查看与处理」中开启 Amp，然后点击「准备接入」。
2. 核对 `~/.config/amp/plugins/xisland.ts`。当 X Island 进程继承了绝对路径 `XDG_CONFIG_HOME` 时，文件应在 `$XDG_CONFIG_HOME/amp/plugins/xisland.ts`。脚本调用本机 `~/.xisland/bin/di-bridge` 的绝对路径。
3. 在本机 Amp 中检查插件来源。支持相应命令的版本可运行 `amp plugins list`，核对加载的 `xisland` 及其来源。修改后在 Amp 命令面板选 **plugins: reload**，或正常重新打开客户端。 [Amp 插件位置、优先级与重载](https://ampcode.com/docs/customize/plugins)

Amp 插件会运行本地代码。启用前确认文件来自本机 X Island，并审阅桥接路径。项目中同名插件可能优先于全局插件，当前项目开启了其他插件时请按 Amp 的策略处理。X Island 插件只观察事件，审批留在 Amp。

## 验证收到真实活动

1. 保持 X Island 运行，在 Amp 本机执行环境开启新线程。
2. 发送「请只回复 AMP-XISLAND-CHECK-01，不调用工具、不修改文件。」
3. 在 X Island 找到刚才的 **Amp** 线程，并在「查看与处理」检查是否显示「已接入」。匹配本次提示标记或发生时间。Amp 回合结束后，线程是否最终完成还要按客户端状态判断。

生成插件和模拟 Amp 宿主的观察测试已通过。实际 Amp 客户端加载、真实模型活动和其他插件叠加场景仍待验。

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 未检测到 Amp | 用 `command -v amp` 和 `amp --version` 核对 CLI 路径。确认 X Island 能找到这个本机客户端，再点「重新检查」。 |
| 找不到 `xisland.ts`，或列表中没有它 | 比较 Amp 与 X Island 的配置目录。确认版本支持本地插件，重新准备并重载，然后看加载结果。 |
| 路径里已有自己写的同名插件 | X Island 保留归属不明的文件。先确认全局和项目插件中哪个会生效，备份后再处理冲突。 |
| 插件显示已加载，岛上没有本轮活动 | 确认线程使用本机执行环境。查 Amp 日志是否有 `remote-executor` 或桥接不可用提示。核对桥接可执行和 X Island 正在运行，再新开线程重试。 |

可向本机 Agent 复制[Amp 配置提示](llm-setup-prompts.md#amp)。
