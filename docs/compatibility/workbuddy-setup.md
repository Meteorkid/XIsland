# WorkBuddy 接入 X Island

更新日期 2026-12-26

桥接程序缺失时，先按[桥接排查说明](README.md#桥接程序缺失时)确认是否已准备。

WorkBuddy 桌面版通过本地观察插件向 X Island 上报任务和工具活动。插件使用独立的 WorkBuddy 来源，审批、问答和取消继续在 WorkBuddy 中处理。

## 准备接入文件

1. 打开 X Island，在 **设置 → 代理 → 软件接入与授权 → 查看与处理** 中启用 WorkBuddy。
2. 点击 WorkBuddy 行的「查看接入文件」。从打开的目录中选择包含 `.codebuddy-plugin` 和 `hooks` 的**整个目录**。
3. 核对 `.codebuddy-plugin/marketplace.json`、`.codebuddy-plugin/plugin.json` 和 `hooks/hooks.json`。默认市场名是 `xisland-workbuddy-local`，插件名是 `xisland-workbuddy-observer`。11 条命令应指向当前运行环境中的 X Island 桥接程序 `di-bridge`。

如果你的版本只提供指南入口，可以从终端生成同一份市场包。以下示例适用于 X Island 的常规 macOS 用户目录。

```bash
bridge="$HOME/.xisland/bin/di-bridge"
market="$HOME/.xisland/workbuddy-plugin-$(date +%Y%m%d-%H%M%S)"
if test -f "$bridge" && test -x "$bridge"; then
  "$bridge" workbuddy-plugin "$market" && printf '%s\n' "$market"
else
  printf '%s\n' '请先在 X Island 里准备桥接程序。' >&2
fi
```

导出会创建新目录，已存在的目标会被保留。日常使用中请把市场目录保留在原位。

## 安装与授权

在 WorkBuddy 的插件市场中选择「添加市场」，填入刚准备的本地目录。客户端提供新版插件入口时，可从新任务输入框左下角的「+」进入插件管理。打开市场中的 X Island 观察插件，安装并启用。若客户端要求信任，先核对 11 条命令的路径与用途，再在 WorkBuddy 中确认。随后打开一个**新任务**。 [WorkBuddy 更新日志](https://www.codebuddy.cn/docs/workbuddy/Changelog)

如果当前账号的任务菜单仍显示独立的专家、技能和连接器，没有本地市场管理入口，可使用 WorkBuddy 的插件命令。下例是 WorkBuddy macOS 5.12.2 已核对的随包命令入口，要求本机有可用的 Node.js。将 `market` 设成实际导出目录，再在终端运行。

```bash
cli="/Applications/WorkBuddy.app/Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs"
if command -v node >/dev/null && test -f "$cli" &&
   test -f "${market:-}/.codebuddy-plugin/marketplace.json"; then
  wb() { CODEBUDDY_CONFIG_DIR="$HOME/.workbuddy" node "$cli" "$@"; }
  wb plugin marketplace list
  wb plugin validate "$market/.codebuddy-plugin/marketplace.json"
else
  printf '%s\n' '请检查市场目录和随包命令入口，也可在 WorkBuddy 界面添加市场。' >&2
fi
```

先确认命令读到 WorkBuddy 自己的市场列表，并核对是否已有同名市场。列表中没有 `xisland-workbuddy-local`，且验证通过后，再运行下面两条命令。如果安装器提示确认或信任，由你在客户端审阅并处理。

```bash
wb plugin marketplace add "$market"
wb plugin install 'xisland-workbuddy-observer@xisland-workbuddy-local' --scope user
```

已安装的插件可在 WorkBuddy 的已安装列表中核对启用状态。使用命令的后续步骤与当前客户端的提示一致，可打开新任务使插件加载。 [WorkBuddy 插件命令参考](https://www.workbuddy.ai/docs/zh/cli/plugins-reference)

## 验证真实活动

1. 在 WorkBuddy 新建一个本地任务，发送「请只回复 WORKBUDDY-XISLAND-CHECK，不调用工具，也不读取或修改任何文件」。
2. 回到 X Island，核对来源为 WorkBuddy、标题含本次验收标记，并在接入窗口确认显示「已接入」。
3. WorkBuddy 回复后观察该任务的状态。X Island 收到确认完成的 `FinalStop` 后会更新为「已完成」。开启任务提醒时还会提示查看。
4. 需要核对重启恢复时，正常退出并重新打开两款应用，再用一个新标记发一条任务。以重启后出现的活动和完成状态为准。

## 任务重复或收不到提醒

如果同一条用户提示出现两次，先检查是否同时启用了市场插件、额外的 `--plugin-dir` 或手动 hooks。保留一种有效加载方式即可。不要删除历史库。未发布候选版会按会话、原生回合和提示原文识别同一次提交，重复的输入事件不再追加聊天记录。同一聊天不同回合发送相同文字仍会各记一次。缺少可靠回合 ID 时保留原有记录。

基于 2.5.2 的未发布源码可在「接入体检」中核对启用的观察插件数量。若同时启用新旧两份，或命令仍指定测试目录的 `DI_SOCKET_PATH`，请在 WorkBuddy 插件列表逐个确认。先验证当前观察插件可用，再决定是否停用旧副本。X Island 不会代为删插件或改信任。

旧版命令若指向当前应用包内的 `di-bridge`，接收端会核对它与日常桥接的内容、属主及权限。仅接受符合条件的 WorkBuddy 观察上报。如果两个文件不一致，请从当前 X Island 重新导出，先备份旧文件，再在原客户端核对并导入。

## 直接回复到原任务

主任务 `FinalStop` 正常完成后，X Island 使用 WorkBuddy 随包 CLI 和本机的 Node 继续原会话。发送前复核本机末条消息、目录、会话和回合，发送后核对客户端初始化与消息回显。没有可靠身份、历史已更新、程序或依赖不可用时，保留草稿并使用「复制并打开」或「复制」。未收到回执时请先回原会话核对。详见[快捷回复](quick-reply.md)。

## 失败时从哪一步重试

| 现象 | 重试方式 |
| --- | --- |
| 只有「查看步骤」，或提示桥接程序缺失 | 在 X Island 重新准备接入文件，确认桥接存在并可执行。再按上面的终端方法导出 |
| 只用 Finder 查看导出目录后提示文件改变 | 基于 2.5.2 的未发布修复允许普通的 .DS_Store 元数据文件。清单、命令或其他文件有差异时仍停止复用。请保留原目录，核对差异后另行导出。 |
| 市场已存在，但找不到插件 | 在 WorkBuddy 查看已登记的市场来源，核对目录中两个清单和 `hooks/hooks.json`。若原导出目录被移走，可在该位置重新导出，或通过市场管理指向新的导出目录 |
| 插件已安装，X Island 仍在等待活动 | 核对该插件是否启用、客户端信任是否完成，核对实际加载的桥接路径，然后新开一条任务并在 X Island 点「重新检查」 |
| 已启用的旧插件仍指向失效位置 | 保留旧市场记录作核对，先通过 WorkBuddy 停用这个失效的 X Island 插件，更新或重新添加有效来源后再启用，避免两份观察插件处理同一批事件 |
| 同一条任务有活动，但一直未确认完成 | 先核对 WorkBuddy 本轮是否真的结束，再检查已加载的 `FinalStop`。仅收到 `Stop` 时可能显示回复预览和完成未确认 |
| 安装或启用后暂未加载 | 先在 WorkBuddy 开新任务。仍沿用旧配置时，保存正在编辑的工作并正常重启 WorkBuddy，再用新标记验证 |

常规启动使用当前用户的 `~/.xisland/di.sock`。若 X Island 以隔离目录启动，插件必须使用对应实例的桥接和 socket。隔离验收时，命令使用该实例的绝对桥接路径，并以 `DI_SOCKET_PATH` 指向该实例的 socket。正式配置仍使用常规路径。

## 事件与能力

插件观察 SessionStart、UserPromptSubmit、PreToolUse、PostToolUse、PostToolUseFailure、Stop、FinalStop、SessionEnd、SubagentStart、SubagentStop 和 Notification 共 11 类事件。PreToolUse 表示准备调用。工具结果按原生 ID 归属，缺少 ID 时保留未配对状态。

`FinalStop` 的 `completed` 可触发完成与提醒。`cancelled`、`interrupted` 保持空闲，`failed` 显示错误。子代理断开和 SessionEnd 交由各自的会话过程处理，父任务的完成仍需明确的 `FinalStop`。

## 实测范围

2026-12-26 在临时目录用 WorkBuddy 5.13.2 随包命令行 2.185.0 的 `--plugin-dir` 加载实际生成的观察插件，执行本机固定响应、文件读取及双会话续聊。X Island 的接收器核对到两个主会话、真实工具结果及一次续聊，A、B 分别收到两次、一次完成提醒。保留同一临时配置，重启 X Island 接收进程并重新启动客户端后，接入记录保持有效，新任务提醒一次。未在日常桌面端安装插件、替换已启用的旧副本或验证标签同步。

| 场景 | 已验证结果 |
| --- | --- |
| WorkBuddy 5.12.2 与 X Island 2.3.7 | 通过随包插件命令添加本地市场并安装。桌面版真实任务活动进入隔离运行的 X Island，界面显示「已接入」并记录任务完成 |
| 同一对应用重启 | WorkBuddy 自动加载已启用插件，X Island 沿用隔离运行环境，新任务真实上报并显示完成 |
| WorkBuddy 5.9.2 | 在已有已启用插件的客户端验证两轮真实任务的完成提醒 |
| 接入模板 | 11 类观察事件的固定模板最初依据 5.7.6 和 5.7.7 核对。其他版本的首次图形界面导入、嵌套代理及并发回合按实际环境验收 |

合成测试用 `Scripts/test-workbuddy-plugin.py` 检查插件文件、11 条命令、隔离 socket 往返和导出保护。各版本真实行为见表格及专项记录。 [WorkBuddy 完成提醒专项验证](../verification/2026-10-27-workbuddy-completion.md) · [历史验证摘要](release-verification-2.0.0.json) · [客户端验收缺口](acceptance-gaps.md)

## 复制给 LLM

```text
请帮我把本机的 WorkBuddy 接入 X Island。
1. 检查实际客户端版本、X Island 是否运行、桥接程序是否可执行。检查已有 X Island 市场与插件状态。
2. 准备独立的本地市场目录，核对两个清单和 11 条观察命令。若发现旧市场路径失效，指出需要修复的具体来源。
3. 使用客户端的添加市场入口，或者用确认读取 WorkBuddy 用户配置的随包插件 CLI。列出需要我审阅、信任或启用的内容，保留其他市场、插件和权限。
4. 我完成确认后，用一个新任务只回显唯一标记。核对 X Island 中的 WorkBuddy 活动、接入和任务完成状态。
5. 报告市场目录、插件标识、客户端确认状态和真实活动证据。某一步失败时保留现场，说明从哪一步重试。
```
