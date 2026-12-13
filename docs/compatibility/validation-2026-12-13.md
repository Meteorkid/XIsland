# X Island 客户端验收记录

2026-12-13 · macOS arm64 · 2.4.1 发布前验收，代码基线为 `65fd0ef`（2.4.0）。完整发行说明见 [2.4.1 更新说明](../releases/2.4.1.md)。

[逐项能力矩阵](client-capabilities.md) · [机器可读清单](client-capabilities.json) · [脱敏测试证据](validation-2026-12-13.json) · [此前原生验收](native-agent-validation-2026-12-05.md)

## 本次范围

30 款客户端均有独立证据行、官方或上游资料、回归类和下一步。20 款有直接接口资料，9 款仅取得部分版本或字段依据，豆包工作只有平台及 MCP 规范等间接公开依据，另有此前桌面导入记录。GLM 作为模型来源单列。四个历史入口不计入。**没有宣称任何一款全功能兼容。**

## 实际运行结果

| 客户端 | 覆盖到的步骤 | 未覆盖或失败原因 |
| --- | --- | --- |
| Pi 1.3.0 | 真实 CLI 自动加载临时 `PI_CODING_AGENT_DIR` 下的 TypeScript 扩展，实际 `read`，8 个事件，同一会话，工具前后合并为 1 条，最终 completed | 使用本机固定模型响应，未使用在线服务 |
| Qwen Code 0.29.6 | 真实 CLI 加载用户配置，实际 `read_file`，6 个事件，匹配同一 `tool_use_id` 并核对文件标记 | 只收到 Stop，没有 SessionEnd，状态为 completionUnconfirmed。新审批及压缩回调只做了隔离回放 |
| Claude Code 2.1.334 | 真实 CLI 以 `--init-only` 读取独立配置，生成的 12 类配置中实际触发 SessionStart 和 SessionEnd，送达同一会话 | 无模型对话、工具或审批 |
| Codex CLI 0.177.3 | 真实 app-server 通过 `hooks/list` 读到 12 条配置，临时环境受信任数为 0 | 未授信，未在真实 Codex 里批准、拒绝或验证最终消费 |
| Gemini CLI 0.73.0 | 加载离线测试入口，空白工作区要求信任，退出码 55 | 保留原生决定，未收到真实工具事件 |
| Aider 0.86.2 | 启动实际包装器和隔离客户端，20 秒超时后退出码 143，本地固定响应端收到 0 次调用 | 原生通知未验收，原因待查。7 个进程模拟用例通过 |
| Cursor CLI 2026.12.02-8b70b6c | 仅核对命令入口与版本 | 本次无任务。此前项目级活动不能证明当前用户级加载 |
| 其余 23 款 | 本轮以项目测试、协议或导出物核对为主，历史记录见各行 | 未在本轮跑原生任务，需按版本、登录、设备、原生启用与信任条件分别验收 |

本轮没有改动用户信任、凭据或正式数据库。Pi、Qwen 的客户端与工具执行是真实的，响应来自本地固定夹具。即使配置就绪、命令受信任，也要收到与当前定义匹配的活动才可标为已接入。

## 改动和审批边界

- Codex 的 `PermissionRequest` 单独校验事件、会话、回合和工具输入。卡片分开显示命令与理由，MCP 保留完整参数。合成请求通过编译的桥接子进程、独立 SocketServer 和 SessionManager，实测允许、带理由拒绝、空对象交回及跨目录回退。没有代替用户信任命令。[官方权限格式](https://learn.chatgpt.com/docs/hooks#permissionrequest)与[官方输入定义](https://github.com/openai/codex/blob/main/codex-rs/hooks/schema/generated/permission-request.command.input.schema.json)可对照。
- 切换配置目录、关闭来源、旧回合迟到、镜像队列和新回合恢复分别测试。已关闭的已知请求不能被重复裁决，新回合允许从首次审批恢复。跨目录标识是匹配依据，不是安全凭据。
- Qwen 和 Qoder 增加压缩摘要、拒绝说明。超过 3 秒及压缩与审批交错的场景保留等待状态。Gemini 和 Tabnine 使用工具响应里的结构化错误。
- 去掉遗留通用配置模板。插件、连接器和包装器入口不再接收无合同的通用审批。Kilo 的自动修复只认完整匹配的旧插件。已修改的用户文件保持不变。
- 真实 Codex 的下一步需要用户自行审阅一次隔离测试命令。分别记录出现的卡片、实际操作、原生界面或工具结果与会话归属。任何一步缺证据都保持待验。[Codex 指南](codex-setup.md)

## 回归结果

- 2.4.1 正式打包后重新运行 Swift 全量回归及正式包内的 164 个桥接场景，结果与此前一致。版本、文件大小、DMG 和桥接程序摘要见 JSON 中的 `releaseCandidate`。2.4.0 与 2.4.1 的校验程序均通过签名检查，并拒绝错误版本号。
- 本地 Swift 全量运行共 2,340 项，2,315 通过，25 跳过，0 失败。包括按需运行的真实客户端、长稳、性能、部分渲染和外部授权夹具。另行运行的用例单独计证，不重复加进通过数。
- 矩阵列出的 59 个测试类每类至少有一项实际通过。与 30 个客户端的一一对应、配置事件集合、拒绝能力及“仅配置不能已接入”由 Swift 测试检查。
- VS Code 配套扩展 49 项通过，涵盖模拟 PearAI 宿主和传输。编译出的观察模块还通过 Swift 消息解码。没有把它计作 PearAI 实机。
- 分阶段的桥接二进制验证包含 164 个事件场景、6 个 ACP、5 个 Cody、7 个 Aider 场景和 WorkBuddy 的 11 个插件事件定义。来自不同构建的 SHA-256 分列在 [JSON 证据](validation-2026-12-13.json)。Pi 和 Qwen 在随后支持 Pi 独立目录的新构建上验收。未把前一构建结果计作最终发行验收。
- 保留失败记录。早期 Codex 测试发现会丢拒绝原因，后续回归发现过度过滤新回合。豆包测试此前找错构建目录，已改为当前测试包同目录的桥接程序。Qwen 初次测试的 ID 假设错误，已按本机实际字段更正。Gemini 和 Aider 仍未通过。

## 复核方式

在仓库根目录执行以下命令。需要先准备本地 Swift 工具链。运行 TypeScript 扩展集成用例前，在 `Sources/XIslandVSCode` 运行 `npm ci --ignore-scripts` 和 `npm test`，也可把独立编译目录设为 `X_ISLAND_TEST_VSCODE_OUT`。

```sh
set -e
out="$(mktemp -d /tmp/xi-verify-XXXXXXXX)"
swift test --scratch-path "$out/build" -j 5 > "$out/swift.log" 2>&1
python3 -B Scripts/check-client-capabilities.py --swift-log "$out/swift.log"
python3 -B Scripts/test-native-hook-bridge.py --binary "$out/build/debug/DIBridge" --report "$out/bridge.json"
bash Scripts/run-quality-gates.sh
```

需要新建隔离目录验证客户端时，另行选择本地已安装的对应版本。以下命令仅作复现说明。用临时偏好和 socket，测试前确认路径是新建空目录，切勿指向真实的配置目录。

```sh
X_ISLAND_TEST_CODEX_BINARY="$(command -v codex)" swift test --filter CodexHookTrustProbeTests.testInstalledCli
rt="$(mktemp -d /tmp/xi-codex-XXXXXXXX)"
X_ISLAND_TEST_MODE=1 X_ISLAND_TEST_RUNTIME_DIR="$rt" \
X_ISLAND_TEST_DEFAULTS_SUITE="dev.xisland.tests.${rt##*/}" \
X_ISLAND_TEST_CODEX_ROUNDTRIP=1 CODEX_HOME="$rt/profile-B" \
X_ISLAND_TEST_CLAUDE_BINARY="$(command -v claude)" CLAUDE_CONFIG_DIR="$rt/claude-config" \
swift test --filter CodexApprovalRoundTripTests
```

[离线客户端 XCTest](../../Tests/TowerIslandTests/OfflineAgentClientTests.swift)搭配[本机固定响应](../../Tests/Fixtures/clients/offline-agent.mjs)。每个入口单独运行一次，`X_ISLAND_TEST_RUNTIME_DIR` 由 `mktemp -d /tmp/xi-<客户端原始 ID>-XXXXXXXX` 生成。设置 `X_ISLAND_TEST_MODE=1`、唯一的 `X_ISLAND_TEST_DEFAULTS_SUITE` 和指向 Node 24.5.0 的 `X_ISLAND_TEST_NODE`。Pi 需要指定 `X_ISLAND_TEST_PI_CLI` 为官方 JS 入口，另设 `PI_CODING_AGENT_DIR="$X_ISLAND_TEST_RUNTIME_DIR/Pi Profile"`。Qwen 使用 `X_ISLAND_TEST_QWEN_CLI` 指向 `cli-entry.js`。测试分别过滤 `OfflineAgentClientTests.testOfficialPi` 或 `OfflineAgentClientTests.testOfficialQwen`。不需要把任何账号登录信息复制进临时目录。
