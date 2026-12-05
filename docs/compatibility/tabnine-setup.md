# Tabnine 旧版 CLI 接入 X Island

更新日期 2026-12-05

本指南适用于实际读取旧版 JSON hooks 的 Tabnine CLI。VS Code 扩展和采用 OpenCode 内核的 6.x CLI 需要各自核对。6.x 先检查 [OpenCode 接入路线](opencode-setup.md) 是否适用于本机实际加载的插件入口。

## 准备配置

1. 在终端检查 Tabnine CLI 的可执行文件和版本。确认实际使用的是支持此 JSON hooks 合同的旧版入口。
2. 打开 X Island，在「设置 → 代理 → 软件接入与授权 → 查看与处理」开启 Tabnine。若这行提供「准备接入」，用它写入用户级 `~/.tabnine/agent/settings.json`。
3. 核对 `hooks` 里由 X Island 2.3.7 生成的事件组和 `--agent tabnine` 命令。Tabnine 官方文档也记录了基于独立脚本的 hooks 形态，应从实际 CLI 的版本和加载结果确认两边结构一致。 [Tabnine CLI 设置位置](https://docs.tabnine.com/main/getting-started/tabnine-cli/features/settings) · [Tabnine CLI hooks](https://docs.tabnine.com/main/getting-started/tabnine-cli/features/hooks)

## 客户端启用与授权

按 Tabnine 自身流程确认账号、工作区和 hook 命令。支持 `/hooks` 的版本可查看客户端读到的实际来源。只有审阅并启用相应条目之后才进行测试。Shell 和文件权限继续由 Tabnine 自己处理。

## 验证真实活动

用实际 Tabnine CLI 新开一轮，发送「只回复 TABNINE-XISLAND-CHECK-01，勿使用工具」。分别核对 Tabnine 回复、X Island 中相同的任务标记和「已接入」状态。

**已有证据**为旧版 JSON 路线的桥接契约和配置测试。具体 CLI 版本的真实加载、IDE 与 6.x 仍待各自验收。 [兼容性矩阵](agent-matrix.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 仅检测到 IDE 扩展或 CLI 6.x | 先核对客户端形态与官方支持的接入方式。保持旧版配置文件原样。 |
| 配置失败 | 备份实际 `settings.json`，核对 JSON 格式、目录权限与事件合同，再点「准备接入」。 |
| 文件存在但 `/hooks` 看不到这些命令 | 核对当前 CLI 是否实际读取这份文件及 JSON 事件组。若当前版本走独立脚本入口，记录版本差异和实际来源。 |
| CLI 显示已加载但没有新活动 | 确认桥接可执行和 X Island 正在运行，确认原生 hook 已启用后用新标记重试。 |

## 复制给 LLM

~~~text
先识别我实际使用的 Tabnine 产品、版本和钩子加载方式。只在已确认支持旧版 JSON hooks 时使用 X Island 的「准备接入」，检查实际的 settings.json 和 --agent tabnine 命令。保留团队策略、凭据和无关内容，冲突时说明当前版本要求。让我确认客户端信任后，用一条只回显唯一标记的任务验证 X Island 的新活动，分别报告配置、启用和真实事件。
~~~
