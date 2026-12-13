# Aider 接入 X Island

更新日期 2026-12-13

**2.4.1 验证范围**　七项模拟进程场景通过。官方 Aider 0.86.2 在 20 秒内未连接本地固定响应端。此次尝试以超时结束，未实测到原生通知。[本轮证据](validation-2026-12-13.md)

Aider 使用 X Island 的显式启动入口来记录进程和原生通知。这个入口适用于 macOS 的 X Island 2.3.7，固定协议参考 Aider 0.86.2。

## 准备配置

1. 从实际使用 Aider 的本机终端检查 `command -v aider` 和 `aider --version`。
2. 在 X Island 的「设置 → 代理 → 软件接入与授权 → 查看与处理」中开启 Aider，根据该行提示准备入口。
3. 核对 `~/.xisland/bin/xisland-aider`。之后从同一个本机终端用它启动，原有 Aider 参数可继续传入。

~~~bash
"$HOME/.xisland/bin/xisland-aider" --xisland-help
"$HOME/.xisland/bin/xisland-aider"
~~~

第一条命令用于检查包装器，第二条启动一个普通的 Aider 会话。包装器的通知参数仅作用于本次启动。已有 YAML、`.env`、模型和凭据继续由 Aider 读取。显式传入的通知设置由 Aider 自身解析。 [Aider 通知说明](https://aider.chat/docs/usage/notifications.html)

## 客户端确认

由用户在 Aider 的终端处理模型登录、命令和文件确认。通知只表示 Aider 发出了一条原生通知。X Island 可以提示查看终端，进程退出和通知分别观察。

## 验证真实活动

1. 保持 X Island 运行，在自己的本机测试目录中执行 `xisland-aider`。
2. 给 Aider 发一条只回显 `AIDER-XISLAND-CHECK-01` 的消息，核对 Aider 的回复。X Island 对这条路线显示进程会话及通知，按本次启动的时间和进程核对。
3. 正常退出 Aider 后，确认 X Island 中对应包装会话的退出状态。

**已有证据**为编译包装器、临时 socket、替身客户端和终端信号测试。Aider 0.86.2 真实模型任务、完整轮次与工具事件仍待验收。 [兼容性矩阵](agent-matrix.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 找不到 `aider` | 在将启动包装器的同一个终端确认 Aider 的可执行路径，再在 X Island 重新检查。 |
| 找不到 `xisland-aider` 或入口不可执行 | 重新准备 Aider 入口，保留已修改的文件及符号链接。用 `--xisland-help` 检查新入口。 |
| Aider 有回复，X Island 没有进程活动 | 核对实际启动命令是否为 `xisland-aider`，并确认 X Island 正在运行。再启动一轮新会话。 |
| 进程可见但缺少通知 | 检查 Aider 的通知选项及实际运行版本。使用 `--no-notifications` 或自定义通知命令时，以能验证的进程活动为准。 |

## 复制给 LLM

~~~text
请检查本机 Aider 与 X Island 的连接。确认真实 aider 命令在当前终端可用，优先让 X Island 准备 xisland-aider。保留 YAML、.env、模型、凭据和自定义入口。先用 --xisland-help 核对包装器，再请我从该入口跑一个只回显唯一标记的真实任务。分别报告 Aider 回复、X Island 中的新进程及通知、进程退出，以及失败时的下一步。
~~~
