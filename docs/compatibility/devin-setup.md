# Devin CLI 接入 X Island

更新日期 2026-12-05

本指南以 macOS 的 X Island 2.3.7 和本机 Devin CLI 为准。Devin Desktop 原生加载、原 Windsurf 客户端迁移和 Devin 云端会话各有独立的验收范围。

## 准备配置

1. 打开 X Island，在「设置 → 代理 → 软件接入与授权 → 查看与处理」开启 Devin，选择「准备接入」或「自动完成配置」。
2. 2.3.7 会在 `~/.config/devin/config.json` 的顶层 `hooks` 中合并 8 类原生事件，保留现有第三方条目。生成命令使用本机桥接程序的绝对路径、`--agent devin` 和 `XIsland:Devin:` 标记。
3. 在实际启动 Devin CLI 的本地工作区核对用户级来源。Devin 也可能加载项目级 hooks 和 Claude 兼容配置。处理同名或重复条目时先认领来源。 [Devin CLI hooks](https://docs.devin.ai/cli/extensibility/hooks/overview)

## 客户端确认

使用 Devin 自己的登录与权限流程。若客户端提示信任工作区或本地命令，请在 Devin 内核对来源后确认对应项。X Island 的等待卡只涉及当前钩子覆盖的权限请求，云端会话、问答和其他交互按 [接入总览](README.md#交互回传边界) 的范围判断。自己发起的读写或权限请求仍需审阅实际操作。

## 验证真实活动

在本机 Devin CLI 新会话发送「只回复 DEVIN-XISLAND-CHECK-01，勿使用工具或改文件」。检查 X Island 中同一条 Devin 会话活动与「已接入」状态。换成桌面端、SSH 或云端运行时，重新核对活动发生的进程和配置路径。

**已有证据**为配置合并、桥接契约和测试夹具。2.3.7 的实际 Devin CLI、改名后的 Devin Desktop、云端和完整权限交互尚待分别验收。 [兼容性矩阵](agent-matrix.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 未检测到 Devin | 在当前终端核对实际 CLI 路径和版本，或确认桌面安装身份，再点「重新检查」。 |
| 配置失败，或只见到旧的 `xisland_bridge` 标记 | 先保存原文件和错误，核对目标 JSON 的结构和目录是否可访问。修正后重试，检查顶层 `hooks` 中的原生事件组。 |
| 本地任务有回复，X Island 无活动 | 保持 X Island 运行，检查 CLI 的实际加载来源和桥接路径。新开本地会话，用不同标记重试。 |
| 出现重复活动或审批一直等待 | 核对用户级和项目级的钩子是否重复执行。按 Devin 原生提示处理当前请求，再用新的只读任务复查。 |

## 复制给 LLM

~~~text
请核对我使用的是本机 Devin CLI、桌面或云端。对本机 CLI，优先使用 X Island 的自动准备，检查 ~/.config/devin/config.json 里 XIsland:Devin 标记的原生 hooks。需要编辑时先备份并保留原字段。账号登录和工作区信任交我确认。用一条只回显唯一标记的真实任务验证活动和「已接入」，分别报告配置、确认、真实事件和失败重试入口。
~~~
