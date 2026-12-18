# Companion Bridge Protocol v2（第二阶段统一信封）

**目标：手机扫码 → PWA 看帧 → 审批 → 注入全链路打通。所有通道共用一套信封，不再各说各话。**

> clean-room 独立实现。分支 `muse/companion-48h`，不合并 main、不发布。
>
> **版本说明**：信封 `v:2`、二维码 `v:1`、审批签名信封 `v:1` 均不变；
> **v2.1**（2026-12-18）为增量安全修订——guest token scope 分级（§八）
> 与 PWA 私钥不可导出存储（§九），只加字段与门禁，不改既有字段语义。
> 旧客户端可继续连接，但权限按 §八降级最小权限，不再默认全权。

---

## 一、统一信封

所有 JSON 消息统一为：

```json
{ "v": 2, "type": "signal|status|frame|ack|approval|control|error",
  "kind": "…", "id": "唯一消息 id", "sessionId": "代理会话 id（审批/状态必填）",
  "ts": 1730000000000, "payload": { } }
```

- 旧字段（`type` 旧值、`kind` 镜像）保留兼容读取，新发送一律 v2。
- `sessionId`：审批请求、审批决定、状态项必须携带且原样回传，决定不得落到别的会话。

## 二、帧信封与 ack

二进制帧（本地 WS / DataChannel）：`XI` magic + version 2 + UInt16BE 头长 + JSON 头 + JPEG。

帧头统一字段：`{v:2,type:"frame",kind:"jpeg",id,sessionId,seq,windowID,width,height,ts,quality,fps}`。

经信令降级转发时拆 `frame-chunk`：`payload={seq,index,count,data:base64}`，单片 ≤ 48KB，PWA 按 seq 重组，超时丢弃。

ack 统一：`{v:2,type:"ack",kind:"frame",id,sessionId,seq,ts}`，host 用它算 RTT 调自适应质量。

## 三、审批签名信封

PWA 决定必须签名后发送，payload 为 approval 模块既有信封：

```json
{ "v":1, "alg":"HS256|EdDSA", "kid":"…", "iat":0, "exp":0, "nonce":"…",
  "payload": { "requestId":"…", "sessionId":"…", "kind":"approve|deny|modify|answer" },
  "sig":"base64url" }
```

- 签名覆盖 canonical JSON（排序键、无空白），与 `approval/src/signing.mjs` 一致。
- PWA 优先 WebCrypto Ed25519：密钥对本机生成，私钥不可导出存 IndexedDB（v2.1，§九），公钥经 redeem 的 `devicePublicKey` 注册，host 从配对状态取公钥验签。不支持 Ed25519 时 HS256 降级：密钥由配对二维码 token 派生（SHA-256(token) 原始字节，host 创建配对时已知、guest 扫码已知；guestToken 服务端只存哈希、host 不可见，不得用作派生材料），落盘带 downgrade 标注且最小暴露（§九）。kid=deviceFingerprint 前 16 位。
- host 验签 + exp + nonce 防重放，验不过拒绝执行并回 error，不静默。

## 四、mac-host 信令桥

mac-host 新增 signaling 客户端：以 host 身份加入配对房间，转发三类消息——

| 方向 | 内容 |
| --- | --- |
| guest → host | `control`（listWindows/startCapture/stopCapture/injectText）、审批决定、ack |
| host → guest | 窗口列表、状态/审批请求、帧（本地直连优先，信令 frame-chunk 降级） |
| 双向 | SDP/ICE 信令（为 WebRTC 媒体预留，host 暂以帧流实现画面） |

## 五、Mixed Content 方案

**首选：PWA 由 mac-host 同源托管。** 手机打开 `http://<Mac局域网IP>:<port>/`，页面、WS 帧流、注入全同源，无 Mixed Content，局域网直连延迟最低。

**远程：HTTPS 信令。** PWA 部署在 HTTPS 站点时，信令走 `wss://`，帧走 frame-chunk 降级或 WebRTC，不直连 mac-host HTTP。页面为 HTTPS 时禁止拼 `ws://` 局域网地址，代码必须拦截并提示改用同源入口。

## 六、验收

模拟客户端端到端（沙盒自动化）：配对 → 帧到达并 ack → 审批请求 → 签名决定 → 注入回执，全绿才算打通。TCC 授权与真手机扫码留人工清单，不假装完成。

## 七、第三阶段：approval-request 发起闭环与画面通道

**发起入口（agent → mac-host，token 鉴权）**

| 接口 | 作用 |
| --- | --- |
| `POST /api/approval-request` | 提交 `{id?,sessionId,agent,title,category,risk,action,params,ttlMs}`，202 返回注册表条目；host 立即向全部手机 sink 广播 `approval-request`（本地 WS 直达，信令桥转发房间 guest） |
| `GET /api/approval-requests` | 待审批列表 |
| `GET /api/approval-requests/<id>` | 状态 + 回执，agent 轮询终态 |
| `POST /api/approval-requests/<id>/cancel` | 撤下手机卡片（`approval-resolved`） |

- 手机（重）连接时 host 重放全部 pending 请求，离线期间提交的不丢。
- 决定门禁：验签通过后还必须命中注册表——未知 requestId、sessionId 不符、重复决定、过期，一律回 `approval-result ok:false` 带 code，不执行。
- 参数中 secret 类键名在广播前脱敏；ttl 上限 24h，主应用适配器压到 hook 租约内（≤290s）。
- 主应用适配器 `CompanionApprovalAdapter`（env 门控默认关）：`PendingPermission` 入队即 POST，轮询回执后按 requestID 精确调用 `approve/denyPermission`；modify/answer 不冒充权限决定。
- JS 侧 `approval/src/agent-bridge.mjs`：`requestApproval()` 提交并等终态，过期/取消返回 `command:null`（不得继续执行）。

**画面通道（诚实标注）**

- Swift host **未实现 WebRTC 媒体轨**（零依赖约束下无 WebRTC 库）；画面走本地 WS JPEG 帧 / 信令 frame-chunk 分片降级，SDP/ICE 转发预留。PWA 侧 WebRTC 接收代码在，host 侧媒体轨是后续项，不假装完成。
- 静帧心跳：静态窗口无新帧时每 2 秒重发末帧并标 `heartbeat:true`，手机显示「静帧心跳」而非假死。
- 自适应：编码耗时、RTT、丢帧率之外新增帧字节压力（>140KB 先降 JPEG 质量）；`stats` 回执带 `avgFrameBytes`、`estBitrateKbps`、`firstFrameLatencyMs`（startCapture 到首帧），PWA 状态胶囊如实显示。

## 八、v2.1：guest token scope 分级

旧协议 guest token 等于全控制权（看画面、审批、任意注入），审计 M8。
v2.1 起拆为三个独立 scope，host 建配对时授权、redeem 时绑定 token：

| scope | 允许 | 不允许（示例） |
| --- | --- | --- |
| `view` | 窗口列表、采集控制、帧/帧 ack、SDP/ICE、hello/快照/媒体请求；接收帧与窗口列表 | 审批决定、注入 |
| `approve` | 接收审批卡、发送签名决定（approve/deny/modify 参数） | 看画面、注入；带 `text` 的 answer/modify 还需 `inject` |
| `inject` | `injectText`/`text` 文字注入 | 看画面、审批（除非同时授权） |

**授权与下发**

- `POST /v1/pairings` body 可带 `guestScopes: ["view","approve"]`（或空格/逗号串）；非法 scope 返回 400，不建配对。响应与二维码载荷带 `guestScopes` + `guestScopesSource`（二维码里的只是给 guest UI 的副本，服务端记录为准）。
- `POST /v1/pairings/:id/redeem` 时按配对授权下发：响应带有效 `guestScopes`。guest 可带 `requestedScopes` 自我收窄（如只读平板），有效 scope = 授权 ∩ 请求，**永不放大**；非法请求 400 且不烧一次性令牌。
- `GET /v1/pairings/:id`（host token）返回有效 `guestScopes`；WS `welcome`（双向）与 `peer-joined`（给 host）带 `guestScopes`；信令转发 guest 消息时在信封顶层盖章服务端断言的 `guestScopes`（覆盖 guest 自带字段）。

**双边校验与留痕**

- **signaling**：每条转发消息按方向查表（guest 发送需持有什么、host 推送需 guest 持有什么），含 notice 包裹的嵌套 kind 与带 text 的审批决定。越权不转发、不排队，回 `{type:"error", code:"forbidden_scope", requiredScopes, grantedScopes}`，并写结构化审计记录 `{event:"scope_denied", roomId, pairingId, role, type, kind, required, granted, ts}`（不含令牌与载荷；`stats().scopeDenials` 计数，可用 `onScopeDenied` 回调收集）。未知 guest control kind 按最高门槛 `inject` 处理，防新 kind 绕表。
- **mac-host**：同一张表再验一遍，覆盖绕过信令的 DataChannel 直连。scope 来源只认服务端对象（welcome / peer-joined / 配对状态 / 最外层信封盖章），guest 载荷里的 `guestScopes` 字段一律不信。无 `view` 不发媒体 offer、不发帧/窗口；无 `approve` 不发审批卡、决定入口直接拒（不烧 nonce）；approve 无 inject 时带 text 的决定照常记录一次、文字不注入，回执 `ok:true, injected:false, code:"forbidden_scope"`。越权日志 `scope_denied action=… required=… granted=…`。
- **PWA**：redeem/welcome 同步 scope，UI 与发送双重门禁（按钮禁用、注入拦截、hello/快照/offer 只在有 `view` 时发），收到 `forbidden_scope` 提示权限不足不断连。PWA 门禁只是体验层，改前端骗不过服务端与 mac-host。

**兼容与降级（旧 token 最小权限）**

| 组合 | 结果 |
| --- | --- |
| 旧 host 建配对不带 `guestScopes` | 授权降级 `["view"]`，`guestScopesSource:"legacy-minimal"`；审批/注入被拒并留痕，host 升级并显式授权后恢复 |
| 旧 signaling（不下发 scope）+ 新 PWA/mac-host | 两端都按 `["view"]` 门禁；mac-host 可用 `--guest-scopes view,approve,inject` 显式恢复（与服务端授权取交集，启动日志明示） |
| 旧 PWA + 新 signaling/mac-host | 旧 PWA 不识 scope 字段，照常连接；越权操作被服务端/mac-host 拒并回 `forbidden_scope`（旧 UI 可能只显示通用错误） |
| 已存 guestToken 重连 | scope 以 welcome 下发为准；本地无存 scope 时先按 `view` 门禁 UI |
| 本地同源直连（LAN token） | 不是 guest token，不做 scope 门禁；其全权性质靠 LAN token 与 Origin 闸（审计 H1），勿把 LAN token 当 guest token 分发 |
| 运维临时放宽 | signaling `LEGACY_GUEST_SCOPES` 环境变量可改旧配对默认授权，属显式 opt-in；默认 `view` |

## 九、v2.1：PWA 私钥存储与 HS256 降级标注

旧协议 Ed25519 私钥 PKCS8 明文存 localStorage（审计 M9），同源 XSS 或
LAN HTTP 注入脚本即可窃走冒充审批。v2.1 起：

- **不可导出存储**：私钥以 `extractable:false` 的 CryptoKey 生成，存
  IndexedDB（`xisland-pwa-signing` 库）。同源脚本最多能请求签名，
  拿不到私钥字节带走；存储记录若发现可导出私钥（旧代码/篡改写入）
  一律拒绝使用并删除。公钥 SPKI 注册流程不变，已配对 host 验签不受影响。
- **旧明文迁移并清除**：启动即扫描 local/session Storage 的
  `edPrivatePkcs8`，导入为不可导出密钥、与登记公钥配对校验后存
  IndexedDB（session 来源只进内存，不擅自转长期存储；没勾「记住」
  的新身份同样只留内存），随后**无条件清除明文**——IndexedDB 不可用
  或非安全上下文导入不了也清，身份退为内存 + HS256 降级，绝不回退
  明文落盘。IndexedDB 已有不同身份时不覆盖，明文照清，旧配对 Ed
  验签失败会落 HS256。清除配对（btnForget）同时删 IndexedDB 身份。
- **HS256 降级最小暴露**：派生密钥是对称密钥，泄露即等同审批签名权
  （且派生无域分离，审计 M12，升级需双侧协商，本版未擅改派生）。
  安全上下文且 Ed25519 身份可用时派生密钥**只留内存不落盘**；
  非安全上下文/无 Ed 时才落签名记录，且记录带显式标注
  `{alg:"HS256", downgrade:true, derivation:"sha256(pairing-token)", warning:…}`，
  不再进配对记录（旧配对记录里的明文字段启动时搬入标注记录并重写干净）。
- **诚实边界**：不可导出防的是「窃走私钥离线冒充」，防不了同源 XSS
  在页面存活期间借用签名句柄当场签决定——CSP 与同源可信仍是前提；
  guestToken 本身仍按「记住」选择存 localStorage（24h 会话），其权限
  已被 §八 scope 收窄；Ed 身份跨配对复用（每配对轮换会打断已存
  guestToken 重连的 kid 对应关系），轮换留待后续协议版。
