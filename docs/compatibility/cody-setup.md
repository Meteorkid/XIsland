# Cody Agent 接入

更新日期 2026-12-05

X Island 2.3.7 的包装器基于 `@sourcegraph/cody@5.5.26` 发行包中的 Agent 协议。适用于能显式指定外部 JSON-RPC Agent 启动命令的本地调用方。已打开的普通 VS Code 会话和 `cody chat` 终端模式需要各自的入口。Sourcegraph 已宣布 Cody 将于 2027 年 1 月 31 日结束服务。 [Sourcegraph 结束服务公告](https://sourcegraph.com/blog/sunsetting-cody-future-of-code-intelligence)

## 配置

1. 确认现有 Cody 客户端能独立启动该 Agent，记下实际程序、参数和稳定的客户端标识。在 X Island 设置中开启「Cody Agent 观察」。
2. 检查 `~/.xisland/bin/di-bridge` 是否可执行。它应来自当前 X Island 安装，并与当前运行实例匹配。
3. 备份调用方配置，把包装器和原命令设为该客户端的 Agent 启动程序及参数。以下是命令示意。保留你原来运行 `jsonrpc-stdio` 所需的参数，使用实际绝对路径。

```sh
"$HOME/.xisland/bin/di-bridge" cody-agent --source my-cody-client -- /absolute/path/to/cody jsonrpc-stdio
```

本命令应由原来的 JSON-RPC 客户端驱动。单独在终端运行时只等待协议输入。同一注册保留稳定 `source`，不同注册使用不同标识。包装器保留原进程的 stdout 字节、stderr 和退出码。

## 启用与授权

客户端和 Cody 继续使用已有认证及权限设置。若宿主询问是否启用自定义程序，核对包装器、原程序和参数后决定。启动日志或候选配置适合只保留运行所需的字段。分享排错材料前可移除账号、环境变量中的密钥及私有对话。

## 验证真实活动

1. 通过配置好的 JSON-RPC 客户端创建一条新会话，提交「只回复 CODY-XISLAND-CHECK-01，暂不使用工具」。
2. 在 X Island 核对该时段新出现的 Cody 来源和会话的处理中、空闲或错误状态。有回复预览时再与任务标记比较。面板 ID 与原生 `chatID` 分别核对。
3. 记录客户端启动、任务状态上报及回复三项结果。原宿主继续负责实际对话及权限。

**已有验证**包括 `Scripts/test-cody-proxy.py` 使用模拟子进程完成的字节透传、观察与协议边界。**待实测**包括实际 Cody Agent 与目标 JSON-RPC 客户端联调、会话恢复及分叉。 [接入矩阵](agent-matrix.json) · [历史验证摘要](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 处理与重试 |
| --- | --- |
| 包装器退出或宿主无法启动 | 核对原命令在该客户端可用，检查程序路径和参数数组，确认子进程使用 `jsonrpc-stdio`。必要时从备份恢复原命令对照。 |
| 普通终端 `cody chat` 有回复，岛上没有状态 | 从实际能显式启动 JSON-RPC Agent 的客户端重试。确保包装程序和 `source` 对应当前注册。 |
| 客户端可聊，X Island 没有新活动 | 核对 Cody 观察开关、实际桥接路径及 X Island 是否运行。新开会话后使用新的任务标记。 |
| 状态提示观察中断 | 观察头超过 8 KiB、正文或队列超过 2 MiB、会话超过 64 个，或解析异常时，观察会中止，原协议继续传输。新开较小的会话，再分别核对原生任务状态与活动上报。 |

可观察原生 `chatID` 对应的处理中和空闲状态、transcript 错误标记及回复预览。审批、工具控制、累计用量和稳定聊天消息历史留待另行验证。关闭 X Island 接收开关后，原客户端和 Agent 进程继续运行。

## 复制给 LLM

```text
你是我的 macOS 配置助手。请为本机 X Island 配置 Cody Agent 的显式 JSON-RPC 包装器。

已知：
- X Island 已安装，桥接是 $HOME/.xisland/bin/di-bridge。
- 该入口只适用于调用方可以显式选择 Agent 启动命令的场景；不能接管已经打开的 VS Code 会话。
- 我使用的 Cody 客户端和实际命令必须由我先提供；不要猜测或用普通 cody chat 代替。

执行：
1. 向我确认 Cody 程序路径、版本、JSON-RPC 客户端的实际启动方式，以及稳定 source 名称。
2. 准备包装命令：di-bridge cody-agent --source <source> -- /absolute/path/to/cody jsonrpc-stdio；先输出命令和将修改的客户端配置，不要直接改 IDE。
3. 我确认后，在原来的 JSON-RPC 客户端中替换该 Agent 启动命令；保留认证、模型和其他参数。
4. 启动一次只读会话，检查 X Island 是否收到处理中/空闲状态和 transcript 错误；不要期待审批或工具控制。

边界：
- 不安装 Cody、不登录、不修改 IDE 配置、不读取账号凭据。
- 不把普通终端输出当作 Agent 协议，不伪造审批或稳定聊天历史。
- 完成后报告：实际命令、source、改动位置、备份和真实事件结果。
```
