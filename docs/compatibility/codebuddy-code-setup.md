# CodeBuddy Code CLI 接入 X Island

更新日期 2026-12-05

本指南针对 macOS 上的 CodeBuddy Code 命令行客户端和 X Island 2.3.7。WorkBuddy 桌面版使用自己配置目录下的观察插件。 [WorkBuddy 接入指南](workbuddy-setup.md)

## 配置

1. 在终端执行 `command -v codebuddy` 和 `codebuddy --version`，确认实际使用的是 CodeBuddy Code CLI。保持 X Island 运行。
2. 打开 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」，开启 CodeBuddy Code，再点「准备接入」或「自动完成配置」。
3. 核对用户级 `~/.codebuddy/settings.json` 中的 `hooks`。X Island 合并十类观察事件，命令指向本机 `~/.xisland/bin/di-bridge` 的绝对路径并带有 `--agent code_buddy`。已有的第三方 hooks、模型和权限设置保留。使用不同的用户目录或项目策略时，先确认 CLI 实际读取的设置。 [CodeBuddy 用户设置与作用域](https://www.workbuddy.ai/docs/cli/settings)

## 在 CLI 核对与授权

启动新的 `codebuddy` 交互会话。需要登录时通过 CodeBuddy 的官方流程完成。输入 `/hooks` 查看事件与命令，确认 X Island 条目来自预期的用户配置。遇到授权提示时在 CodeBuddy 中核对工作区、命令与设置来源后确认。该接入只观察事件，工具审批仍由 CodeBuddy 处理。 [CodeBuddy Code 的 hooks 配置](https://intl.cloud.tencent.com/document/product/1316/84566)

## 验证收到真实活动

1. 在这条 CodeBuddy Code CLI 会话发送「请只回复 CODEBUDDY-XISLAND-CHECK-01，不调用工具、不修改文件。」
2. 回 X Island 查看 **CodeBuddy Code** 新会话，按本次标记、会话标题或发生时间核对，再从「查看与处理」确认「已接入」。
3. 主回合收到 Stop 时可能显示完成未确认，会话仍可继续。结束状态以相应的原生事件为准。

十类 CLI 观察事件经过契约和编译桥接测试。主 Stop 的状态经过合成事件、隔离 X Island 与历史库核对。实际 CodeBuddy Code CLI 加载、IDE 路径和权限回传仍待验。

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 只装了 IDE 扩展，X Island 未检测到 | 核对本机是否安装可执行的 `codebuddy` CLI。使用 WorkBuddy 时改看 WorkBuddy 独立指南。 |
| 待配置或检查失败 | 查看提示的 `settings.json` 是否可访问和可解析，确认桥接存在且可执行。保留原始文件和备份，修正冲突后点「准备接入」。 |
| 配置存在，`/hooks` 看不到 | 核对当前生效的用户、项目设置及版本支持，查看该客户端是否禁用了 hooks。保留原有信任和团队策略，处理后新开 CLI 会话。 |
| CLI 已回复，X Island 仍在等待活动 | 核对命令指向当前实例的桥接，确认是在本机 CodeBuddy Code CLI 发出任务。重新加载配置后使用新编号验收。 |

可向本机 Agent 复制[CodeBuddy Code 配置提示](llm-setup-prompts.md#codebuddy-code)。
