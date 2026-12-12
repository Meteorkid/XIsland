# TRAE CN 与国际版接入 X Island

更新日期 2026-12-12

macOS 版 X Island 2.4.0 会按已安装的 IDE 版本准备用户级文件。仅安装一个版本就只处理一份，同时安装会分别检查。2.3.11 只自动准备 CN 版。Solo 仍需在客户端单独核对。TRAE Work 用户请查看[豆包工作指南](../compatibility/doubao-work-setup.md)。

| 发行版 | 用户级文件 | 实测范围 |
| --- | --- | --- |
| TRAE CN | `~/.trae-cn/hooks.json` | 3.4.25、3.4.28 实测了项目级启用、会话和工具事件，详见下文 |
| [TRAE 国际版](https://docs.trae.ai/ide/hook-configuration-reference) | `~/.trae/hooks.json` | 3.5.87 仅打开了测试工作区，真实加载与上报待登录后验证 |

## 准备配置

1. 打开实际使用的 TRAE 和 X Island。如果 TRAE CN 起始页是「我的助理」，先从 macOS 菜单栏用「文件 → 新建 IDE 窗口」进入本地 IDE。在 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」开启 TRAE，点击「准备接入」或「自动完成配置」。
2. 按上表核对用户级文件。X Island 在其中合并 `version: 1` 的六类事件，命令使用本机桥接程序的绝对路径及 `--agent trae --adapter trae_cn`。两版共用该事件解析器名称。
3. TRAE 的项目级配置是当前工作区的 `<项目>/.trae/hooks.json`。如果同时启用项目级、用户级或从 Claude Code 导入的 hooks，请核对实际加载来源，避免重复执行同一组 X Island 命令。 [TRAE CN Hook 配置参考](https://docs.trae.cn/ide_hook-configuration-reference)

六类原生活动覆盖 `SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`Stop` 和 `Notification`。TRAE 的 Claude Code 兼容入口有不同的审批协议，覆盖范围见[兼容性总览](../compatibility/README.md#交互回传边界)。

## 客户端启用与授权

1. 在对应的 IDE 窗口打开「设置 → Hooks → 配置 → 全局」，核对 `hooks.json` 中的 X Island 命令。首次启用时，在 TRAE 的安全提示中审阅命令，再确认启用。
2. 如果使用项目配置，先审阅对应目录。尚未信任时，在 TRAE 中只确认这个目录可信。然后到「设置 → Hooks → 配置 → 项目」启用该文件，首次启用时审阅并确认安全提示。 [TRAE 目录信任说明](https://docs.trae.cn/ide_auto-run-and-security)
3. 保留正常的工具审批设置。遇到 Hook 执行失败，先到「设置 → Hooks → 运行方式 → 查看日志」查看 `Agent Hooks` 输出，检查桥接路径、执行权限及连接是否被沙箱限制。 [TRAE Hook 管理说明](https://docs.trae.cn/ide_automate-actions-with-hooks)

## 验证真实活动

在本地 IDE 会话发送「只回复 TRAE-XISLAND-CHECK-01，勿调用工具或读写文件」。到 X Island 核对同一来源的新会话、任务标记与接入状态。双版本共用一行，请各用不同标记，分别核对。2.3.7 的「设置 → 代理」显示「已接通」，「软件接入与授权」面板使用「已接入」。

**2026-12-05 macOS 实测**使用 TRAE CN 3.4.25 的本地 IDE 与 X Island 2.3.7。测试在单独的项目目录启用六项 X Island Hook，用户在 TRAE 的「安全警示」中确认启用，保持「沙箱运行」。真实模型原样回复测试标记。同一轮的 `SessionStart`、`UserPromptSubmit`、`Stop` 和 `Notification`（`idle_prompt`）均执行成功。隔离 X Island 收到带同一标记的 TRAE CN 会话，最终状态为空闲。

同日用 TRAE CN 3.4.28 补测一次真实 `Read`。客户端继续使用此前确认的项目 Hook，未再次弹窗。原生日志中 `PreToolUse` 与 `PostToolUse` 对应同一调用，X Island 隔离库保存一条已完成的工具记录，设置中的 Trae 行显示「已接通」。 [工具与状态回执](../compatibility/native-agent-validation-2026-12-05.md#trae-cn-3428)

两轮均保留原有的全局 Hook 和 Claude Code 导入，多路事件按会话归并。各来源独立运行、写入工具、审批交互、国际版和 Solo 仍待分别实测。 [3.4.25 会话活动记录](../compatibility/native-agent-validation-2026-12-05.md#trae-cn-3425) · [兼容性矩阵](../compatibility/agent-matrix.json)

## 失败后如何重试

| 现象 | 重试方法 |
| --- | --- |
| 仅有国际版或 Solo，界面显示「查看步骤」 | 核对实际使用的发行版。2.3.11 只自动准备 CN。2.4.0 支持国际版，Solo 仍需手动核对，勿把其他版文件直接复制过去。 |
| 提示版本或旧条目冲突 | 查明 `hooks.json` 的版本和已存在的命令，备份后只修正可确认归属的 X Island 项，再点「准备接入」。 |
| TRAE Hooks 中找不到新条目 | 核对用户级及当前工作区实际读取的来源，按客户端提示确认启用或重载。 |
| 项目 Hook 文件存在但开关不可用 | 打开对应的本地工作区。审阅配置后，在 TRAE 中确认该目录可信，再回到 Hooks 设置启用对应配置。 |
| TRAE 有回复，X Island 仍在等待活动 | 查看 `Agent Hooks` 输出，核对桥接是否执行及能否连接 X Island，在本地新会话使用新标记重试，然后点「重新检查」。 |
| 同一任务出现重复活动 | 核对用户、项目及导入的配置是否均运行同一组 X Island hooks，保留第三方命令，仅整理能确认归属的重复条目。 |

## 关闭与恢复

关闭 TRAE 后，X Island 会移除两份用户级配置中可确认归属的 X Island 条目。项目文件、Claude Code 导入和客户端信任保持原样。仍在运行的旧命令不再产生 X Island 提醒，审批交回 TRAE。若要停止旧项目命令执行，请在对应 IDE 里停用该项目的 X Island Hook。恢复时重新启用该来源，核对当前文件后新建会话。

## 复制给 LLM

~~~text
请帮我检查 TRAE IDE 与 X Island 的接入，先核对两款软件的版本。确认发行版、实际读取的用户级和项目级 hooks 文件。优先让 X Island 准备配置，核对六条 X Island 桥接命令。编辑前备份，保留第三方 hooks 和其他设置。让我在 TRAE 中确认启用与信任，再用只回显唯一标记的真实任务检查活动和「已接入」。分别报告文件、客户端确认、活动证据和剩余卡点。
~~~
