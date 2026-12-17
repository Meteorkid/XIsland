# 审批状态通道（companion-48h / approval）

> **一句话**：把「Agent 等你拍板」做成结构化事件——可批准 / 拒绝 / 改参数，决定带签名防伪造，经微信桥推送与回执，分类可静音，并生成与现有伴端协议兼容的状态快照。

Clean-room 实现：只读参考本仓 `Sources/CompanionShared/CompanionProtocol.swift` 的语义与 `muse-wechat-bridge` 的命令行接口，不复制其代码。零依赖 Node ≥ 20（ESM）。

## 快速验证

```bash
cd companion-48h/approval
npm test          # 21 个自测（node:test）
npm run demo      # 快照 + 摘要 + 微信推送计划（dry-run，不发任何消息）+ 签名改参决定
npm run check     # 语法检查 + 自测
```

## 模块一览

| 文件 | 职责 | 关键导出 |
|---|---|---|
| `src/model.mjs` | 结构化审批事件与状态机 | `createApprovalRequest`、`applyDecision`、`ApprovalRegistry`、`toCompanionCommand(V2)` |
| `src/signing.mjs` | 签名信封，防伪造 / 防重放 | `signEnvelope`、`verifyEnvelope`、`ReplayGuard`、`canonicalize` |
| `src/mute.mjs` | 分类静音策略 | `createMutePolicy`、`evaluateMute` |
| `src/snapshot.mjs` | 状态快照 / 摘要生成器 | `SnapshotGenerator`、`digestOf`、`buildExampleSnapshot` |
| `src/wechat.mjs` | 微信桥推送适配 + 回执解析 | `createWeChatPusher`、`formatApprovalPush`、`parseWeChatReply` |
| `examples/demo.mjs` | 端到端示例（dry-run） | — |
| `test/approval.test.mjs` | 自测 | 21 用例 |

## 1. 结构化审批事件模型

审批请求是一个不可变对象，决定只能落一次：

```js
const request = createApprovalRequest({
  id: 'req-001', sessionId: 'sess-1', agent: 'Claude Code',
  title: '删除旧构建产物', project: 'XIsland', action: 'rm -rf build/',
  risk: 'high',                       // low | medium | high | critical
  category: 'approval',               // approval | question | alert | info
  params: { limit: 10, dryRun: false },
  editableParams: {                   // 只有这里列出的键可被「改参数」修改
    limit:  { type: 'number', min: 1, max: 100 },
    dryRun: { type: 'boolean' },
  },
  // createdAt / expiresAt 可注入；默认 15 分钟过期
});
```

决定四种：`approve`（批准）、`deny`（拒绝，可带 reason）、`modify`（改参数）、`answer`（回答提问）。状态机：

```text
pending ──approve──▶ approved
        ──deny─────▶ denied
        ──modify───▶ modified     （记录 params 与合并后的 effectiveParams）
        ──answer───▶ answered
        ──超时─────▶ expired
```

硬约束（与伴端协议同一套安全语义）：

- **决定绑定用户当时看到的那一条**：`decision.sessionId` 必须与请求一致，队列变动不会批错对象。
- **一次性**：已决定的请求再次决定直接抛错；过期请求不能决定。
- **改参数走白名单**：只能改 `editableParams` 声明的键，并校验类型 / `enum` / `min` / `max` / `maxLength`；密钥类键名（`token`、`secret` 等）禁止声明为可远程修改，展示时一律脱敏为 `•••`。
- **短码**：每个请求带 6 位无易混字符的短码（由 id 确定性派生），供聊天里打字回执；`ApprovalRegistry` 负责短码解析、去重与碰撞检测。

### 与 CompanionProtocol.swift 的映射

| 本模块 | 协议 v1 | 说明 |
|---|---|---|
| phase / 优先级 | `CompanionPhase`（approval 4 > question 3 > running 2 > processing 1 > idle 0） | 未知 phase 容错降为 `idle`，不抛错 |
| `toCompanionCommand` | `{kind, sessionId, text?}` | approve / deny / answer 原样映射 |
| modify（v1） | `answer` + 版本化 JSON 文本 `{"v":1,"modify":{…},"requestId":…}` | v1 无 modify kind，先借 answer 通道，Mac 侧可识别 |
| `toCompanionCommandV2` | 建议 v2 新增 `{kind:'modify', sessionId, requestId, params}` | 改参数成为一等公民 |
| `allowsDecisions` | 快照字段，默认 `false` | 只能由 Mac 下发放开，伴端不得自放 |

## 2. 签名防伪造设计

聊天桥、局域网中继、推送回调都不可信：**能注入一条消息的人，不应能批准任何事**。跨进程的决定一律装进签名信封：

```json
{ "v": 1, "alg": "EdDSA", "kid": "phone-1", "iat": 1766…, "exp": 1766…,
  "nonce": "…", "payload": { "kind": "approve", "sessionId": "sess-1" }, "sig": "…" }
```

| 机制 | 作用 |
|---|---|
| `alg: EdDSA`（Ed25519，**首选**） | 伴端 / 聊天侧持私钥，Mac 只持公钥；验证端被攻破也铸不出批准 |
| `alg: HS256`（HMAC-SHA256，兜底） | 已配对设备共享密钥时用；密钥等同审批权，必须进 Keychain |
| 签名覆盖除 `sig` 外全部字段的规范化 JSON | 改 payload / kid / exp / nonce 任一处即验签失败 |
| `exp`（默认 5 分钟）+ `iat` 时钟偏移容忍 60s | 截获的信封很快作废 |
| `nonce` + `ReplayGuard` | 窗口内也只能用一次，防重放 |
| `kid` + `{kid: key}` 映射 | 密钥轮换：新 kid 上线、旧 kid 下线即可 |

本模块**不生成、不存储、不记录**任何密钥，调用方注入（设备上走 Keychain / 安全入口）。验签失败抛带稳定 `code` 的错误（`bad_signature` / `expired` / `replay` / `unknown_kid` / `malformed`），便于审计，且不向发送方泄漏细节。

## 3. 微信桥推送适配

对接 `muse-wechat-bridge` 的主动推送接口（只读参考其 CLI 契约）：

```bash
ilink.py proactive <to> <text> [--key <id>]   # 用缓存的 context_token 主动推送
```

适配器只**组装 argv** 并交给注入的 runner，自身不 spawn 进程、不读桥凭证、默认 dry-run：

```js
const pusher = createWeChatPusher({
  to: '<owner ilink_user_id>', ilinkPath: '<bridge>/ilink.py',
  dryRun: false,
  runner: (argv) => execFileAsync(argv[0], argv.slice(1)),  // argv 数组，绝不拼 shell
  mutePolicy,
});
await pusher.push(request);   // { delivered, reason, key, argv }
```

- **幂等键** `approval-<requestId>` 对应桥的 `--key`，重试不重复投递；本机也先去重。
- **推送文案**含风险色标、动作、脱敏参数、可改参数与回执指令，例如：

  > 🟠 待审批 · Claude Code
  > 删除旧构建产物
  > …
  > 批准 FN5SDU
  > 拒绝 FN5SDU
  > 改 FN5SDU limit=<新值>

- **回执解析** `parseWeChatReply`：`批准 <码>` / `拒绝 <码> [理由]` / `改 <码> k=v …`（值自动识别布尔 / 数字 / 字符串）/ `回答 <码> <文本>`。
- **信任边界**：聊天消息本身不是授权。宿主必须先确认发送者是桥白名单绑定的主人，再把决定装进签名信封验签，最后才 `registry.decideByCode(...)`。桥的 `context_token` 约数小时失效、失效时推送会失败——适配器把桥非零退出码如实返回为 `bridge_error`，不盲目重试。

## 4. 分类静音

`evaluateMute(policy, event, { now, lastSentAtByCategory })` 返回 `{ deliver, reason }`，规则按序首个命中生效：

| 顺序 | 规则 | reason |
|---|---|---|
| 1 | `critical` 风险审批默认穿透静音（可关 `criticalBypass`） | `critical_bypass` |
| 2 | 分类被静音（`approval` / `question` / `alert` / `info`） | `category_muted` |
| 3 | 夜间时段（支持跨午夜、时区偏移） | `quiet_hours` |
| 4 | 分类最小推送间隔（限频） | `rate_limited` |
| 5 | 其余放行 | `ok` |

**静音 ≠ 丢弃**：只扣下推送，请求仍是 `pending`、仍出现在快照里，reason 可用于 UI 说明（如「夜间静音中」）。

## 5. 状态快照生成器

`SnapshotGenerator` 产出与 `CompanionSnapshot` 线兼容的 JSON（ISO-8601 日期、单调递增 `sequence`、按优先级排序、`pendingCount`），`digestOf` 降维为蓝牙摘要并保证 **≤ 512 字节**（超限时按码点收缩 title / project，不切坏汉字）：

```js
const gen = new SnapshotGenerator({ allowsDecisions: true });  // 默认 false，安全侧
const snapshot = gen.fromRequests(registry.pending(), backgroundSessions);
const digest = digestOf(snapshot);   // focus + totalCount + pendingCount
```

`buildExampleSnapshot()` 给出一份可直接看的示例（1 审批 + 1 提问 + 1 运行 + 1 空闲），demo 与自测共用。

## 安全边界小结

- 本目录**不发送任何真实消息**：推送默认 dry-run，live 模式必须由宿主显式注入 runner。
- 不读取微信桥的凭证 / 数据目录，不写本目录之外的任何文件。
- 密钥、主人 id、桥路径全部由宿主注入，代码与示例中只有占位符。

## 后续接入点（不在本子任务范围）

1. Mac host：把 `SessionManager` 的待审批会话转成 `createApprovalRequest`，决定回执走现有 socket / hook 通道，并识别 v1 的 modify-over-answer 文本。
2. 协议 v2：`CompanionCommand` 增加 `modify` kind（形状见 `toCompanionCommandV2`）。
3. 配对流程下发 Ed25519 公钥与 `kid`，轮换策略与吊销列表。
4. 微信桥入站 hook 把主人回复喂给 `parseWeChatReply`，验签后落决定，并回一条确认推送。
