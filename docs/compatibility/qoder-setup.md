# Qoder CLI 与 Qoder CN CLI 接入 X Island

更新日期 2026-12-13

以下按 macOS 版 X Island 2.4.0 说明。2.3.11 只自动识别 `qodercli` 和 `qoder`，使用 `~/.qoder/settings.json`。若只安装 CN 版，先核对版本，避免往另一版的目录写入。IDE、QoderWork 和千问办公要分别核对。

**2.4.1**　在两种 CLI 的观察配置中增加 `PostCompact`，共 13 类事件。压缩成功后接收摘要，不把它写成助手回复。审批可带拒绝理由。请在当前发行版分别验证，保留客户端要求的原生确认。[国际版协议](https://docs.qoder.com/cli/hooks) · [CN 协议](https://docs.qoder.cn/en/cli/hooks-reference) · [本轮验证](validation-2026-12-13.md)

## 配置

1. 用 `command -v qodercn`、`command -v qodercli`、`command -v qoder` 确认实际安装的命令。对使用中的命令运行 `--version`，并在对应客户端登录。
2. 打开 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」，启用 Qoder，按提示准备配置。核对文件中的 X Island 命令，桥接程序应使用绝对路径并带 `--agent qoder`。

| 客户端 | 检测依据 | 用户级文件 |
| --- | --- | --- |
| Qoder CN CLI | `qodercn` | `~/.qoder-cn/settings.json`。设置 `QODERCN_CONFIG_DIR` 时使用该目录内的 `settings.json` |
| Qoder CLI | `qodercli` 或 `qoder` | `~/.qoder/settings.json` |

两个版本同时存在时，会分别合并、分别核对。已损坏的文件保留原样。X Island 不会改项目级设置。请确认 X Island 进程和 CLI 能看到相同的绝对目录，图形应用可能不继承终端环境变量。相对目录或无效覆盖值会暂停该品牌的自动配置。双版本若指向同一文件只处理一次。

[Qoder CN 配置参考](https://docs.qoder.cn/en/cli/settings-reference) · [Qoder CLI hooks](https://docs.qoder.com/cli/hooks) · [Qoder CN IDE hooks](https://docs.qoder.cn/user-guide/hooks)

## 在对应客户端确认

开启一个本地交互会话。核对用户级设置、项目覆盖及当前版本的官方事件清单。若客户端要求信任或启用，在对应客户端中审阅所涉及的路径和命令后再确认。

X Island 已实现与已核对的 `PermissionRequest` 及 `ExitPlanMode` 合同对应的权限与计划审查通道。若当前客户端的事件清单或实际测试未确认这些入口，请在 Qoder CN 内完成对应操作。 [Qoder CN CLI hooks 参考](https://docs.qoder.cn/en/cli/hooks-reference)

## 验证收到第一条真实活动

1. 保持 X Island 运行，在要验证的 CLI 开启新的本地会话。
2. 发送「只回复 QODER-XISLAND-CHECK-01，不调用工具，也不修改文件」。
3. 在 X Island 中查找同一条 Qoder CN 会话，查看该来源是否因收到新活动而显示「已接入」。同品牌共用一个状态。两版同时安装时，换一个标记再验另一版，分别记录接收情况。

**已有证据**。Qoder 的适配合约、合成事件桥接和隔离界面记录已有测试。当前 Qoder CN CLI 与 IDE 的原生接入、事件加载、权限和问答仍待实机核对。 [历史验证记录](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| X Island 配好了文件，客户端没有活动 | 先定位该版本正在读取的 `settings.json`，核对是 `~/.qoder/settings.json`、`~/.qoder-cn/settings.json` 还是当前项目的设置。确认 X Island 进程和 CLI 使用同一配置目录，再重试。 |
| Qoder CN 报 JSON 错误或不认识某个事件 | 保留错误信息，先恢复最近可用的配置。按当前版本的事件文档核对可加载的条目。仅重新合并符合该版本格式的条目。 |
| 有新任务上报，面板仍显示「待配置」 | 对照 X Island 自动准备的默认路径与客户端实际加载路径。双版本共存时还要检查另一份文件是否缺少事件。后台会保留手工精简的事件，如要补齐可明确点击「准备接入」。 |
| 岛上没有审批或计划审查卡 | 在 Qoder CN 完成本次审批，另行核对当前版本是否公开并实际触发了对应的事件。 |

## 切换配置或停用

X Island 关闭 Qoder 后会清理当前能确认的用户级目标中的自有命令，并忽略已加载客户端的后续事件。交互请求交回 Qoder 原生处理。若以前设置过其他 `QODERCN_CONFIG_DIR`，旧目录不会被扫描或改写。要停止旧配置启动桥接程序，请先备份该目录的 `settings.json`，核对后仅移除 `--agent qoder` 的 X Island 命令，重启对应客户端。

只想修复当前品牌时用该行的「准备接入」。批量重试会保留已有但精简过的 X Island 事件。
