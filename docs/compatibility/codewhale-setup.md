# Codewhale（原 DeepSeek-TUI）接入 X Island

更新日期 2026-12-05

适用入口是第三方 Codewhale 0.10.0 的交互式 TUI。使用 DeepSeek 官方聊天应用或其他 TUI 版本时，通过各自实际支持的客户端入口配置。

## 准备配置

1. 在运行 Codewhale 的同一个本机终端执行 `codewhale --version`，核对 X Island 2.3.7 固定匹配的 0.10.0 版本。
2. 打开 X Island，在「设置 → 代理 → 软件接入与授权 → 查看与处理」开启 DeepSeek / Codewhale，然后准备接入。
3. 检查自动准备的实际配置路径。X Island 依次考虑 `CODEWHALE_CONFIG_PATH`、`DEEPSEEK_CONFIG_PATH`、`CODEWHALE_HOME`，再读取已有的 `~/.codewhale/config.toml` 或旧的 `~/.deepseek/config.toml`。如果本次 TUI 明确传了 `--config`，按这次启动的实际文件核对。GUI 与终端的环境变量可能不同。
4. 核对 14 类 `XIsland:Codewhale` 观察事件。第三方 TOML 字段和已有 hooks 继续保留。显式关闭 hooks 的配置继续按原设置处理。 [Codewhale v0.10.0 hooks](https://github.com/codewhale-hq/Codewhale/blob/v0.10.0/docs/HOOKS.md)

## 客户端启用与授权

在交互式 Codewhale TUI 的 `/hooks` 列表核对事件、加载路径和桥接命令。需要登录、启用或确认信任时，由用户在原客户端审阅。审批、问答和工具决定继续在 TUI 处理。X Island 接收状态和事件。

## 验证真实活动

在本机交互式 TUI 新起一轮，发送「只回复 CODEWHALE-XISLAND-CHECK-01，勿调用工具」。分别核对客户端回复、X Island 中相符的新会话和「已接入」状态。无交互 `exec` 和 ACP 的事件范围与 TUI 不同，验收用交互式入口。

**已有证据**为版本门槛、14 类观察事件、状态映射和桥接契约。真实的 0.10.0 任务、活跃状态乱序及完整原生交互仍待验收。 [兼容性矩阵](agent-matrix.json)

## 失败后如何重试

| 现象 | 下一步 |
| --- | --- |
| 未检测到或不能自动配置 | 检查真实可执行文件和版本输出。当前自动准备仅匹配受核对的 0.10.0。 |
| 无法找到写入的 hooks | 比较 X Island 发现的文件与本次 TUI 的 `--config` 或实际环境变量。备份实际读取的文件，并保持原有路径优先级。 |
| `/hooks` 没有加载或显示关闭 | 检查是否为本机交互式 TUI，确认是否有显式禁用设置。由用户决定是否启用，重开会话后核对加载结果。 |
| 客户端有回复，X Island 仍未收到活动 | 检查稳定桥接程序是否可执行、hook 路径是否指向当前运行环境。换用新标记，然后在 X Island 中重新检查。 |

## 复制给 LLM

~~~text
请核对我实际运行的是 Codewhale 0.10.0 交互式 TUI，并确认这次读取的 TOML 路径。优先让 X Island 准备观察 hooks。若需修改，先备份实际文件，仅处理可确认属于 X Island 的条目，保留旧路径、其他 hooks、关闭状态、模型和凭据。让我在 TUI 确认需要的授权，再用一条只回显唯一标记的真实任务核对活动。分别报告配置、原生加载、收到的事件和最小重试步骤。
~~~
