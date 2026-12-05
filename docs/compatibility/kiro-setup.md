# Kiro CLI V3 接入 X Island

更新日期 2026-12-05

X Island 2.3.7 提供以 **Kiro CLI 2.31.0 的 V3 引擎**为基线的观察模板，覆盖会话开始、提交提示、工具准备、工具结果、回合结束和会话关闭。模板已通过项目契约测试，真实客户端加载及工具任务待验收。

## 生成配置

先用 `kiro-cli --version` 确认实际 CLI 版本为 `2.31.0`。打开 X Island 的「设置 → Agent 配置 → 软件接入与授权 → 查看与处理」，开启 Kiro，点击「查看接入文件」取得独立模板。也可以用已准备的用户级桥接生成候选文件。

```sh
umask 077
bridge="$HOME/.xisland/bin/di-bridge"
out=$(mktemp -d "${TMPDIR:-/tmp}/xisland-kiro.XXXXXX") || exit
if test -x "$bridge" &&
    printf '{}\n' | "$bridge" kiro-config-v3 --cli-version 2.31.0 --engine v3 > "$out/xisland-kiro-observer.json"; then
  printf '%s\n' "$out/xisland-kiro-observer.json"
else
  printf '%s\n' '请在 X Island 中重新准备接入文件，并核对 CLI 版本。' >&2
fi
```

输出是完整的独立 hook 文档，顶层有 `version` 和 `hooks` 数组，**不是** `settings.json`，也不是 agent 配置的 `hooks` 字段。命令只输出 JSON，不执行 Kiro，不修改任何现有配置。其他版本或未明确 V3 的请求会被拒绝；版本参数表示选定的文档基线，不代表 XIsland 已检测或验证本机版本。

## 安装和授权

检查生成的 JSON 后，将它保存为 CLI 全局目录中的 `hooks/xisland-observer.json`。默认完整路径是 `~/.kiro/hooks/xisland-observer.json`。若启动 Kiro 的环境设置了 `KIRO_HOME`，使用该目录下的 `hooks/xisland-observer.json`。只选一个作用域，避免重复上报。已有同名文件时先备份，再按下一节合并。

```sh
kiro-cli chat --v3
```

在这个新会话中用 `/config` 查看 Hooks 及来源，核对六条观察事件和实际 `di-bridge` 路径。工作区信任、Hook 运行提示和工具请求在 Kiro 内审阅。 [官方路径及激活规则](https://kiro.dev/docs/hooks/) · [CLI 2.31 的 KIRO_HOME 支持](https://kiro.dev/changelog/cli/2-31/) · [配置面板](https://kiro.dev/changelog/cli/2-21/)

本入口面向 CLI V3，使用一个全局作用域即可。Kiro IDE、Web、旧 Amazon Q 和 Classic/V2 的行为需要各自核对。初次验收使用交互式会话，按原生提示确认 Hook 和工具权限。 [官方运行模式说明](https://kiro.dev/docs/cli/headless/)

## 验证真实活动

1. 保持 X Island 运行，在刚核对过的 Kiro 会话中发送「只回复 KIRO-XISLAND-CHECK-01，暂不使用工具」。
2. 回到 X Island，核对 Kiro 来源是否出现该任务或同一轮的新活动，再到接入窗口点「重新检查」。确认接入以新任务到达 X Island 为准。
3. 如需验证工具事件，在测试目录内发一个你愿意批准的只读操作，并在 Kiro 内处理权限。把纯文本接入测试和工具事件测试分开报告。

**已有验证**包括模板生成、合并、移除及合成六类事件的桥接回归。**待实测**包括 Kiro CLI 2.31.0 V3 的实际加载、真任务及工具活动，IDE 和其他 CLI 版本分别验收。 [历史验证摘要](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 处理与重试 |
| --- | --- |
| 找不到模板或导出失败 | 核对 X Island 中 Kiro 的安装检测与开启状态、桥接是否可执行，并确认导出参数是 `2.31.0` 和 `v3`。其他版本的 Hook 格式请先按对应 Kiro 文档核对。 |
| `/config` 未列出 Hook | 核对当前会话是否为 V3、实际 `KIRO_HOME` 及该目录下的独立 Hook 文件。处理同名冲突后再开新会话。 |
| Kiro 显示 Hook，但 X Island 没有新任务 | 核对命令指向当前运行实例的用户级桥接和 X Island 接收开关。在 Kiro 中处理实际提示，再用一个新标记测试。 |
| 同一任务出现重复活动 | 核对全局及项目 Hooks 列表，备份后只保留一个来源的 X Island 条目。重开 V3 会话后再检查。 |
| 回合停止后显示完成未确认 | 这是 `Stop` 的观察状态。关闭会话后查 `SessionEnd`，或继续在 Kiro 核对任务实际结果。 |

## 更新或移除

更新时把现有 **独立 hook 文件**输入同一个导出命令，先写入不同的临时文件并检查，再替换原文件。不要让输入与重定向输出指向同一个文件。

```sh
umask 077
bridge="$HOME/.xisland/bin/di-bridge"
out=$(mktemp -d "${TMPDIR:-/tmp}/xisland-kiro.XXXXXX") || exit
target="${KIRO_HOME:-$HOME/.kiro}/hooks/xisland-observer.json"
"$bridge" kiro-config-v3 --cli-version 2.31.0 --engine v3 < "$target" > "$out/updated.json"

"$bridge" kiro-config-v3 --remove < "$target" > "$out/removed.json"
```

合并和移除保留第三方 hooks；本应用的条目若被手动修改，会停止变换，避免删除定制内容。完全独立且未添加其他内容的 `xisland-observer.json` 也可直接由用户删除。变更在下次启动会话后验证。

## 当前限制

- 没有原生工具调用 ID，不按名称猜测并行工具的对应关系；前置事件只报告“准备调用”。
- `Stop` 只表示本轮准备结束，可能不含答案；其他 hook 仍可要求继续执行，因此显示“完成未确认”，不直接宣布空闲。只有 `SessionEnd` 才关闭会话。
- 官方 V3 schema 与 CLI actions 的超时字段仍不一致，导出省略这两个可选字段，采用客户端默认超时；观察命令不等待岛上审批，不向模型输出内容。
- 不提供原生批准/拒绝按钮，也没有证明子代理树、配置热加载或所有客户端模式。

协议与测试范围见[发布验证摘要](release-verification-2.0.0.json)；官方事件定义见 [Kiro hooks](https://kiro.dev/docs/hooks/) 与 [hook actions](https://kiro.dev/docs/hooks/actions/)。

## 复制给 LLM

```text
你是我的 macOS 配置助手。请为 Kiro CLI 2.31.0 V3 生成并安装 X Island 观察 hooks。

已知：
- X Island 已安装，桥接是 $HOME/.xisland/bin/di-bridge。
- 生成的是独立的 hook 文档，不是 settings.json，也不是 agent 配置里的 hooks 字段。
- 默认安装位置是 $HOME/.kiro/hooks/xisland-observer.json；如果设置了 KIRO_HOME，使用 $KIRO_HOME/hooks/xisland-observer.json。
- 该入口只观察，不接管审批；Kiro IDE、Web、旧 Amazon Q 和 Classic/V2 不在本次范围。

执行：
1. 确认本机 kiro-cli 版本与会话引擎；版本不是 2.31.0 或无法确认时停止，不要用别的版本猜测。
2. 使用用户级 di-bridge kiro-config-v3 --cli-version 2.31.0 --engine v3 生成到临时目录的新文件；输出 diff，不要覆盖现有文件。
3. 如果目标文件已存在，先备份，再用导出命令合并；保留第三方 hooks，不删除用户修改过的条目。
4. 我确认后写入上述单一作用域；不要同时复制到项目 .kiro/hooks。
5. 用 kiro-cli chat --v3 启动，在 /config 查看 Hooks 来源，再提交一条只读任务，检查 X Island 是否出现会话。

边界：
- 不自动开启工具信任或审批；不伪造批准/拒绝按钮。
- Stop 只表示本轮准备结束，可能不是最终完成；只有 SessionEnd 才关闭会话。
- 完成后报告：生成文件、写入位置、备份、/config 来源和真实事件结果。
```
