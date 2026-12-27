# Grok Terminal UI 接入 X Island

适用于 X Island 3.0.0 的 macOS 版本。独立的 `grok` 终端和 Grok Build 的 Agents Window 分开接入。只使用图形窗口时请看 [Cursor 与 Agents Window 指南](cursor-setup.md)。

## 配置

1. 在实际使用的终端执行 `command -v grok`，确认是自己安装的 Grok Terminal UI。只有同名命令并不能证明接入成功。
2. 在 X Island 的「软件接入与授权」中找到 **Grok Terminal UI**。打开来源，使用「准备」并在「接入体检」核对结果。用户级目标是 `~/.grok/hooks/xisland.json`。其他文件保留。
3. 如果需要手动核对，文件顶层为 `hooks`，事件名使用 PascalCase。每组命令必须指向本机 `~/.xisland/bin/di-bridge` 的绝对路径，参数含 `--agent grok_terminal` 及对应事件。当前配置有 14 条，只观察活动，不能用窗口版的 `~/.cursor/hooks.json` 替代。

## 在终端确认

重新启动测试会话，在 Grok 中核对命令来源。若客户端要求工作区或脚本信任，只确认你认可的路径和项目。X Island 不自动确认，不写入决定，也不把拒绝通知变成可审批请求。组织策略禁用时请保留原策略。

## 验证

在一个无敏感内容的测试项目中用新标记发起只读任务，例如让客户端读出一行测试文件并结束。先确认小岛出现 Grok Terminal UI 和正确项目，再看工具名称及结果。另开一条同目录会话应有独立卡片。客户端发出 `Stop` 只能证明模型停止，其他处理器还可能继续任务，等 `SessionEnd` 再核对完成。

## 失败后重试

- **找不到客户端**　先检查终端实际的安装位置与从 Finder 启动 X Island 时可见的路径。只安装图形应用不会生成终端配置。
- **已配置但没有活动**　在原客户端查看是否加载了这个 JSON，确认未禁用 hooks，重启一轮新会话。检查 X Island 的桥接程序是否可执行。不要删除整个 hooks 目录。
- **出现重复任务**　核对是否同时从 Claude 或 Cursor 继承了旧命令。当前实现只在 Grok 的事件和会话环境标识均与输入一致时跳过重复副本，不会替你清除第三方命令。
- **想要撤销**　关闭该来源，核对上述专用文件中 X Island 命令是否已经移除。其他应用的信任由各自的客户端管理。

## 验收范围

2026-12-26 已用隔离配置验证增删、重复合并和第三方命令保留。编译后的桥接程序通过 14 种事件和两条继承副本回放，未连接真实 Grok 终端或线上模型。窗口版与终端版的通过记录不能互相替代。

参考 [Grok Terminal UI 官方 hooks](https://docs.grok.com/build/features/hooks) 与 [Agents Window 官方 hooks](https://docs.grok.com/build/agents-window/hooks)。
