# Pi 接入 X Island

更新日期 2026-12-13

**2.4.1 验证范围**　macOS 2.4.1 已按 X Island 进程继承的绝对 `PI_CODING_AGENT_DIR` 选择 `extensions/xisland.ts`，未设置时沿用默认目录。官方 Pi 1.3.0 读取了独立目录中的扩展，发出八类事件，实际读取测试文件并关闭会话。模型回复来自本地夹具。[本轮证据](validation-2026-12-13.md)

本指南针对 macOS 上的 Pi CLI 与 X Island 2.3.7。连接通过 Pi 的 TypeScript 扩展观察本机会话、回合和工具活动。

## 配置与授权

1. 使用 `pi --version` 确认实际 CLI。打开 X Island，在「设置 → 代理 → 软件接入与授权 → 查看与处理」中开启 Pi，点击「准备接入」。
2. 核对自动生成的 `~/.pi/agent/extensions/xisland.ts`。文件应引用可执行的 X Island 桥接程序 `~/.xisland/bin/di-bridge`。
3. 在 Pi 中正常启动或重载扩展。默认目录的可自动发现扩展可在交互会话用 `/reload` 更新。若设置了 `PI_CODING_AGENT_DIR`，Pi 会从当前 agent 目录查找扩展。macOS 版 X Island 2.3.7 的自动准备仍使用默认路径。自定义目录请先核对实际加载位置，再在保留现有文件的前提下按 Pi 官方扩展方式加载 X Island 生成的文件。 [Pi 扩展与重载](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/extensions.md) · [Pi 配置目录](https://github.com/earendil-works/pi/blob/main/packages/coding-agent/docs/configuration.md)

Pi 扩展可运行本地代码。只加载已核对来源的 X Island 扩展。若 Pi 提示工作区信任，在 Pi 审阅并由你确认。X Island 的扩展负责观察。权限和问答仍由当前 Pi 环境及其原有扩展处理。

## 验证收到真实活动

2026-12-26 另用本机 OpenClaw 随包的 Pi 0.58.0，通过独立 `PI_CODING_AGENT_DIR` 加载生成的扩展。RPC 模式下真实读取临时文件，X Island 收到 6 条活动、一个完成的 read 和会话结束。没有调用外部模型。此结果只覆盖该副本和启动模式。

1. 保持 X Island 运行，在 Pi 中开始一个新会话。
2. 发送「请只回复 PI-XISLAND-CHECK-01，不调用工具、不修改文件。」
3. 在 X Island 中找到本次新的 **Pi** 会话，并在「查看与处理」检查「已接入」。匹配本轮标记或时间。`agent_end` 后可能还会续跑，收到确认空闲的 `agent_settled` 后才更新为空闲。

2026-10-17 在 macOS arm64 上使用官方 Pi 1.3.0 CLI 和隔离的本地模拟模型，验证了自动发现扩展、原生读取、8 类活动及 RPC 切换会话。原生复跑使用临时 Node 桥与另一个打包钩子。X Island 2.3.7 的 macOS 桌面链路、Windows 原生链路与真实模型服务仍待单独验收。 [Pi 隔离实测记录](../windows/evidence/pi-native-integration-2026-10-17.md)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 未检测到 Pi | 检查 `command -v pi` 与版本输出。确认 X Island 能看到实际 CLI，点「重新检查」。 |
| 扩展文件存在，Pi 没加载 | 对比当前 `PI_CODING_AGENT_DIR` 和默认目录，核对本次启动是否禁用了扩展，再从实际加载目录重载。 |
| 目录下同名文件已经自行修改 | 保留该扩展，备份后确认哪一个应该加载。核对用户级和项目级是否都加载同一套 X Island 扩展，避免重复活动。 |
| Pi 有回复，岛上还在等待活动 | 看扩展加载报错及桥接路径，确认 X Island 正在运行。重启 Pi 或重载自动发现的扩展后，新开会话用新标记重试。 |

可向本机 Agent 复制[Pi 配置提示](llm-setup-prompts.md#pi)。
