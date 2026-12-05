# OpenCode 接入 X Island

更新日期 2026-12-05

本指南针对 macOS 上的 X Island 2.3.7 与运行在本机的 OpenCode。OpenCode 插件在会话实际运行的实例中加载。使用桌面前端连接另一台机器时，先确认工具和插件在哪台机器上运行。

## 配置

1. 打开 X Island 和本机 OpenCode。在 X Island 进入「设置 → 代理 → 软件接入与授权 → 查看与处理」，开启 OpenCode。选择「准备接入」或「自动完成配置」。
2. 核对生成的 `~/.config/opencode/plugins/xisland.js`。如果 X Island 进程继承了绝对路径 `XDG_CONFIG_HOME`，则生成在 `$XDG_CONFIG_HOME/opencode/plugins/xisland.js`。插件中的桥接命令应指向本机 `~/.xisland/bin/di-bridge` 的绝对路径。
3. 核对 OpenCode 运行实例使用同一个配置目录。默认全局 `plugins/` 目录里的插件由 OpenCode 发现。配置完成后重新加载插件，或正常退出并重新打开本机 OpenCode，再启动新会话。桌面版连接既有服务器时，需核对服务器实际加载的配置。 [OpenCode 插件发现与重载](https://opencode.ai/docs/plugins/)

## 授权与作用范围

先检查插件路径和要执行的桥接程序。客户端提示确认插件来源或工具许可时，请在 OpenCode 中按原有规则处理。X Island 的插件可用当前实例的 SDK 处理已识别的权限请求与问答。实际请求出现后，核对所属会话和操作再作决定。计划审查及其他未匹配的交互继续在原客户端内完成。

## 验证收到真实活动

1. 保持 X Island 运行，在刚重新加载的本机 OpenCode 中打开新会话。
2. 发送「请只回复 OPENCODE-XISLAND-CHECK-01，不调用工具、不修改文件。」需要重试时更换编号。
3. 在 X Island 里按来源 **OpenCode**、会话标题或发生时间，找到本轮新活动。回到「查看与处理」确认「已接入」。如果要单独验收权限或问答，需在安全的测试项目中观察原生请求与原实例收到的结果。

2026-10-17 在 macOS arm64 上用官方 OpenCode CLI 1.19.3 和本地模拟模型，验证了批准读取、拒绝读取及三题回答经原生 SDK 回传。该测试使用另外的打包钩子和临时 Node TCP 桥。X Island 2.3.7 的 macOS 桌面链路、真实外部模型和完整计划交互仍待单独验收。 [OpenCode 隔离实测记录](../windows/evidence/opencode-native-macos-2026-10-17.md)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 待配置，或插件文件没出现 | 核对 OpenCode 是否装在本机、X Island 是否能找到客户端。对比两边实际配置目录与桥接路径，再点「准备接入」。 |
| 同名文件内容由自己维护 | 先备份并确认归属，保留该文件及其他插件。避免把项目插件和全局插件重复加载。 |
| OpenCode 有回复，岛上仍等待活动 | 确认当前会话在加载该插件的本机实例。检查插件文件和可执行桥接路径，查看客户端加载报错。重新加载后用新编号重试。 |
| 旧配置仍显式注册同一个插件 | 核对自动发现的目录和 `opencode.json(c)` 中的旧引用。只处理能确认属于 X Island 的重复引用，保留其他配置。 |
| 任务可见，审批或提问没有回到原会话 | 在 OpenCode 处理当次请求，记录客户端版本及请求类型。活动验证与该交互的原生回传分别核对。 |

可向本机 Agent 复制[OpenCode 配置提示](llm-setup-prompts.md#opencode)。
