# X Island 本机离线适配验收

2026-12-26 · macOS · 3.0.0 发布前验收，基于 2.5.2。下文保留当次测试环境与结果。

**结论**　Claude Code 与 WorkBuddy 随包 CLI 已经通过原生事件、工具实读、定向续聊和隔离接收器重启验证。Codex 实测指定线程续聊，但没有替用户确认 hooks 信任。Cursor 的短时回复、Grok 终端和共享 Copilot 只通过本地回放。32 个入口的能力与限制见[客户端矩阵](client-capabilities.md)。

## 证据边界

- 客户端使用空白配置、独立 socket、本机固定响应和临时历史库。没有使用线上模型、真实账号凭据、已安装应用的日常数据或原生点击授权。
- 真实任务指在本机启动实际客户端进程，对临时文件执行只读工具。接入验收使用正式的 `SocketServer`、`SessionManager` 和接入状态判断。安装清单由测试指定，任务和工具事件来自客户端。提醒次数是接收器的回调记录。
- 重启指退出并重新启动测试接收进程、重新打开同一临时历史与偏好、使用相同配置启动新客户端进程。未替换系统安装包，也不据此确认桌面窗口重绘、手势或可访问性权限。
- 二进制回放使用真实桥接程序和临时 Unix socket，输入与回执由夹具构造。此类结果不能代表厂商已登录或已消费审批决定。

## 本机客户端

| 客户端 | 实际验证 | 仍需单独验收 |
| --- | --- | --- |
| Claude Code CLI 2.1.334 | 从独立 `CLAUDE_CONFIG_DIR` 加载生成的 hooks，两个同项目会话只向 A 续聊一次。读取测试文件，允许和带理由拒绝各测一次，均核对了备用确认撤销 | 线上服务、前台终端刷新、问答、计划 |
| WorkBuddy 5.13.2 随包 CLI 2.185.0 | 通过 `--plugin-dir` 加载导出的观察插件，核对 `Read` 和 `FinalStop`，检查最后一轮与逐字回显。分别验证了本机 Node 22 与 24 | 日常桌面市场安装、真实标签同步和旧插件人工取舍 |
| Codex CLI 0.177.3、桌面随包核心 0.180.0-alpha.5.1 | 两套独立目录各发现 12 条命令，未信任。各用实际 `view_image` 返回完整测试图。App Server 续聊只进入指定原线程。开始与结束事件按真实线程和回合 ID 回放 | 原生信任、原生审批消费、日常任务上报、桌面标签同步 |
| Pi 0.58.0（OpenClaw 随包） | RPC 模式加载扩展，实读测试文件，收到 6 条活动，工具只记录一次，会话最终结束 | 当前独立安装版和其他调用模式 |
| Cursor CLI 2026.12.02-8b70b6c | 版本和命令入口可用。隔离运行到账号验证停止 | 原生 `stop` 回信及 `beforeSubmitPrompt` 是否收到，项目与用户 hooks 加载范围 |
| VS Code 1.151.1 | 内置 GitHub Copilot Chat 0.79.0 清单可辨认。附带的启动器报告没有独立 CLI | 登录后新旧会话模式、工具上报及远程环境 |
| Grok Terminal UI、Gemini CLI、Qwen Code、Kimi Code CLI、Aider | 本机未找到可运行的对应独立 CLI，按配置与合成合同回归。Kimi 桌面端不代替 Kimi Code CLI | 需要相应客户端再做真实活动验收 |

Claude Code 和 WorkBuddy 的 A、B 会话首轮各提醒一次。只向 A 发送续聊后，两条计数分别为 2 和 1。隔离接收器重新启动后，保留「已接入」证据，新会话 C 只提醒一次，历史任务不重新提醒或恢复发送资格。Codex 只证明真实线程的读取、续聊和临时历史重新打开。没有将模拟活动登记为真实接入。

## 可靠性回归

### 隔离候选版窗口复核

本轮另外将候选版安装在独立应用目录。它使用单独的包标识、临时配置、历史库和 socket。只在临时构建副本注入测试目录、客户端入口和记录窗口关闭原因的日志。使用 macOS 原生可访问性控件点击「接入体检」「再次体检」「去查看」和「回复」「发送」。用例中的插件、损坏 JSON 和命令数量均为测试样例。

- 体检能分别指出 Codex 未信任、TRAE 国际版命令不全、WorkBuddy 重复插件和失效接收端。重查后保留第三方命令与损坏文件。恢复测试样例后 15 个文件摘要一致。
- 真实 Codex 线程与 Claude Code 会话各做一组同项目、同标题的 A/B 交叉回复。WorkBuddy 随包 CLI 分别验证双重加载、仅市场登记和修复后双重加载三组。逐条核对客户端原生记录和本机固定响应的会话标记。共 10 次定向提交，各收到一次，其他会话未收到相应标记。Codex 候选 UI 的起止事件由测试程序重放，原生信任仍待验。
- 在 Codex 原线程先推进一轮，岛内保留的旧草稿被拦截。Cursor 与 OpenCode 使用实际窗口、编译桥接和模拟宿主回执，未运行其线上任务。Cursor 手动关闭面板时立即放弃投递，保留草稿。完整等待到期由独立的 `OfflineHookFlowTests` 验证。
- 修复前，WorkBuddy 市场登记与显式加载叠加时客户端只处理了一次，岛内同一输入却有两条。修复后再次双重加载，每条测试会话保留两条用户输入和两条助手回复。只防止新增重复记录，不批量清理既有历史。

### 自动回归

- Cursor 的返回消息只交给当前 `stop`。单次回复需匹配聊天、目录和未见过的后继回合，迟到的相同文本、不同聊天或错误回执不能清除草稿。关闭编辑器会释放等待，过期后回车不会覆盖剪贴板。客户端若不回报对应的提示，则保留草稿并提醒先核对。
- Grok Terminal UI 独立回放 14 种事件。压缩开始和结束分别处理，主会话结束后旧事件不复活任务。窗口版的身份和验收结果不计入终端。
- Copilot 新宿主与 CLI 共享同一套配置。按原始事件和毫秒时间去重，无调用 ID 时按规范化的参数配对。旧 Local 与新版可独立开关。正式版与 Insiders 的旧配置分别核对。
- 接入体检预览已有、预计和保留的命令数量，提示重复 WorkBuddy 观察插件、检查失败、无效自定义目录及缺失的地图配置。只读检查不会修复文件、删除副本或替用户授权。
- 任务事件与上下文地图 MCP 握手分别记录。豆包工作需要实际调用 `xisland_activity`。重启、撤销授权、切换配置目录及旧证据迁移有独立回归。
- 186 个桥接场景、11 种 WorkBuddy 插件事件及 49 项 VS Code 扩展测试通过。跨语言传输测试按预期合并一条排队的中间状态，69 条输入形成 68 个接收帧。

## 在独立工作目录复测

先在独立的 macOS 工作目录按项目说明构建。测试从现有 PATH 选择本机命令，不下载安装客户端，不要求 API 密钥。使用当前用户独占的新目录，不要指向日常 socket、已登录的配置或正式历史。

~~~bash
set -e
scratch="$(mktemp -d /private/tmp/xi-build-XXXXXXXX)"
results="$(mktemp -d /private/tmp/xi-checks-XXXXXXXX)"
swift test --scratch-path "$scratch" --jobs 6 >"$results/swift.log" 2>&1
python3 -B Scripts/check-client-capabilities.py --swift-log "$results/swift.log"
python3 -B Scripts/test-native-hook-bridge.py --binary "$scratch/debug/DIBridge" --report "$results/bridge.json"
python3 -B Scripts/test-workbuddy-plugin.py --binary "$scratch/debug/DIBridge" --report "$results/workbuddy.json"
~~~

要运行真实客户端的固定响应测试，请只选择已安装的入口。每个命令使用新的临时目录。审批用例只对夹具中的 `Read` 发出单次决定。

~~~bash
python3 -B Scripts/test-offline-replies.py --scratch-path "$scratch" --client claude_code --report "$results/claude.json"
python3 -B Scripts/test-offline-replies.py --scratch-path "$scratch" --client workbuddy --report "$results/workbuddy-reply.json"
python3 -B Scripts/test-offline-replies.py --scratch-path "$scratch" --client codex --report "$results/codex.json"
python3 -B Scripts/test-offline-replies.py --scratch-path "$scratch" --claude-decision allow --report "$results/allow.json"
python3 -B Scripts/test-offline-replies.py --scratch-path "$scratch" --claude-decision deny --report "$results/deny.json"
~~~

要复核窗口版命令、共享 Copilot 和 Grok 的本地模拟宿主，使用单独的空目录。

~~~bash
X_ISLAND_TEST_MODE=1 X_ISLAND_TEST_ENFORCE_PEER_AUTH=1 X_ISLAND_TEST_HOOK_FLOW=1 \
X_ISLAND_TEST_RUNTIME_DIR="$(mktemp -d /private/tmp/xi-flow-XXXXXXXX)" \
swift test --scratch-path "$scratch" --filter OfflineHookFlowTests
~~~

## 重试与限制

如果缺少客户端、Node 或本机沙箱，跳过该端并记录原因。已有报告不会被覆盖，复测时另选文件名。若原生请求未返回，先看测试目录下的 `swift.log` 和客户端错误日志，确认终端版本、输入模式以及临时配置路径。不要用关闭权限检查、授予全局信任或读写日常账号替代失败用例。测试目录中的临时历史与客户端日志只在本机保留，不应上传。
