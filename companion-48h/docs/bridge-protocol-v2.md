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

---

## 十、v2.2：口述草稿、截图附件、任务关注、设备管理

增量扩展：只加新 kind 与新字段，信封 `v:2` 与既有 kind 语义不变。
旧客户端忽略不认识的 kind 即可；旧信令不白名单新 kind 时，host 出站
自动把 v2.2 回执包进 `status/notice`（payload 镜像 kind），PWA 照常路由；
附件分片在旧信令上会被拒（`invalid_kind`），PWA 如实报错、不假装送达。

### 10.1 语音口述草稿（纯 PWA，无新协议）

- 浏览器 `SpeechRecognition`/`webkitSpeechRecognition`，`lang=zh-CN`、
  interim 结果只展示不定稿，定稿拼进输入框草稿。
- **识别文本绝不自动发送**：用户审改后点发送，才走既有
  `control/injectText`（inject scope）。
- 不支持/无麦克风权限/识别服务不可用时按钮禁用或报错并提示改打字，
  不假装能听。纯逻辑 `pwa/features-v22.mjs` 的 `DictationDraft`。

### 10.2 截图附件进会话（inject scope）

手机选图/拍照（大图先缩到 2560px JPEG）后三段发送，DataChannel/
本地 WS 直连或信令房间 `control` 信封转发：

| kind | 方向 | payload |
| --- | --- | --- |
| `attachment-begin` | guest→host | `{attachmentId,name,mime,totalBytes,count,chunkRawBytes,sha256,delivery:"paste"\|"path",caption?,sessionId?}` |
| `attachment-chunk` | guest→host | `{attachmentId,index,count,data:base64}`，原始字节 32KB/片（base64≈43.7KB） |
| `attachment-complete` / `attachment-cancel` | guest→host | `{attachmentId,count?}` |
| `attachment-result` | host→guest | `{ok,attachmentId,phase:"begin"\|"stored"\|"cancelled",delivery?,fileName?,code?,message?}` |

- 上限：单图 ≤8MiB、≤256 片、mime 限 png/jpeg/webp/gif/heic/heif；
  信令独立速率桶 900 片/分钟，载荷上限 64KB；附件消息**不排队**
  （过期分片重放无意义）。信令与 mac-host 双边校验声明大小/片数/
  mime，包装进 `status/notice` 也查 nested kind，绕不过。
- mac-host 重组（`AttachmentStore`）：并发 ≤2、120 秒超时、重复片
  幂等/冲突片中止、sha256 校验、magic bytes 与声明 mime 核对；
  落临时目录 `XIslandAttachments/`（目录 0700、文件 0600、24 小时清理），
  文件名消毒。`delivery=paste` 粘贴图片（说明文字随后粘贴）；
  `delivery=path` 把临时文件路径（+说明）注入会话文本。
  回执只带文件名，不回传 home 路径。

### 10.3 任务关注与分类推送（view scope，审批类需 approve）

| kind | 方向 | payload |
| --- | --- | --- |
| `follow-task` / `unfollow-task` | guest→host | `{windowID?,sessionId?,title?,categories?}`（window/session 至少一个） |
| `set-follow-prefs` | guest→host | `{muted?,mutedCategories?}` |
| `follow-result` | host→guest | `{ok,follows:[{key,windowID?,sessionId?,title,categories,createdAt,expiresAt}],muted,mutedCategories}` |
| `task-event`（status） | host→guest | `{category:"supplement"\|"approval"\|"completion",windowID?,sessionId?,title,detail,state?}` |

- 分类：`supplement` 补充、`approval` 审批、`completion` 完成。
  关注默认三类全订，可子集；全局静音与分类静音只抑制打扰
  （震动/弹 toast），状态列表照常更新——静音≠丢弃。
- 关注 **24 小时过期**，重复关注续期；host 侧 `FollowRegistry`
  按 sink 存，断开即清，PWA 本地存一份并在（重）连接时重发。
- 事件入口：`POST /api/task-event`（mac-host 本地 token 鉴权，
  `{category,windowID?,sessionId?,title,detail,state?}` → 202
  `{ok,delivered}`）；审批请求提交时自动发一条 approval 类事件给
  关注者（审批卡本身仍按原规则广播给 approve scope）。
- scope：关注/偏好需 `view`；`task-event` 的 approval 类需
  `approve`（含审批内容），其余类需 `view`，信令与 mac-host 双查。
  `task-event` 可经信令离线队列短暂排队（10 分钟 TTL）。

### 10.4 设备管理列表与撤销

信令是配对注册表：同 host 公钥下的配对即该 Mac 的设备组。

| 接口 | 鉴权 | 说明 |
| --- | --- | --- |
| `GET /v1/devices` | 任一同组配对的 hostToken | 脱敏列表 `{hostFingerprintShort,devices:[{pairingId,name,fingerprintShort,guestScopes,grantedGuestScopes,status,isCurrent,registeredAt,lastSeenAt,sessionExpiresAt,revokedAt}]}`，绝不含令牌/公钥 |
| `POST /v1/devices/:pairingId/revoke` | 同上 | 撤销：状态 `revoked`、guestToken 立即失效、房间以 4004 关闭；幂等；异组/不存在 404 不泄漏 |
| `POST /v1/devices/self/revoke` | guestToken | 只能撤销本机 |
| `GET /api/devices`、`POST /api/devices/:id/revoke` | mac-host 本地 token | host 代理信令接口，可撤销任意本机设备 |

- PWA 经 `control/listDevices`（view）向 host 要列表，host 用
  hostToken 拉信令后脱敏转发 `control/device-list`；手机经
  `control/revokeDevice`（inject）只能撤销本机（host 校验
  pairingId 必须等于本配对），撤销其它设备在 Mac 上做。
- WS 关闭码新增 **4004 = 设备被撤销**，PWA 提示重新扫码、不自动重连。
- 设备 `lastSeenAt` 在 guest 进房间时更新；撤销不影响同组其它配对。

### 10.5 兼容矩阵

| 组合 | 结果 |
| --- | --- |
| 旧 PWA + 新 host/信令 | 不发新 kind，行为不变；host 不主动推 v2.2 消息给未关注者 |
| 新 PWA + 旧 host | 关注/设备/附件 control 得 `unknown_control` 或无回执，UI 如实报错；口述草稿纯本地可用 |
| 新 PWA + 旧信令 | 附件/关注 kind 被拒 `invalid_kind` 并提示；host 回执自动包 notice 降级 |
| view-only guest | 可关注、看设备列表、收补充/完成推送；附件与自助撤销被拒 `forbidden_scope` 并留痕 |

---

## 十一、按键 / 指针注入（control/injectKey、control/pointer）

PWA 虚拟键盘与虚拟触控板早已发送这两个 control，旧 host 回
`unknown_control`、界面提示不支持；本节起 mac-host 真实现，wire 形状
不变（增量兼容，旧 PWA 不发、行为不变）。

| kind | 方向 | payload |
| --- | --- | --- |
| `injectKey` | guest→host | `{key, modifiers?}`：key 为 `escape`/`tab`/`backspace`/`return`/`left`/`up`/`down`/`right`/`" "`（空格）/单字符（ANSI 位置键码，字母大小写不隐含 shift）；modifiers ⊆ `command`/`option`/`control`/`shift`（含 cmd/alt/ctrl 等别名，去重） |
| `pointer` | guest→host | `{kind:"move"\|"scroll", dx, dy}` 相对位移，或 `{kind:"click", button:"left"\|"right"}`。注意 payload.kind 与信封 kind 同名，host 解码时把动作提升为内部 `pointerKind`，不被信封 kind 覆盖 |

- **scope**：两者均为 `inject`，信令与 mac-host 双查（含
  status/control、notice 包装形态，绕不过）；DataChannel 直连同样
  门禁；本地 LAN token 直连不做 scope 门禁（与 injectText 一致）。
  信令白名单/方向表同步登记，host 伪造回 `forbidden_direction`，
  两者都是 live-only、绝不离线排队重放。
- **坐标映射**：pointer 位移是触控板相对量，host 映射到被捕获窗口——
  光标在窗内时相对移动并钳制在窗框内（内缩 1pt）；光标在窗外时
  move 以窗口中心为基准、click/scroll 先 warp 到窗口中心再执行，
  绝不点进正在看的窗口之外的 App。无捕获时 pointer 回
  `no_capture` 拒绝（不盲点当前光标处）。窗口 frame/pid 在
  startCapture 时记录、输入到达时至多每 2 秒刷新一次（窗口被移动/
  缩放后跟随）。click/scroll/injectKey 先激活被捕获窗口的 App
  （injectKey 无捕获时落到前台 App，与无 pid 的 injectText 一致）。
- **执行**：CGEvent 合成（键盘 down/up 带修饰 flags、mouseMoved +
  warp、左右键 down/up、像素级双轮滚动，自然滚动方向），与文字注入
  共用同一串行队列保序。缺辅助功能权限回 `injectFailed` 明说，
  不假装成功。injectKey 成功回 `injected {ok:true, input:"injectKey"}`；
  pointer 成功不回执（20Hz 流，下一帧即反馈，回执只会刷爆信令桶）。
- **限流**：host 令牌桶分三类——按键 burst 20 / 持续 20/s、pointer
  move+scroll burst 45 / 持续 30/s（PWA 触控板 20Hz）、click burst
  10 / 持续 10/s；超限回 `rate_limited`。单事件位移钳制
  move ±2400pt、scroll ±1200pt。错误回执按类至多 2 秒一条，
  20Hz 错误流不刷屏。信令侧 pointer 走独立速率桶 1800/min
  （共享桶 600/min 会被 20Hz 触控板 30 秒耗尽并饿死审批/control）。
- **负例**：未知键/修饰键、修饰键单独作 key、shift 符号（如 `!`，
  位置随布局变，须发基础键+shift）、未知 pointer kind/button
  （含 middle）、move/scroll 缺 dx/dy 或非有限数、字段类型错误
  （整包 `bad_control`）一律拒绝且不注入；校验在限流之前，
  垃圾流量不烧令牌。
- **能力位**：host `hello.features` 新增 `inject-key`、`pointer`；
  旧 host 无此位且回 `unknown_control`，PWA 维持原有不支持提示。
