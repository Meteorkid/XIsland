# Kilo Code 接入 X Island

更新日期 2026-12-05

适用于 macOS 上的 X Island 2.3.7 和采用 OpenCode 内核的 Kilo Code。CLI 与 VS Code 扩展（`kilocode.Kilo-Code`）可从同一路径加载原生插件。X Island 只观察活动。 [Kilo 官方插件说明](https://kilo.ai/docs/automate/extending/plugins)

## 配置

1. 打开 X Island 的「设置 → Agent 配置 → 软件接入与授权 → 查看与处理」，开启 Kilo Code，再选择「准备接入」或「自动完成配置」。
2. 核对用户级插件 `~/.config/kilo/plugin/xisland.js` 和它引用的 `~/.xisland/bin/di-bridge` 绝对路径。如果 X Island 进程继承了绝对路径的 `XDG_CONFIG_HOME`，则写入该目录下的 `kilo/plugin/xisland.js`。确认 Kilo 当前进程加载的是同一个配置目录。

```sh
config_root="${XDG_CONFIG_HOME:-$HOME/.config}"
case "$config_root" in /*) ;; *) config_root="$HOME/.config" ;; esac
plugin="$config_root/kilo/plugin/xisland.js"
test -f "$plugin" && test -x "$HOME/.xisland/bin/di-bridge" &&
  printf '已准备 %s\n' "$plugin"
```

这段检查反映当前终端的环境。若 Kilo 或 X Island 从桌面启动，核对它们实际使用的路径后再判断。应用修复或卸载时只管理能识别的完整模板，用户修改过的同名文件会保留。

## 加载与授权

重启 Kilo CLI，或在本地 VS Code 窗口使用 **Developer: Reload Window**。如果宿主要求工作区信任或启用插件，先核对插件来源和本机桥接路径，再在宿主中确认。出现模型登录或工具权限提示时，在 Kilo 内处理。企业管理策略决定插件可以加载的范围。

## 验证真实活动

1. 在重载后的 Kilo 新会话发一条简短任务，例如「只回复 KILO-XISLAND-CHECK-01，暂不使用工具」。
2. 在 X Island 中核对 Kilo Code 来源和任务标记，再到接入窗口点「重新检查」。确认接入以新任务活动到达为准。
3. 单独验证工具事件时，在测试目录执行你确认过的只读操作。工具访问和权限处理仍通过 Kilo。

## 能力与边界

- **只观察**：上报会话开始、用户提示、工具开始/完成、助手回复、会话空闲/错误/压缩、会话删除，以及“等待权限/等待回答”的状态。
- **不接管**：权限确认、问答、计划审阅和取消都留在 Kilo 内；插件不声明权限决定 hook，也不调用 `permission.reply`。
- **会话结束**：只有 Kilo 删除或归档会话时才发送 `session_end`；崩溃或直接关窗口不保证有结束事件，X Island 按空闲租约收敛。
- **覆盖范围**：CLI 与 VS Code 扩展共用插件；JetBrains 插件、`KILO_PURE=1`、企业策略禁用插件的环境不在覆盖内。
- **不推断完成**：助手文本或空闲状态不会被 X Island 当成“任务已成功完成”。

## 验证状态

- 插件源码、归属判定、路径转义与 JSON 帧契约已通过测试；生成文件经 `node --check` 解析。
- `di-bridge --agent kilo_code --adapter kilo_plugin` 的会话命名、工具事件和状态映射已通过契约测试。
- **尚未完成**：真实 Kilo CLI / VS Code 扩展加载插件、真实工具调用与权限提示的端到端验收。市场版本仅作静态核对，未在本机安装运行。

## 失败后如何重试

| 现象 | 处理与重试 |
| --- | --- |
| 准备后找不到插件 | 核对 X Island 与 Kilo 启动所用的配置目录、文件权限和桥接路径。已有同名文件时先确认归属，修复后点「准备接入」。 |
| 插件文件存在，新任务仍未上报 | 核对宿主是否允许插件，以及是否以 `KILO_PURE=1` 运行。检查 Kilo 的实际插件目录，重载宿主后发新标记。 |
| 有会话但没有工具事件 | 纯文本任务可用于验证接入。如需核对工具事件，单独发一个已获许可的只读操作，查看 Kilo 日志中的 `[XIsland] Kilo observer` 诊断。 |
| 权限状态出现 | 回到 Kilo 审阅请求，并在那里核对实际处理结果。 |

## 复制给 LLM

```text
你是我的 macOS 配置助手。请为本机 X Island 配置 Kilo Code 原生观察插件。

已知：
- X Island 已安装，桥接是 $HOME/.xisland/bin/di-bridge。
- 默认插件路径是 $HOME/.config/kilo/plugin/xisland.js。请核对 X Island 和 Kilo 进程各自收到的绝对 XDG_CONFIG_HOME，确认加载同一目录。
- CLI 与 VS Code 扩展共用该插件；它只观察，不接管权限、问答、计划审阅或取消。

执行：
1. 检查 Kilo 版本、插件目录和已有同名文件，备份将被修改的文件。
2. 生成或更新 X Island 插件；已有同名文件不是 X Island 完整模板时保留并报告冲突，不要覆盖用户内容。
3. 重启 Kilo CLI，或在 VS Code 执行 Developer: Reload Window；确认没有设置 KILO_PURE=1。
4. 发一条只读任务，检查 X Island 是否出现 Kilo 会话和工具活动。

边界：
- 不修改其他插件、模型或凭据；不添加 permission.reply 或审批逻辑。
- 不伪造任务完成；只有 Kilo 删除/归档会话才发送 session_end，崩溃时按空闲租约收敛。
- 完成后报告：插件路径、是否覆盖、备份路径、重载方式和真实事件结果。
```
