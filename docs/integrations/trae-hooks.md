# TRAE CN 接入 X Island

更新日期 2026-12-05

本指南以 macOS 的 X Island 2.3.7 和 TRAE CN 本地 IDE 为准。原生 TRAE hooks 上报会话与工具活动。国际版和 Solo 的加载与工作区行为需要分别核对。TRAE Work 用户请查看[豆包工作指南](../compatibility/doubao-work-setup.md)。

## 准备配置

1. 打开 TRAE CN 和 X Island。在 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」开启 TRAE，点击「准备接入」或「自动完成配置」。
2. 核对用户级 `~/.trae-cn/hooks.json`。2.3.7 在其中合并 `version: 1` 的六类事件，命令使用本机桥接程序的绝对路径及 `--agent trae --adapter trae_cn`。
3. TRAE 的项目级配置是当前工作区的 `<项目>/.trae/hooks.json`。如果同时启用项目级、用户级或从 Claude Code 导入的 hooks，请核对实际加载来源，避免重复执行同一组 X Island 命令。 [TRAE CN Hook 配置参考](https://docs.trae.cn/ide_hook-configuration-reference)

六类原生活动覆盖 `SessionStart`、`UserPromptSubmit`、`PreToolUse`、`PostToolUse`、`Stop` 和 `Notification`。TRAE 的 Claude Code 兼容入口有不同的审批协议，覆盖范围见[兼容性总览](../compatibility/README.md#交互回传边界)。

## 客户端启用与授权

在 TRAE 的 Hooks 设置中核对全局配置的位置和命令。若客户端要求启用或信任，由你在 TRAE 中确认。遇到沙箱策略限制时，先阅读客户端的配置要求。保留现有权限策略，工具权限按本次请求审阅。启用后打开新会话，按客户端提示重载。

## 验证真实活动

在 TRAE CN 本地会话发送「只回复 TRAE-XISLAND-CHECK-01，勿调用工具或读写文件」。到 X Island 核对同一来源的新会话、任务标记与「已接入」状态。TRAE 的会话列表恢复或模型回复可分别检查。

**已有证据**为 TRAE CN 配置、六类桥接事件和隔离 X Island 的契约验证。2.3.7 尚无对应版本 TRAE CN、国际版或 Solo 的真实活动端到端验收记录。 [兼容性矩阵](../compatibility/agent-matrix.json)

## 失败后如何重试

| 现象 | 重试方法 |
| --- | --- |
| 仅有国际版或 Solo，界面显示「查看步骤」 | 核对实际使用的发行版。2.3.7 自动准备以识别到 TRAE CN 为条件，保留其他发行版原文件及配置。 |
| 提示版本或旧条目冲突 | 查明 `hooks.json` 的版本和已存在的命令，备份后只修正可确认归属的 X Island 项，再点「准备接入」。 |
| TRAE Hooks 中找不到新条目 | 核对用户级及当前工作区实际读取的来源，按客户端提示确认启用或重载。 |
| TRAE 有回复，X Island 仍在等待活动 | 核对桥接绝对路径和执行权限，在本地新会话使用新标记重试，然后点「重新检查」。 |
| 同一任务出现重复活动 | 核对用户、项目及导入的配置是否均运行同一组 X Island hooks，保留第三方命令，仅整理能确认归属的重复条目。 |

## 复制给 LLM

~~~text
请帮我检查 TRAE CN 与 X Island 2.3.7 的接入。确认发行版、实际读取的用户级和项目级 hooks 文件。优先让 X Island 准备配置，核对六条 X Island 桥接命令。编辑前备份，保留第三方 hooks 和其他设置。让我在 TRAE 中确认启用与信任，再用只回显唯一标记的真实任务检查活动和「已接入」。分别报告文件、客户端确认、活动证据和剩余卡点。
~~~
