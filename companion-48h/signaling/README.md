# XIsland Companion 信令服务（signaling）

零依赖 Node.js（≥18）服务，clean-room 实现。只做五件事：

1. **扫码配对**：一次性令牌 + 设备公钥登记；
2. **房间 WebSocket 信令**：在 host（Mac）与 guest（手机/PWA）之间转发 SDP / ICE；
3. **状态降级通道**：WebRTC 未建连或断开时，经同一条 WebSocket 转发审批、进度等小消息，对端离线时短暂排队；
4. **桥接降级转发（协议 v2）**：无直连/DataChannel 时转发 `frame-chunk` 帧片（JPEG base64 切片）与 `control` 控制（窗口列表/采集/文字注入）及帧 `ack`。三者只实时转发、**不排队**——过期帧无用、过期 `injectText` 更不能在重连后补发执行。

5. **协议 v2.2 增量**：截图附件分片转发（inject scope、≤8MiB/256 片、独立速率桶 900 片/分钟、不排队）、任务关注与分类推送（`task-event`，approval 类需 approve scope）、设备注册表（`GET /v1/devices` 脱敏列表、`POST /v1/devices/:id/revoke` / `self/revoke` 撤销，关闭码 4004）。详见 `../docs/bridge-protocol-v2.md` §十。

不解密业务载荷（帧片/附件片为不透明 base64）、不落盘：所有状态在内存中，进程重启即全部失效（配对与房间需重建），这是刻意设计而非缺陷。

## 运行与自测

```bash
cd companion-48h/signaling
node server.mjs            # 默认监听 0.0.0.0:8787
node test/selftest.mjs     # 自测：真实起服务跑配对/过期/限流/WS 转发
# 或
npm start
npm test
```

### 环境变量

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `PORT` | `8787` | 监听端口 |
| `HOST` | `0.0.0.0` | 监听地址 |
| `PAIRING_TTL_MS` | `300000`（5 分钟） | 二维码一次性令牌有效期 |
| `SESSION_TTL_MS` | `86400000`（24 小时） | 房间与会话令牌有效期 |
| `PUBLIC_BASE_URL` | 无 | 设置后写入二维码载荷的 `server` 字段，如 `https://signal.example.com` |
| `CORS_ORIGIN` | `*` | HTTP CORS 来源；生产建议收紧到 PWA 域名 |
| `TRUST_PROXY` | 关 | `=1` 时用 `X-Forwarded-For` 首个 IP 做限流键（仅在可信反代后开启） |
| `LEGACY_GUEST_SCOPES` | `view` | 旧 host 建配对未带 `guestScopes` 时的默认授权（协议 v2.1 最小权限降级）；放宽属显式 opt-in |

生产部署请置于 HTTPS/WSS 反向代理之后：`hostToken` / `guestToken` 是房间凭证，明文 HTTP 下会被窃听。服务本身不打日志记录任何令牌。

## 配对流程

```text
Mac (host)                    信令服务                     手机 (guest)
   │  POST /v1/pairings          │                              │
   │  {hostName, hostPublicKey}  │                              │
   │ ───────────────────────────▶│                              │
   │  201 {pairingId, roomId,    │                              │
   │       token, hostToken,     │                              │
   │       qrText, expiresAt}    │                              │
   │ ◀───────────────────────────│                              │
   │  用 qrText 渲染二维码        │        扫码得到 qrText        │
   │                             │  POST /v1/pairings/:id/redeem│
   │                             │  {token, deviceName,         │
   │                             │   devicePublicKey}           │
   │                             │ ◀────────────────────────────│
   │                             │  200 {roomId, guestToken,    │
   │                             │       host:{publicKey,…}}    │
   │                             │ ────────────────────────────▶│
   │  GET /v1/pairings/:id       │                              │
   │  Authorization: Bearer hostToken（轮询到 status=redeemed， │
   │  拿到 device.publicKey 与 fingerprint 后再信任该设备）      │
   │  WS /v1/rooms/:roomId/ws?token=hostToken                   │
   │ ════════════════════ 房间信令 ════ WS …?token=guestToken ══│
```

要点：

- `token` **一次性**：兑换成功后再用返回 `409 already_redeemed`；过期返回 `410 expired`；取消后 `410 cancelled`；错误令牌 `401 invalid_token`（不会烧掉真令牌，参数校验失败也不烧）。
- 公钥对服务不透明（PEM / base64 DER / base64url 原始公钥均可，32–4096 字符），原样登记并返回 SHA-256 `fingerprint`，双方应核对指纹一致后再用它做端到端加密/验签。服务不验证公钥归属——信任建立在「扫码者即设备持有者 + 指纹核对」之上。
- `hostToken` / `guestToken` 是各自的房间会话凭证（24 小时），与一次性令牌分离；兑换响应把 host 公钥给 guest，host 轮询拿到 guest 公钥。

### HTTP 接口

| 方法与路径 | 鉴权 | 说明 |
| --- | --- | --- |
| `GET /healthz`（别名 `/readyz`） | 无 | `{ok, uptimeSec, rooms, connections, pairingsPending}` |
| `POST /v1/pairings` | 无（限流） | body `{hostName?, hostPublicKey, guestScopes?}` → `201 {pairingId, roomId, token, hostToken, expiresAt, guestScopes, guestScopesSource, qrPayload, qrText, wsPath}`；`guestScopes` 为 `view/approve/inject` 子集，缺省降级 `view` |
| `POST /v1/pairings/:id/redeem` | 一次性 `token`（body） | body `{token, deviceName?, devicePublicKey, requestedScopes?}` → `200 {pairingId, roomId, guestToken, guestScopes, grantedGuestScopes, host, device, sessionExpiresAt, wsPath}`；有效 scope = 授权 ∩ 请求，永不放大 |
| `GET /v1/pairings/:id` | `Bearer hostToken` | 轮询状态：`pending / redeemed / expired / cancelled`，含双方公钥与指纹 |
| `DELETE /v1/pairings/:id` | `Bearer hostToken` | 取消配对并关闭房间 |

二维码载荷 `qrText` 是 JSON 字符串：`{v:1, type:"x-island-pairing", pairingId, token, expiresAt, redeemPath, guestScopes, server?}`（`guestScopes` 只是给 guest UI 的副本，服务端授权为准）。

**guest scope（协议 v2.1）**：`view`=看画面/窗口/采集，`approve`=收审批卡+签决定（带 text 的 answer/modify 还需 `inject`），`inject`=文字注入。转发双向查表，越权回 `forbidden_scope`（带 `requiredScopes/grantedScopes`）并写结构化审计日志（无令牌/载荷）；guest 转发信封顶层盖章服务端断言的 `guestScopes` 供 mac-host 二次校验。详见 `../docs/bridge-protocol-v2.md` §八。host 直接渲染 `qrText` 即可；guest 扫码后拼 `server`（或预置的服务地址）+ `redeemPath` 兑换。

错误统一为 `{error:{code, message}}`。请求体上限 16 KB。

## WebSocket 房间信令

连接：`GET /v1/rooms/:roomId/ws`，凭证二选一：

- `Authorization: Bearer <hostToken|guestToken>`（原生客户端优先）；
- `?token=<hostToken|guestToken>`（浏览器 WebSocket 无法设头时用；注意代理日志可能记录 URL）。

每个角色同时只保留一条连接：同角色重连会以关闭码 `4001` 踢掉旧连接。会话过期关闭码 `4002`，配对取消 `4003`。服务端每 30 秒发 WS ping，无 pong 则断开。

### 服务端 → 客户端

| `type` | 字段 | 说明 |
| --- | --- | --- |
| `welcome` | `roomId, role, peerPresent, sessionExpiresAt` | 连接成功后第一条 |
| `peer-joined` / `peer-left` | `role` | 对端上下线 |
| `signal` / `status` / `control` / `ack` / `frame` | `from, kind, payload, id?, v?, sessionId?, seq?, ts, replayed?` | 对端转发来的消息；`replayed:true` 表示离线排队补发；v2 信封的 `v/sessionId/seq` 原样透传，`sessionId` 不剥离不改写 |
| `ack` | `id?, delivered, queued` | 你发的消息已投递，或已排队（仅 status） |
| `error` | `code, message, id?` | 如 `peer_offline`、`invalid_kind`、`payload_too_large`、`rate_limited` |
| `pong` | `id?, ts` | 回应应用层 `ping` |

### 客户端 → 服务端

```jsonc
// WebRTC 信令（对端离线直接回 peer_offline，绝不排队——过期 SDP 比没有更糟）
{"type":"signal","kind":"sdp-offer","id":"offer-1","payload":{"type":"offer","sdp":"v=0 …"}}
{"type":"signal","kind":"sdp-answer","payload":{"type":"answer","sdp":"v=0 …"}}
{"type":"signal","kind":"ice-candidate","payload":{"candidate":"candidate:…","sdpMid":"0"}}
// kind 还可为 ice-restart / renegotiate

// 状态降级通道（小消息；对端离线时排队，10 分钟内、每角色最多 50 条，上线补发）
{"type":"status","kind":"approval-request","id":"appr-1","sessionId":"sess-1","payload":{"requestId":"r1","sessionId":"sess-1","title":"允许执行？"}}
{"type":"status","kind":"approval-result","sessionId":"sess-1","payload":{"v":1,"alg":"HS256","kid":"…","payload":{"requestId":"r1","sessionId":"sess-1","kind":"approve"},"sig":"…"}}
{"type":"status","kind":"progress","payload":{"percent":42}}
// kind 还可为 state / notice

// 桥接降级转发（协议 v2，显式白名单，不再借 notice 兜底；只实时转发不排队）
{"v":2,"type":"status","kind":"frame-chunk","sessionId":"sess-1","payload":{"seq":42,"index":0,"count":3,"data":"<base64 切片，≤48KB>"}}
{"v":2,"type":"status","kind":"control","sessionId":"sess-1","payload":{"action":"injectText","text":"继续","submit":true}}
{"v":2,"type":"status","kind":"control","payload":{"action":"injected","ok":true}}
// v2 信封形式等价接受：type:"control" kind:listWindows/startCapture/stopCapture/injectText/injected/windows
// type:"ack" kind:"frame"（seq 在信封层）/ type:"frame" kind:"frame-chunk"
{"v":2,"type":"ack","kind":"frame","sessionId":"sess-1","seq":42}

{"type":"ping","id":"p1"}
```

约束：消息须为 JSON 对象，`payload` 须为对象（`ack` 可省略 payload、`seq` 放信封层）；`id` 可选（≤64 字符），在 `ack` / `error` 与转发消息中原样带回，便于对账。`payload` 上限：`frame-chunk` 64 KB，其余 `status`/`control`/`ack` 保持 8 KB；整条 WS 消息上限 96 KB（须容纳 64 KB 帧片 payload + 信封开销，否则合法帧片会被分帧层以 `1009` 先关掉）。只接受文本帧；二进制帧以 `1003` 关闭，未掩码的客户端帧以 `1002` 关闭（RFC 6455）。

审批语义提醒：`ack delivered:true` 只表示对端套接字收到了，**不等于用户批准**；批准与否只看对端回的 `approval-result`。排队补发的审批请求可能已过期，业务层应带 `requestId` 与截止时间并在收到时校验。

## 限流与过期

固定窗口、按客户端 IP（WS 消息按房间+角色）：

| 桶 | 默认 |
| --- | --- |
| 全部 HTTP | 300 / 分钟 |
| 创建配对 | 20 / 分钟 |
| 兑换令牌 | 30 / 分钟 |
| WS 连接 | 60 / 分钟 |
| WS 消息（一般） | 600 / 分钟 / 房间+角色 |
| WS `frame-chunk` | 1800 / 分钟 / 房间+角色（独立桶） |

帧片单独计数：5 fps × 3 片/帧已达 900/分钟，混在一般桶（600/分钟）里既误杀画面、又会饿死排在后面的审批/控制消息；独立桶 1800/分钟 = 30 片/秒（约 10 fps × 3 片），同时把失控 host 的最坏带宽 bound 在自己房间内约 30 × 64 KB/s。一般消息超限行为不变。

超限返回 `429 {error:{code:"rate_limited"}}` + `Retry-After` 头（WS 消息超限回 `error` 帧，不断开）。配对令牌默认 5 分钟过期，房间/会话默认 24 小时过期；过期配对保留墓碑 10 分钟，使迟到兑换得到明确的 `410/409` 而非 `404`。

## 作为库嵌入（测试/联调）

```js
import { createSignalingServer } from "./server.mjs";
const app = createSignalingServer({ pairingTtlMs: 60_000 });
const { port } = await app.listen(0);   // 0 = 随机端口
await app.close();
```

可覆盖项见 `server.mjs` 的 `DEFAULTS`（TTL、载荷上限、排队上限、连接上限、心跳、`rateLimits` 等）。

## 已知边界（48h 版）

- **单进程内存状态**：多实例部署需先把 pairings/rooms 抽到共享存储（如 Redis）并做跨实例转发；当前适合单实例 + 反代。
- **无 TURN/STUN**：本服务只转发信令；ICE 服务器配置由客户端自带，跨网穿透失败时靠状态通道降级。
- **公钥不验真**：见上文指纹核对；如需防中间人，应在端到端层用登记公钥做挑战-应答后再信任房间。
- **无持久化与审计日志**：重启即清；需要审计时在反代层记录（注意脱敏 `?token=`）。
