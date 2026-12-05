# Qoder CN 接入 X Island

更新日期 2026-12-05

本指南针对 macOS 上的 X Island 2.3.7 与 Qoder CN 的本地 hooks 路线。优先从 Qoder CN CLI 验证。IDE、国际版及其他运行形态应分别核对实际加载的配置和事件。

## 配置

1. 用 Qoder CN CLI 的 `qodercli --version` 确认当前版本，并先在客户端完成登录。
2. 打开 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」，启用 Qoder CN，再按提示准备配置。
3. 核对 X Island 2.3.7 自动准备的 `~/.qoder/settings.json`。`hooks` 中的 X Island 命令使用本机桥接程序的绝对路径，并带 `--agent qoder`。
4. 核对 Qoder CN 此次启动实际读取的用户设置。当前官方 Qoder CN 文档列出的是 `~/.qoder-cn/settings.json`。如果实际路径和第 3 步不同，先备份该客户端的设置，再把已核实、且该版本支持的 X Island 命令按同一事件合并到实际文件的 `hooks` 中。保留该文件已有的其他配置和钩子。 [Qoder CN CLI 设置路径](https://docs.qoder.cn/en/cli/settings-reference) · [Qoder CN IDE hooks](https://docs.qoder.cn/user-guide/hooks)

2.3.7 的自动检查跟随它准备的路径。使用另一目录时，需要用实际事件判断运行时是否已接入。

## 在 Qoder CN 确认

开启一个本地交互会话。核对用户级设置、项目覆盖及当前版本的官方事件清单。若客户端要求信任或启用，在 Qoder CN 中审阅所涉及的路径和命令后再确认。

X Island 已实现与已核对的 `PermissionRequest` 及 `ExitPlanMode` 合同对应的权限与计划审查通道。若当前客户端的事件清单或实际测试未确认这些入口，请在 Qoder CN 内完成对应操作。 [Qoder CN CLI hooks 参考](https://docs.qoder.cn/en/cli/hooks-reference)

## 验证收到第一条真实活动

1. 保持 X Island 运行，在 Qoder CN 开启新的本地会话。
2. 发送「只回复 QODER-XISLAND-CHECK-01，不调用工具，也不修改文件」。
3. 在 X Island 中查找同一条 Qoder CN 会话，查看该来源是否因收到新活动而显示「已接入」。若使用了不同的配置目录，分别记录实际收到的事件以及面板能否识别配置。

**已有证据**。Qoder 的适配合约、合成事件桥接和隔离界面记录已有测试。当前 Qoder CN CLI 与 IDE 的原生接入、事件加载、权限和问答仍待实机核对。 [历史验证记录](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| X Island 配好了文件，客户端没有活动 | 先定位该版本正在读取的 `settings.json`，核对是 `~/.qoder/settings.json`、`~/.qoder-cn/settings.json` 还是当前项目的设置。按照「配置」只合并已核实的命令，再新开会话。 |
| Qoder CN 报 JSON 错误或不认识某个事件 | 保留错误信息，先恢复最近可用的配置。按当前版本的事件文档核对可加载的条目。仅重新合并符合该版本格式的条目。 |
| 有新任务上报，面板仍显示「待配置」 | 对照 X Island 自动准备的默认路径与客户端实际加载路径。保留任务上报证据，分别记录运行时和自动检查结果。 |
| 岛上没有审批或计划审查卡 | 在 Qoder CN 完成本次审批，另行核对当前版本是否公开并实际触发了对应的事件。 |
