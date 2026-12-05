# Zed 外部 ACP Agent 接入 X Island

更新日期 2026-12-05

本指南针对 macOS 上 X Island 2.3.7 与 Zed 中的**自定义外部 ACP Agent**。先确认 Agent 自己能通过 ACP 运行，再将该条目的启动命令交给 X Island 包装。Zed 内置 Agent、补全和未包装的注册表 Agent 有各自的运行路径。 [Zed 外部 Agent 文档](https://zed.dev/docs/ai/external-agents)

## 配置

1. 启动 X Island，在接入窗口开启 Zed。核对当前运行实例的用户级桥接 `~/.xisland/bin/di-bridge` 可执行。
2. 在 Zed 打开 **Agent Settings → External Agents → Add Agent → Add Custom Agent**。Zed 会打开所用的 settings 文件，找到 `agent_servers` 下你要设置的单个 Agent 条目。
3. 备份实际设置。把该条目单独存成 `agent-entry.json`，留在本机私有目录。以下只是结构示意，`command` 与 `args` 用这个 Agent 已经能运行的真实值，`type` 保持 `custom`。

```json
{"type":"custom","command":"/absolute/path/to/agent","args":["acp"],"env":{}}
```

在存放该条目的目录运行以下命令，生成候选文件。一个注册使用一个稳定的 `--source` 名称。

```sh
umask 077
out=$(mktemp -d "${TMPDIR:-/tmp}/xisland-zed.XXXXXX") || exit
bridge="$HOME/.xisland/bin/di-bridge"
if test -x "$bridge" &&
    "$bridge" acp-config --host zed --source my-zed-agent < agent-entry.json > "$out/entry.json"; then
  printf '%s\n' "$out/entry.json"
else
  printf '%s\n' '请检查用户级桥接和单个自定义 Agent 条目。' >&2
fi
```

核对候选中原程序、参数和环境设置仍在，再将该条目合并回实际 `agent_servers`。保留其他 Agent、MCP、注释和认证。 [共用 ACP 配置与还原说明](acp-setup.md)

## 启用与授权

在 Zed Agent Panel 的新会话中选择刚设置的外部 Agent。模型登录和原生权限由 Zed 及 Agent 流程处理。若编辑器询问能否启动自定义 Agent，审阅桥接和原命令后再确认。包装器只从协议流观察活动，决定权留在原编辑器。

## 验证真实活动

1. 在刚选中的外部 Agent 新会话发送「只回复 ZED-XISLAND-CHECK-01，暂不使用工具」。
2. 核对 Zed 任务实际启动，再回 X Island 找来源为 Zed 的新会话及同一轮活动。必要时在接入窗口点「重新检查」。
3. 分别记录宿主启动、模型回复和活动是否到达。对权限、并行会话或恢复的验证另外记录。

**已有验证**包括编译 ACP 包装器的模拟进程联调、字节转发及观察契约。**待实测**包括 Zed 实际加载、真实模型任务、完整交互和大历史。 [历史验证摘要](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 处理与重试 |
| --- | --- |
| 生成失败 | 检查桥接是否为当前实例的用户级可执行文件，以及输入是否为有效的单个 JSON 对象，包含 `type: custom`、可用命令和字符串参数。 |
| Zed 列表没有新条目 | 核对 Zed 打开的实际设置文件及 `agent_servers` 条目名称。按客户端提示重载后选中该条目。 |
| Agent 无法启动 | 核对原程序与参数在同一主机能使用，必要时由用户在 Agent 中完成原生登录。可从备份恢复原条目对照。 |
| Zed 有回复，岛上没有新活动 | 检查当前选中的是经包装的外部 Agent，以及 X Island 已开启 Zed 来源。用新会话和新标记重试。 |

## 复制给 LLM

```text
请帮我验证本机 Zed 的外部 ACP Agent 与 X Island。先问我已有外部 Agent 的真实命令和 Zed 设置文件位置。备份后仅用 acp-config --host zed 生成候选，待我确认再合并选中的 custom 条目。保留现有环境、认证和其他 Agent。请指引我在 Zed 选中外部 Agent 完成必要确认，以新任务的标记验证 X Island 收到 Zed 活动。记录待验证的分支和失败重试入口。
```
