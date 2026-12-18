# XIsland 手机查看端（PWA）

> 单页 PWA：扫码 / 令牌配对 → WebRTC 接收画面 → 结构化审批大按钮、状态列表、文字输入。
> 画面打不通时自动降级为**状态模式**（状态 / 审批 / 文字走信令通道，帧流快照兜底显示）。
> 深色 Liquid Glass 风格，零外部依赖，clean-room 实现，只写本目录。

## 文件一览

| 文件 | 作用 |
|---|---|
| `index.html` | 单页结构：画面舞台、审批、状态、文字、配对 |
| `styles.css` | Liquid Glass 深色主题（毛玻璃、镜面高光、安全区、减动效/减透明适配） |
| `app.js` | 配对解析、扫码、WebRTC、帧流降级、审批、状态模式、演示模式 |
| `features-v22.mjs` / `features-ui.mjs` | 协议 v2.2：口述草稿/附件分片/任务关注/设备列表纯逻辑与 UI 注入 |
| `bridge-v2.mjs` | Bridge Protocol v2 纯逻辑：签名信封、frame-chunk 重组、二进制帧解析、统一 ack、Mixed Content 防护（无 DOM，Node 可测） |
| `test-bridge-v2.mjs` | 上述逻辑自测，含与 `../approval/src/signing.mjs` 的签名互验 |
| `ui-logic.mjs` | UI 纯逻辑：设置（触控板默认关）、窗口模型、手势变换、虚拟键盘、推送分类、画质档位 |
| `test-ui-logic.mjs` | 上述 UI 逻辑自测 |
| `screenshots/` | 演示模式手机尺寸截图（390×844，本地示例数据） |
| `test-signing-storage.mjs` | 私钥存储自测：不可导出 CryptoKey 存 IndexedDB、旧明文迁移清除 |
| `manifest.webmanifest` | PWA 安装信息（standalone、192/512/maskable 图标） |
| `sw.js` | 离线外壳缓存（不缓存令牌 URL 与任何业务数据） |
| `icons/` | `icon.svg` + 192 / 512 / maskable PNG |

## 快速自测

```bash
cd companion-48h/pwa
python3 -m http.server 8765
# 打开 http://127.0.0.1:8765/            → 配对页
# 打开 http://127.0.0.1:8765/?demo=1    → 演示模式（本地示例数据，不连接任何设备）
```

> 正式使用必须走 **HTTPS**（或 localhost）：WebRTC、相机扫码、Service Worker 都要求安全上下文。
> iOS Safari 不支持网页内 `BarcodeDetector` 扫码，iPhone 上用「粘贴配对链接」或系统相机扫码打开链接即可。

## 配对格式（对接 `companion-48h/signaling`）

Mac 端二维码是 signaling 约定的 JSON，查看端扫码后自动兑换：

```jsonc
// 二维码 qrText
{"v":1,"type":"x-island-pairing","pairingId":"…","token":"<一次性令牌>",
 "expiresAt":"…","redeemPath":"/v1/pairings/<id>/redeem","server":"https://<信令服务>"}
```

流程：`POST {server}{redeemPath}`，body `{token, deviceName, devicePublicKey}`
（查看端生成 Ed25519 密钥对，公钥 SPKI 以 `devicePublicKey` 登记供 host 验审批签名；Ed25519 不可用时登记 ECDH P-256 公钥、签名落 HS256）→ 拿到 `{roomId, guestToken, wsPath, host, device}`
→ 连 `WS {server→wss}{wsPath}?token={guestToken}`。本机指纹会显示在消息区，
**与 Mac 上核对一致再信任这次配对**。一次性令牌兑换后即失效；
勾选「记住配对」时只存 `guestToken`（24 小时会话）以便重连，过期（关闭码 4002）会提示重新扫码。

也接受链接形式打开（自动连接并抹掉地址栏令牌）：

```text
https://<host>/pwa/#pairingId=…&token=…&server=https://<信令服务>
```

> 兜底：填 `wss://…/ws` 形式的信令地址 + 房间号 + 令牌时，走通用
> `{type:"join",room,token,role:"viewer"}` 房间协议，方便对接其它 host 实现。

## 信令约定（房间 WebSocket）

### 查看端 → 服务器

```jsonc
{"type":"signal","kind":"sdp-answer","id":"…","payload":{"type":"answer","sdp":"…"}}
{"type":"signal","kind":"sdp-offer","id":"…","payload":{"type":"offer","sdp":"…"}}
{"type":"signal","kind":"ice-candidate","id":"…","payload":{/* RTCIceCandidateInit */}}
{"type":"status","kind":"approval-result","id":"…","payload":{"requestId":"r1","sessionId":"s1","kind":"approve","decision":"approved","envelope":{/* 签名信封，见 v2 一节 */}}}
{"type":"status","kind":"notice","id":"…","payload":{"kind":"text","text":"…"}}
{"type":"ping","id":"…"}
```

### 服务器 / host → 查看端

```jsonc
{"type":"welcome","roomId":"…","role":"guest","peerPresent":true}
{"type":"peer-joined","role":"host"}   // / peer-left
{"type":"signal","from":"host","kind":"sdp-offer","payload":{"type":"offer","sdp":"…"}}
{"type":"signal","from":"host","kind":"ice-candidate","payload":{/* … */}}
{"type":"status","from":"host","kind":"approval-request","payload":{"requestId":"r1","title":"…","risk":"high"}}
{"type":"status","from":"host","kind":"progress","payload":{"percent":42,"title":"…"}}
{"type":"status","from":"host","kind":"state","payload":{"items":[{/* 状态项 */}]}}
{"type":"ack","delivered":true}  {"type":"error","code":"peer_offline","message":"…"}
```

协商策略：**host 优先 offer**；进房间 4 秒内没收到 offer，查看端自动发起 recvonly offer
（video + audio + 名为 `companion` 的 DataChannel）。撞车时查看端是礼貌端，回滚让 host 的 offer 赢。
`peer_offline` 不当失败处理——等 host 进房间再协商；`rate_limited` 等只提示不断开。

## 应用消息（DataChannel 优先，信令 `app` 信封兜底）

DataChannel 上是同一套 JSON（`kind` 与 `type` 互为镜像）；走信令状态通道时映射为上节的 `status` 信封
（审批决定 → `approval-result`，文字/请求 → `notice`，payload 上限 8KB）。查看端发出：

| kind | 字段 | 说明 |
|---|---|---|
| `hello` | `role:"viewer"`, `caps:[…]` | 进房间 / DataChannel 打开时 |
| `request-status` | — | 请求状态列表 |
| `request-media` / `request-snapshot` | — | 重试画面 / 要一帧快照 |
| 审批决定（v2） | 签名信封，见下节 | 批准 / 拒绝 / 改参数 / 回答 |
| 注入（v2） | `control/injectText` + `sessionId`，见下节 | 文字输入 |

host 发来（查看端渲染）：

| kind | 字段 | 渲染 |
|---|---|---|
| `status` | `items:[{id,title,detail,state,updatedAt}]` | 状态列表（全量替换，`replace:false` 改增量） |
| `approval` | `requestId`（或 `id`）`,title,detail,risk:"low\|medium\|high",source,expiresAt` | 审批卡 + 批准/拒绝大按钮（高风险二次确认） |
| `approval-resolved` | `id` | 撤下对应审批卡 |
| `text` | `text` | 消息气泡 |
| `frame` | `data`（base64 或 data URL）, `mime`, `seq` | 帧流降级显示（乱序旧帧自动丢弃） |
| `hello` | `name` | 顶部状态胶囊显示 Mac 名称 |

另外，DataChannel / 本地 WS 上的**二进制消息**为 XI 头 + JPEG 帧（裸 JPEG 兼容），显示后统一 ack，见下节。
`state` 取值：`running / waiting / approval / completed / failed / idle`（常见别名自动归一）。

## Bridge Protocol v2（第二阶段）

约定全文见 `../docs/bridge-protocol-v2.md`，PWA 侧实现要点：

- **审批签名**：审批项的 `requestId`/`sessionId` 原样保留；决定发签名信封
  `{v:1,alg,kid,iat,exp,nonce,payload:{requestId,sessionId,kind,params?,text?},sig}`，
  `kind ∈ approve|deny|modify|answer`（带 `params` 的审批卡可改参数批准，带
  `answerable/prompt` 的可文字回答），`sig` 覆盖 canonical JSON（排序键、无空白，
  与 `approval/src/signing.mjs` 一致，可被其 `verifyEnvelope` 直接验），
  `kid = deviceFingerprint` 前 16 位。
  优先 Ed25519：PWA 本机生成密钥对，公钥（SPKI DER、标准 base64）经 redeem 的
  `devicePublicKey` 注册，host 从配对状态取公钥验签；私钥不可导出
  （`extractable:false` CryptoKey 存 IndexedDB，协议 v2.1），绝不发送、
  脚本也导不出来（「清除配对」一并删掉，下次配对重新生成身份；旧版
  localStorage 明文 PKCS8 启动时自动迁移进 IndexedDB 并清除明文）。
  Ed25519 不可用时 HS256 降级：密钥 = `SHA-256(UTF-8 配对二维码 token)` 原始字节
  （host 创建配对时已知 token、guest 扫码已知；token 本身不落盘，派生密钥
  是对称降级材料——安全上下文且 Ed 可用时只留内存不落盘，非安全上下文才
  带 `downgrade` 标注存签名记录）。
  **非安全上下文降级**：局域网 HTTP 无 WebCrypto `subtle` 时，HS256 派生与签名
  走 bridge-v2.mjs 内纯 JS SHA-256/HMAC（clean-room 自研零依赖，标准向量已测，
  与服务端验签互通）；redeem 前先 `probeSigningCapability()` 探测并预派生，
  探测不过不兑换、不烧一次性令牌。
  `guestToken` 不作派生材料——host 从不见 guestToken（服务端只存哈希）。
- **外层信封**：DataChannel / 本地 WS 直连发原生 `{v:2,type,kind,id,sessionId,ts,payload}`
  （审批 `type:"approval",kind:"decision",payload:<签名信封>`；注入
  `type:"control",kind:"injectText",payload:{text,sessionId}`）。
  经 signaling 房间降级时服务端只放行 `status` 且转发剥顶层字段，故包成
  `{type:"status",kind:"approval-result"|"notice",payload:{…}}`，
  `sessionId`/签名信封都在 payload 内，host 解包即得。
- **帧**：本地 WS 与 DataChannel 二进制帧按 `XI` magic + version 2 + UInt16BE 头长
  + JSON 头 + JPEG 解析（裸 JPEG 兼容旧 host）；信令降级 `frame-chunk`
  （`payload={seq,index,count,data:base64}`，兼容整帧 base64 切串与逐片 base64 两种切法）
  按 `seq`（+`sessionId`）重组，3 秒未收齐整帧丢弃，乱序旧帧丢弃。
  帧显示（img load）后统一 ack `{v:2,type:"ack",kind:"frame",id,sessionId,seq,ts}`
  （房间降级时整包进 `notice` payload）；解码失败/旧帧不 ack。
- **注入**：文字输入发 `control/injectText` 并带 `sessionId`（最近活跃会话，
  由状态/审批/hello 上报更新；审批决定永远用审批项自己的 `sessionId`）。
- **guest scope（v2.1）**：配对授权 `view/approve/inject` 以 redeem/welcome
  下发为准（旧服务端降级 `view`）；无 `approve` 审批按钮禁用、无 `inject`
  文字与带 text 的回答发不出、无 `view` 不协商画面。服务端与 mac-host
  还会再验，越权回 `forbidden_scope` 并留痕，改前端绕不过。
- **Mixed Content**：页面 HTTPS 时禁止 `ws://`/`http://` 局域网直连（loopback 除外），
  连接前拦截并提示改用 mac-host 同源入口或 `wss://` 信令；同源模式默认连
  `location.host` 的 `/ws`（协议随页面）。

自测：`node test-bridge-v2.mjs`（canonicalize 一致性、HS256/Ed25519 与 approval
互验、chunk 重组/超时、二进制帧、ack 形状、Mixed Content、guest scope 表）；
`node test-signing-storage.mjs`（不可导出私钥 IndexedDB 存取、旧明文迁移清除）；
`node test-webrtc-signaling.mjs`（真实信令房间跑 host offer / PWA answer /
双向 ICE / ice-restart 形状，含 >8KB SDP 不被状态载荷上限误杀）。

WebRTC 协商口径：host 是 offerer（视频轨 + `companion` DataChannel），
查看端等 host 的 offer、撞车时礼貌回滚；等 6 秒没等到才自己 offer
（只 recvonly 视频，无音频轨）。host `hello` 带 `webrtc.enabled=false`
或回 `webrtc-unsupported` 时立刻帧流降级，不等媒体超时。零中转：
默认只有公共 STUN 做地址发现，直连失败落回 frame-chunk，不设 TURN。

## 界面（手机优先，Liquid Glass）

- **窗口列表**：配对后自动 `listWindows`，缩略卡（应用色块 + 首字母 + 标题 +
  尺寸，在屏大窗优先）点选即 `startCapture`（带画质档位的 `maxWidth/fps`）；
  可搜索、刷新。界面不显示 windowID/pid/bundleID，编号只在协议内部用。
- **连接进度**：五段步进（配对/信令/协商/画面/路径）+ 一行详情，只报
  **路径类型与 RTT**（如「NAT 穿透 · 42ms」），不露 IP、端口或任何编号。
- **画面手势**：双指捏合以锚点缩放（1–4×）、放大后单指拖动平移（不露边）、
  双击放大/回全图、HUD 缩放按钮与百分比；未放大时单指仍滚页面。
- **虚拟键盘**：esc/tab/⌫/⏎、方向键、空格、⌘C/V/X/Z/A/S 与粘滞修饰键
  （⌘⌥⌃⇧ 点一次对下一键生效）；可切换「直接发 Mac / 填到文本框」。
  文本键走 `injectText`；特殊键发 `control/injectKey`（新 host 已实现：
  esc/tab/方向/回车/删除/快捷键组合落到被捕获窗口的 App），旧 host 回
  `unknown_control` 时界面明确提示不支持并停止再发，不刷错误。
- **虚拟触控板**：**可选开关、默认关，关着整卡不出现（不常驻）**；打开后在
  画面下方，单指移动/轻点左键/双指轻点右键/双指滚动 + 左右键按钮，
  20Hz 节流发 `control/pointer`（新 host 已实现：移动/左右键/滚动
  钳制映射到被捕获窗口内，无捕获时拒绝），旧 host 不支持时同样明确提示。
  演示模式下光标在画面上本地移动。
- **审批**：74px 大按钮、风险色条、超时倒计时条、底部导航审批角标；
  高风险二次确认不变。
- **状态模式**：横幅 + 画面降饱和 + 审批卡描边提醒，状态/审批/文字照常。
- **设置**（本机 `localStorage` 持久化）：触控板开关（默认关）、画质档位
  （流畅 10fps/960 · 均衡 15fps/1280 · 清晰 20fps/1920，`setQuality` 帧率
  立即生效、宽度下次选窗生效）、**推送分类静音**（审批/状态变化/完成/
  连接四类，静音只关震动与系统通知、内容照常显示；系统通知需用户点
  「开启系统通知」授权，服务端 Web Push 尚未接通）、震动反馈开关。
- 底部玻璃导航（画面/窗口/审批/设置）仅手机宽度显示；顶栏吸顶。

## 降级规则

| 情况 | 行为 |
|---|---|
| ICE `failed`、协商超时 16 秒、断开超 6 秒 | 进入**状态模式**：横幅明示，状态/审批/文字继续走信令，请求一帧快照显示，「重试画面」重新协商 |
| 视频时间 4 秒不前进且有帧 | 自动切**帧流显示**；恢复后自动切回（手动切换则尊重手动） |
| 信令断开 | 2 / 4 / 8 秒退避重连 3 次，之后报错停下 |
| 浏览器不支持扫码 | 明确提示改用粘贴配对链接，不假装能扫 |

## 隐私口径

- **连接进度只报阶段与路径类型**：`直连（局域网）/ NAT 穿透 / 中继 / 未知`，
  取自选中 candidate pair 的 `candidateType`；**不显示 IP、端口或 candidate 原文**，页面上也没有日志区。
- 默认 ICE 只有公共 STUN（signaling 服务不提供 TURN）；配对 JSON 带 `iceServers` 时用它。
  跨网打不通多半是缺 TURN，这时状态模式兜底。

## 已知限制

- 演示模式（`?demo=1` 或「预览界面」按钮）是本地示例数据，顶部明示「演示模式」，不冒充已连接。
- 声音默认关（自动播放策略），点「声音开」后才出声。
- 审批决定发出后 4 秒自动撤卡；host 提前发 `approval-resolved` 会立即撤下。


## 协议 v2.2 功能

- **语音口述草稿**：`SpeechRecognition` 识别进输入框草稿，审改后点发送才注入；不支持时按钮禁用并明示改打字，绝不自动发送。
- **截图附件**：选图/拍照 → 预览确认 → 分片发送（≤8MiB、32KB/片），Mac 落临时文件后粘贴图片或注入路径；需 inject 权限。
- **任务关注**：状态项点「关注」，补充/审批/完成三类事件才推送；全局/分类静音开关；关注 24 小时过期。
- **设备管理**：已配对设备脱敏列表（名称/指纹短码/scope/状态），手机只能撤销本机。

自测：`node test-features-v22.mjs`。协议全文见 `../docs/bridge-protocol-v2.md` §十。
