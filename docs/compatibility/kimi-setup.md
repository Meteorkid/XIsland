# Kimi Code CLI 接入 X Island

更新日期 2026-12-05

本指南以 macOS 上的 X Island 2.3.7 为基线。Kimi Code CLI 的 Node.js 和旧 Python 入口共用 X Island 的 Kimi 来源，各自使用独立的配置文件和事件表。任务、权限审批和问答仍在 Kimi 中处理。

## 配置

1. 执行 `kimi --version`，也可使用实际安装的 `kimi-code --version`。结合安装来源区分 Node.js 与旧 Python 版，两者都可能使用 `kimi` 命令。
2. 先启动一次已安装的客户端并确认能进入本地会话。它需要已经生成相应的 `config.toml`，X Island 只更新现有文件。
3. 在 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」中启用 Kimi Code，按提示准备配置。
4. 核对实际运行时的文件，以及 X Island 添加的 `[[hooks]]` 区块。命令引用本机桥接程序的绝对路径。

| 运行时 | 配置文件 | X Island 命令及事件 |
| --- | --- | --- |
| 旧 Python | `~/.kimi/config.toml` | `--agent kimi`，13 类观察事件 |
| Node.js | `~/.kimi-code/config.toml`，或 X Island 进程继承了绝对 `KIMI_CODE_HOME` 时的该目录 `config.toml` | `--agent kimi --adapter kimi_code`，20 类事件 |

两种运行时并存时，请保留独立文件。X Island 会在各自已经存在的文件维护对应区块。若终端和 X Island 使用不同的 `KIMI_CODE_HOME`，先核对双方实际路径再配置。 [Node.js 数据路径](https://github.com/MoonshotAI/kimi-code/blob/main/docs/en/configuration/overrides.md) · [Python 配置文件](https://moonshotai.github.io/kimi-cli/en/configuration/config-files.html)

## 在 Kimi 中确认

保持各自版本的登录和权限模式。新开本地会话，让正在使用的客户端加载相应的 hooks。Node 版可按该版本的配置重载流程刷新。如果客户端提示确认，核对命令来源与桥接路径，由你在 Kimi 内处理。 [Node.js hooks](https://github.com/MoonshotAI/kimi-code/blob/main/docs/en/customization/hooks.md) · [Python hooks](https://moonshotai.github.io/kimi-cli/en/customization/hooks.html)

较新事件表中出现的 `PermissionRequest` 和 `PermissionResult` 在这里用于观察权限状态，执行决定由 Kimi 负责。

## 验证收到第一条真实活动

1. 保持 X Island 运行，在要验收的 Kimi 版本里开启本地新会话。
2. 发送「只回复 KIMI-XISLAND-CHECK-01，不调用工具，不修改文件」。
3. 在 X Island 核对同一条 Kimi 会话与标记，然后在接入窗口查看「已接入」。若同时使用两种运行时，分别用不同标记核对。

**已实测**。Node.js 2.1.1 的原生 ACP 和 Web API 使用隔离的本地模拟模型通过了部分测试。同一构建覆盖 20 类事件、66 次原生投递及 49 次应用和历史记录检查，包含 Read、部分后台代理和排队生命周期。真实模型服务商、浏览器界面、完整任务树和岛上控制仍待验。旧 Python 入口已有配置与桥接合约测试，原生客户端尚待核对。 [公开验收记录](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| X Island 找不到 TOML 文件 | 先在实际版本中完成初始化。若使用绝对 `KIMI_CODE_HOME`，核对 X Island 进程也收到同一个值，再重新检查和准备。 |
| 显示格式、配置变化或路径冲突 | 分开两种运行时的文件，检查是否用符号链接等方式指向了同一文件。备份原文件并核对 X Island 区块是否被手动改过。关闭正在同时写设置的操作，再重试准备配置。 |
| 客户端拒绝加载某类事件 | 核对 Node 和 Python 文件是否混入另一套事件，记录客户端版本与拒绝的事件。恢复可用的文件后，仅使用该运行时支持的配置。 |
| hooks 已加载，但 X Island 仍在等待活动 | 核对命令引用的绝对桥接路径、`--adapter kimi_code` 是否只用于 Node 配置。确认当前是本地进程，然后新开会话用不同的标记重试。 |
