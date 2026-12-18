# XIslandMacHost — companion-48h Mac 捕获推流 Host

> 48 小时冲刺子任务 B 的 Mac 侧模块：把 Mac 上某个窗口的画面以 JPEG 帧流推给手机 PWA，并接受 PWA 回传的文字注入到 Mac 前台应用。
> 独立 SwiftPM 包、零第三方依赖、macOS 14+。不改动仓库根 `Package.swift`，可单独构建运行。

## 结论先行

```bash
cd companion-48h/mac-host
swift build
swift run XIslandMacHost permissions   # 先把两个权限授好
swift run XIslandMacHost --lan         # 局域网模式，打印配对 token 与冒烟页地址
```

手机与 Mac 同一 Wi-Fi，浏览器打开打印的 `http://<Mac局域网IP>:8765/?token=...` 即可冒烟验证（选窗口 → 看帧 → 发文字）。PWA 正式接入走同一端口的 WebSocket `/ws`，协议见下文。

## 功能与文件地图

| 文件 | 职责 |
| --- | --- |
| `Sources/XIslandMacHost/main.swift` | CLI 入口：`permissions` / `windows` 子命令与服务启动 |
| `Config.swift` | 参数解析、token 策略、wire 协议 DTO |
| `Permissions.swift` | 屏幕录制 / 辅助功能权限检查、系统弹窗、设置页跳转、引导文案 |
| `WindowCatalog.swift` | ScreenCaptureKit `SCShareableContent` 窗口枚举 |
| `CaptureEngine.swift` | `SCStream` 单窗口捕获、最新帧优先丢帧、JPEG 编码（VideoToolbox + ImageIO） |
| `AdaptiveController.swift` | 自适应帧率 / JPEG 质量 / 分辨率缩放（纯逻辑，可单测） |
| `WebSocket.swift` | RFC 6455 服务端帧编解码、握手、JPEG 二进制信封（clean-room 手写） |
| `HTTPServer.swift` | 单端口 HTTP + WebSocket 服务（Network.framework `NWListener`） |
| `HostCore.swift` | 传输 / 捕获 / 注入的胶水层，多客户端共享一条捕获流 |
| `SignalingClient.swift` | 信令桥：以 host 身份加入配对房间，转发 control / 审批决定 / ack 与窗口列表 / 状态 / frame-chunk，断线退避重连 |
| `WebRTCSupport.swift` | WebRTC 零依赖层：构建/运行双门控、ICE 服务器解析、SDP/ICE 信令形状、SDP H.264 偏好（默认构建可单测） |
| `WebRTCSession.swift` | 可选 WebRTC 媒体轨：`#if canImport(WebRTC)` 真实现（视频轨 + DataChannel），否则惰性桩；仅 `XISLAND_WEBRTC=1` 构建才链接 libwebrtc |
| `ApprovalVerifier.swift` | 审批签名信封验签：canonical JSON + HS256（CryptoKit HMAC）/ Ed25519（Curve25519），exp / nonce 防重放，配对派生密钥 |
| `TextInjector.swift` | 文字注入：粘贴模式（剪贴板 + Cmd+V）与打字模式（Unicode 按键事件） |
| `InputInjector.swift` | 按键/指针注入：虚拟键盘特殊键与快捷键组合、触控板移动/左右键/滚动映射到被捕获窗口（CGEvent，纯逻辑可单测） |
| `EmbeddedPage.swift` | 内置冒烟页（非正式 PWA，仅零构建验证 Mac 侧） |
| `Packaging/` | 打包 `.app` 用的 `Info.plist` 与 entitlements 样本 |
| `Tools/syntax_check.py` | 无 Swift 工具链时的结构自检（括号 / 字符串 / 注释平衡） |
| `Tests/` | 自适应控制器、WebSocket 编解码、协议解析单测 |

## 为什么手写 WebSocket

一个端口要同时服务普通 HTTP（健康检查、窗口列表、冒烟页）和 WebSocket 升级（PWA 帧流）。`NWProtocolWebSocket` 会占满整条连接栈、无法在同一监听端口回退 HTTP，所以帧层在 `NWConnection` 之上按 RFC 6455 手写：握手 SHA-1、客户端掩码校验、分片重组、ping/pong/close、7/16/64 位长度。零依赖也保证离线 `swift build` 可用。

## 权限（最容易卡住的一步）

两个 TCC 授权，缺一不可但互不阻塞启动：

1. **屏幕录制**（必需）：没有它 `SCShareableContent` 报错或窗口标题为空，捕获直接失败。
2. **辅助功能**（注入必需）：没有它合成的 Cmd+V / 按键事件被系统静默丢弃，所以注入前先检查并明确报错，不假装成功。

关键认知：**TCC 授权记在「责任进程」头上**。用 `swift run` 从 Terminal 启动，系统设置里要勾的是 Terminal（或 IDE）；打包成签名 `.app` 后勾的才是 XIslandMacHost 本身。授权屏幕录制后必须**重启 Host 进程**才生效。

```bash
swift run XIslandMacHost permissions
```

该命令打印两项状态、触发系统弹窗并打开对应设置页；全部授予时退出码 0，否则 2。服务启动时也会打印状态并尝试触发一次屏幕录制弹窗，但不会因缺权限退出——`GET /health` 与 WebSocket `hello` 消息都带权限状态，PWA 可以据此提示用户去 Mac 上授权，而不是无限转圈。

## 运行参数

```text
XIslandMacHost [options]        启动 HTTP + WebSocket 服务
XIslandMacHost permissions      打印权限状态，缺失时打开系统设置
XIslandMacHost windows          以 JSON 列出可捕获窗口后退出

--port <n>        TCP 端口（默认 8765）
--bind <addr>     绑定地址（默认 127.0.0.1，仅本机）
--lan             绑定 0.0.0.0，手机 PWA 同 Wi-Fi 可连
--token <value>   客户端共享密钥（非回环绑定时未提供则自动生成并打印）
--max-width <px>  捕获帧宽度上限（默认 1440）
--fps <n>         初始帧率 2...30（默认 15）
--quality <0..1>  初始 JPEG 质量（默认 0.62）
--signaling <url> 信令服务地址 ws/wss/http/https（须与 --room/--host-token 同给）
--room <id>       配对房间 id
--host-token <t>  房间 host token（不回显、不进日志）
--pairing-id <id> 配对 id；用于拉配对状态取设备 Ed25519 公钥
--pairing-token <t> 配对二维码 token；派生 HS256 审批密钥（也可用环境变量 XISLAND_PAIRING_TOKEN，避免进 argv）
--pwa-dir <path>  同源托管该目录的 PWA（/ 返回 index.html）
```

信令桥 + 同源 PWA 示例（远程走 wss 信令，局域网走同源页面）：

```bash
XISLAND_PAIRING_TOKEN=<qr-token> swift run XIslandMacHost --lan \
  --pwa-dir ../pwa \
  --signaling wss://signal.example.com --room <roomId> \
  --host-token <hostToken> --pairing-id <pairingId>
```

安全默认：只绑回环；一旦绑非回环地址就强制 token。服务是明文 HTTP（局域网冲刺取舍），**不要做端口映射到公网**；远程访问请走 Tailscale 或 TLS 反向代理。

## 协议（与 PWA 的契约）

### 鉴权

`/api/*` 与 `/ws` 需要 token，任选其一：`Authorization: Bearer <t>`、`X-Host-Token: <t>`、`?token=<t>`（浏览器 WebSocket 不能设 header，所以保留 query 方式）。`GET /` 冒烟页与 `GET /health` 不鉴权（不含敏感数据，页面仍需 token 才能连 WebSocket）。API 带 CORS 头，方便 PWA 本地开发跨源调用，token 仍是门禁。

### HTTP

| 路由 | 说明 |
| --- | --- |
| `GET /` | 内置冒烟页 |
| `GET /health` | `{ok, version, permissions:{screenRecording, accessibility}}` |
| `GET /api/windows` | `{windows:[WindowInfo]}`（需 token） |
| `GET /api/permissions` | `{permissions:{...}}`（需 token） |
| `POST /api/inject` | body `{text, submit?, mode?, pid?}`，成功 `{ok:true}`（需 token） |
| `POST /api/approval-request` 等 | 审批发起闭环（见协议文档 §七，需 token） |
| `POST /api/task-event` | v2.2 分类推送 `{category:supplement\|approval\|completion,windowID?,sessionId?,title,detail,state?}` → 202 `{ok,delivered}`（需 token） |
| `GET /api/devices` / `POST /api/devices/<pairingId>/revoke` | v2.2 设备列表/撤销，代理信令注册表（需 token + 信令桥） |

`WindowInfo`：`{id, title, appName, bundleID?, pid, x, y, width, height, isOnScreen}`，按面积从大到小排序，已过滤桌面窗口与过小窗口（<80×60pt）。

### WebSocket 控制消息（文本帧，JSON）

客户端 → 服务端：

```jsonc
{"type":"listWindows"}
{"type":"startCapture","windowID":123,"maxWidth":1280,"fps":15}  // maxWidth/fps 可选
{"type":"stopCapture"}
{"type":"setQuality","fps":10}
{"type":"injectText","text":"你好","submit":true,"mode":"paste","pid":456} // mode: paste|type，pid 可选（先激活该 App）
{"v":2,"type":"control","kind":"injectKey","payload":{"key":"escape","modifiers":[]}} // 特殊键/快捷键组合，modifiers: command|option|control|shift
{"v":2,"type":"control","kind":"pointer","payload":{"kind":"move","dx":12,"dy":-4}} // 或 {"kind":"click","button":"left|right"} / {"kind":"scroll","dx":0,"dy":30}
{"type":"ping","ts":1718000000000}
{"type":"ack","seq":42}        // 每收到一帧回 ack，服务端据此估 RTT 做自适应
{"type":"permissions"}
```

服务端 → 客户端（文本帧）：`hello`（含权限与捕获状态）、`windows`、`captureStarted`、`captureStopped`、`quality`、`injected`、`pong`、`permissions`、`stats`（首帧立即、之后每 1 秒或 30 帧：fps/actualFps/quality/scale/seq/avgFrameBytes/avgEncodeMs/estBitrateKbps 按实际投递帧率算/firstFrameLatencyMs/heartbeat）、`error`（`{code, message}`，code 如 `windowNotFound` / `captureFailed` / `injectFailed` / `badJSON`）。

多客户端共享一条捕获流：后发 `startCapture` 的客户端会切换所有人看的窗口（last writer wins）。伴侣场景是一个手机看一个窗口，这是刻意取舍。

### 统一信封 v2（bridge-protocol-v2）

新发送一律带 v2 字段 `{v:2, type, kind, id, sessionId?, ts, payload}`；本地 WebSocket 为兼容旧读者保留顶层旧字段（`type:"windows"` 等）与 `payload` 镜像，信令通道则用严格枚举 `type: signal|status|frame|ack|approval|control|error`。读取兼容旧形：`{"type":"ack","seq":42}` 与 v2 ack（seq 在顶层或 payload）都认，`{"v":2,"type":"control","kind":"startCapture","payload":{…}}` 与旧 `{"type":"startCapture",…}` 等价。

### 信令桥（SignalingClient）

以 host token 加入房间：`WS <signaling>/v1/rooms/<roomId>/ws`，`Authorization: Bearer <hostToken>`（token 不进 URL/日志）。处理 `welcome` / `peer-joined` / `peer-left`、投递 ack、服务 error；close 4001（被新连接取代）/4002（会话过期）/4003（配对取消）与升级 401/404/410 不重试，其余断线指数退避 1→30s + jitter 重连，25s WS ping 保活。

- guest → host：`control`（listWindows/startCapture/stopCapture/injectText/injectKey/pointer/setQuality/permissions/ping，及 PWA 的 hello/request-status/request-snapshot/text）、审批决定、帧 ack，转 `HostCore`。injectKey/pointer 需 inject scope（信令与 host 双查），pointer 在信令走独立速率桶 1800/min，host 侧令牌桶限流（按键 20/s、pointer 移动/滚动 30/s、点击 10/s），pointer 坐标钳制映射到被捕获窗口、无捕获拒绝。
- host → guest：窗口列表/状态/审批回执经 v2 信封转发；捕获帧拆 `frame-chunk`（`payload={seq,index,count,data:base64,…}`，单片原始 32KB、base64 后整消息 ≤48KB），最新帧优先、400ms 节流（房间服务 600 条/分钟限速），guest 不在场直接丢帧不排队。
- SDP/ICE：WebRTC 未开启（默认）时收到回 `webrtc-unsupported` notice（每连接一次），PWA 据此立刻走帧流降级；开启时见下节「WebRTC 媒体轨」。
- 出站形状与房间服务白名单对齐：帧 `frame/frame-chunk`、窗口/注入回执 `control/windows|injected`、审批 `status/approval-result`、其余状态 `status/state`、错误以 `status/notice` 承载 v2 error 信封（服务无 error type）；payload 内镜像 kind/type/sessionId，防 relay 剥顶层字段。旧版服务若以 `invalid_message/invalid_kind` 拒绝，自动切换白名单外层封装并按 id 重发被拒消息一次。
- **协议 v2.2（`CompanionFeatures.swift`）**：截图附件 `attachment-begin/chunk/complete`（inject scope，≤8MiB、32KB/片、sha256+magic 校验、落临时目录 0600、paste 粘贴图片或 path 注入路径、24h 清理）；任务关注 `follow-task/set-follow-prefs` + 分类推送 `task-event`（supplement/approval/completion、静音开关、24h 过期，approval 类需 approve scope）；设备管理 `listDevices/revokeDevice`（手机只能撤销本机，其它设备走本地 API）。口述草稿纯 PWA 侧。详见协议文档 §十。
- **guest scope（协议 v2.1，`GuestScopes.swift`）**：host 建配对授权 `view/approve/inject`，redeem 绑定 guest token；本机从 welcome/peer-joined/配对状态/信封盖章学授权（guest 载荷里的 scope 字段不信），入站 control/审批/ack/signal 与出站帧/窗口/审批卡双向查表，DataChannel 直连同样门禁。越权回 `forbidden_scope` 并日志留痕 `scope_denied …`；approve 无 inject 时带 text 的决定照记、文字不注入。授权未知（旧信令）降级 `view`，`--guest-scopes view,approve,inject` 可显式恢复/收窄（与服务端授权取交集）。本地 LAN token 直连不做 scope 门禁。

### 审批决定验签

决定必须带签名信封 `{v:1, alg, kid, iat, exp, nonce, payload:{requestId, sessionId, kind}, sig}`，签名覆盖 canonical JSON（排序键、无空白，与 `approval/src/signing.mjs` 一致，已用其生成的向量单测）。校验顺序：结构 → 外层 sessionId 与 payload.sessionId 一致 → kid/alg → exp/iat（60s skew）→ 验签 → nonce 单次使用。任一步失败回 v2 `error`（`approval_*` code）且**不执行**；未签名决定直接拒（`approval_unsigned`）。

密钥来源：

- **HS256**：`SHA-256(配对二维码 token)` 原始字节。host 创建配对时已知 token（`--pairing-token` / `XISLAND_PAIRING_TOKEN`），guest 从扫码 token 派生同一密钥。不是 guestToken。
- **Ed25519**：redeem 时注册的 `devicePublicKey`，host 从配对状态 `GET /v1/pairings/<pairingId>`（host token 鉴权）或 welcome 的 device 字段取，`kid` = device fingerprint 前 16 位（指纹已知后强制校验）。公钥接受 raw 32 字节 base64url 与 SPKI DER（44 字节固定前缀剥离，base64/base64url/PEM）；PWA 现行代码注册的是 SPKI base64url，**端到端验签仍待 Mac 验证**。
- env 静态密钥（`XISLAND_APPROVAL_HMAC_KEY` 等）仅作开发兜底，优先级低于配对派生。无任何密钥时决定回 `approval_unverifiable` 拒绝执行。

验签通过后进 `HostCore.applyApprovalDecision`：回调 `onApprovalDecision` 钩子（agent 会话路由接这里），回 `approval-result` 回执；answer/modify 带 `text` 时同时注入并回 `injected`。

### PWA 同源托管（--pwa-dir）

`GET /` 返回 `<pwa-dir>/index.html`，其余路径按静态文件服务（正确 MIME：html/css/js/json/webmanifest/svg/png/woff2 等；`index.html`/`sw.js` 给 `no-cache`，其余 `max-age=3600`；支持 HEAD）。防穿越：percent-decode 后逐段拒绝 `..`/隐藏文件/反斜杠，symlink 解析后必须仍在根目录内，单文件上限 16MB。页面与资产不鉴权（与冒烟页一致），`/api/*` 与 `/ws` 的 token 仍是门禁。这样手机打开 `http://<Mac局域网IP>:<port>/` 时页面、WS 帧流、注入全同源，无 Mixed Content。

### 帧流（二进制帧）

每帧一个 WebSocket binary 消息，自描述信封，避免元数据与像素错位、避免 base64 膨胀：

```text
byte 0-1   "XI" 魔数
byte 2     版本 = 2
byte 3-4   JSON 头长度，UInt16 大端
其后       JSON 头 {v:2, type:"frame", kind:"jpeg", id, sessionId, seq,
                    windowID, width, height, ts, quality, fps}
                    （tsMs 为 ts 的旧字段镜像；sessionId 随 startCapture 轮换）
其后       JPEG 字节
```

PWA 侧把 JPEG 切片成 `Blob` 喂 `<img>`/canvas 即可，冒烟页 `EmbeddedPage.swift` 里有可抄的最小实现（含 ack 回传）。

## 自适应策略

三级降级、缓慢恢复，带冷却防抖（`AdaptiveController`，纯逻辑有单测）：

- 编码耗时吃掉帧预算 70% 以上 → 先缩分辨率（编码成本与像素数平方相关），`scale` 1.0 → 0.4；
- 否则先降 JPEG 质量（0.85 → 0.35），再降帧率（30 → 2）；
- 客户端 ack RTT > 450ms 或丢帧率 > 25% 同样触发降级（ack 含手机解码渲染，信令 trickle 通道 350ms 属常态，不因此塌质量）；
- 单帧 > 96KB 先降质量（>144KB 步长加大），96KB = 信令最多 3 片、400ms 节流下 450 条/分钟，不撞房间 600 条/分钟限速；
- 连续舒适（编码 < 预算 30%、RTT < 120ms、丢帧 < 5%、单帧 < 上限 80%）才逐级回升，回升先恢复帧率到 15、再升质量（上限 fps 20 / quality 0.75），避免弱网后卡在低帧率。调优依据与复测脚本：`Tools/frame_bench.py`。

全链路最新帧优先：编码忙时新帧直接丢弃计数，socket 上一帧未刷完时新帧也不排队——实时画面里旧帧没有价值，排队只会累积延迟。

## 文字注入细节

- **paste（默认）**：保存当前剪贴板纯文本 → 写入待注入文本 → 合成 Cmd+V → 400ms 后恢复原文本（带代次保护，连续注入不会被旧恢复覆盖）。对中文、emoji、输入法组合最可靠。已知限制：只保存/恢复纯文本风味，原剪贴板若是图片/富文本会被清掉——冲刺版刻意明说，不做半吊子恢复。
- **type**：逐段合成 Unicode 按键事件（按 UTF-16 切片不拆代理对）。目标 App 禁粘贴时用；慢，且个别 App 会丢快速合成输入。
- `submit:true` 在注入后补一个回车；`pid` 会先激活目标 App 并等 250ms 让焦点落定。
- 缺辅助功能权限时直接返回 `injectFailed` 错误，不静默失败。

## 打包为 .app（稳定 TCC 身份）

```bash
swift build -c release
mkdir -p XIslandMacHost.app/Contents/MacOS
cp .build/release/XIslandMacHost XIslandMacHost.app/Contents/MacOS/
cp Packaging/Info.plist XIslandMacHost.app/Contents/
codesign --force --options runtime \
  --entitlements Packaging/XIslandMacHost.entitlements \
  --sign - XIslandMacHost.app   # 正式分发换 Developer ID 签名并公证
open XIslandMacHost.app --args --lan
```

注意：App Sandbox 必须关（合成按键 + 控制其他 App 与沙盒不兼容）；屏幕录制 / 辅助功能是 TCC 授权不是 entitlement。`LSUIElement` 已设为无 Dock 图标的后台 agent 形态。

## WebRTC 媒体轨（可选，默认关）

手写 WebRTC 栈（ICE/DTLS-SRTP/SCTP/RTP/拥塞控制）不现实，macOS 也没有系统级原生 `RTCPeerConnection` 框架（只有 WebKit 里的 JS 版，`WKWebView` 不支持 `getDisplayMedia`）。所以媒体轨走成熟库、双门控、默认全关：

```bash
# 构建门：只有带变量才拉取并链接 stasel/WebRTC 预编译 XCFramework
# （libwebrtc 上游源码构建、BSD-3 + WebRTC 专利授权、exact 锁定里程碑）。
# 不带变量的 swift build 零依赖、离线可用，与以前完全一致。
XISLAND_WEBRTC=1 swift build

# 运行门：链接了也不等于开启，启动同样要带变量。
XISLAND_WEBRTC=1 .build/debug/XIslandMacHost \
  --signaling wss://signal.example.com --room <roomId> \
  --host-token <hostToken> --pairing-id <pairingId>
```

- **拓扑**：host 是 offerer（它有画面）。guest 进房间 → host 发 `sdp-offer`（视频轨 sendonly + `companion` DataChannel）→ PWA answer → 双向 trickle ICE，全部走现有信令房间 `signal` 通道。PWA 先 offer 时 host 也能 answer 并接管其 DataChannel；撞车时 host 不回滚、PWA 礼貌回滚。
- **画面**：`CaptureEngine` 原始像素缓冲直喂 `RTCVideoSource`（变化帧 + 静帧心跳重推），SDP 把 H.264 提到首位走 VideoToolbox 硬编，VP8 等软件编码兜底。ICE 连通后 frame-chunk 中继暂停（不双份带宽），ICE 掉线自动恢复中继；DataChannel 已通但媒体未通时 XI 二进制帧改走 SCTP 直达（10fps 节流、无 base64）。
- **DataChannel**：承载与信令房间相同的应用消息（hello/control/审批/ack，JSON 文本）。入站走同一套路由与**同一套审批验签**，不因直连而放宽；房间生命周期消息（welcome/peer-joined/signal）不接受从 DataChannel 伪造。
- **零中转**：不内置、不默认、不代建 TURN。默认 ICE 只有一台公共 STUN（仅地址发现，媒体不经它）；`XISLAND_WEBRTC_ICE_SERVERS=none` 可只用 host candidate（同局域网直连），也可填自备 STUN/TURN（逗号分隔）。对称 NAT 等直连失败场景自动落回 frame-chunk——这就是本方案的「中转兜底」，不另设媒体中继。
- **能力上报**：`hello` 带 `webrtc:{enabled,compiledIn}`，PWA 据此决定等 host offer 还是立刻帧流降级，不再往空气里 offer。
- **打包注意**：WebRTC 是动态 XCFramework，`swift build` 产物在 `.build` 内可直接跑；打 `.app` 时必须把 `WebRTC.framework` 拷进 `Contents/Frameworks` 并签名（连同其 LICENSE），否则启动即 dyld 失败。默认构建无此问题。
- **manifest 坑**：SwiftPM/Xcode 会缓存 manifest 求值，Xcode 也不继承 shell 环境变量。切换模式请用命令行；若像是卡在旧模式，`swift package clean` 一次。`Package.resolved` 因此被 gitignore（两种模式内容本就不同）。

## 已知限制（冲刺版）

- 单窗口、单捕获流；无音频；无鼠标/键盘远程控制（只有文字注入）。
- 明文 HTTP + token，无 TLS、无配对二维码（token 靠启动日志抄录，PWA 侧可做扫码录入）。
- 窗口被关闭/最小化时流会停止并广播 `captureStopped`，不自动重连到同名窗口。
- 剪贴板恢复仅纯文本（见上）。
- 未做帧间压缩（JPEG 逐帧），带宽约 fps × 单帧大小；自适应会把质量压到可用区间。

## 验证清单（需豆包在 Mac 上构建验证）

作者沙盒无 Swift 工具链，本模块只做过结构自检（`python3 Tools/syntax_check.py`：15 个 Swift 文件括号/字符串/注释平衡）。以下必须在 Mac（Xcode 15+ / Swift 5.9+，macOS 14+）实测，逐项回报：

1. **构建**：`swift build` 与 `swift build -c release` 无错误；留意 `@testable import XIslandMacHost`（可执行目标被测试导入）在当前工具链是否通过。
2. **单测**：`swift test` 全绿（自适应、WebSocket RFC 示例向量、协议解析）。
3. **权限流**：全新状态跑 `permissions` 子命令，确认弹窗与设置页跳转正确；授权后重启，`GET /health` 两项均为 `true`；确认系统设置里勾的是实际责任进程（Terminal/IDE 或 .app）。
4. **窗口枚举**：`windows` 子命令输出含标题/App 名/尺寸；无屏幕录制权限时报错文案指向权限而非空列表。
5. **捕获推流**：`--lan` 启动，手机同 Wi-Fi 打开冒烟页，选一个窗口能看到连续帧、帧率/清晰度随网络自适应（`stats` 消息）；窗口关闭时收到 `captureStopped`。
6. **文字注入**：冒烟页发中文 + emoji 到 Mac 前台文本框（paste 与 type 两种 mode、`submit` 回车、`pid` 激活）；注入后原剪贴板纯文本被恢复；撤销辅助功能权限时收到明确 `injectFailed`。
7. **鉴权**：无 token / 错 token 访问 `/api/windows` 与 `/ws` 均 401；回环模式无 token 可用；`--lan` 未给 token 时自动生成并打印。
8. **长稳**：连续推流 10 分钟无崩溃、无明显内存增长；手机断开重连后可重新 `listWindows`/`startCapture`。
9. **打包**（若走 .app）：按上文打包签名后 TCC 授权记在 XIslandMacHost 名下，重启后仍有效。

### 第二阶段（信令桥 / v2 / PWA 托管）追加清单

10. **构建与单测**：`swift build && swift test` 全绿，重点看新增 `SignalingTests`（房间 URL、frame-chunk 重组与 ≤48KB、ack 双形、canonical JSON 与 signing.mjs 向量、配对 token 派生 HS256 向量、SPKI/raw 公钥解析、静态文件防穿越）与 `ProtocolTests` 的 v2 control 解码。留意 `URLSessionWebSocketDelegate` 签名、`HMAC.isValidAuthenticationCode`、`Curve25519.Signing` 在当前工具链的可用性。
11. **PWA 同源托管**：`--lan --pwa-dir ../pwa` 启动，手机打开 `http://<Mac局域网IP>:8765/?token=<redacted> 页面、manifest、sw.js、图标均 200 且 MIME 正确；`curl --path-as-is http://127.0.0.1:8765/../Package.swift` 与 `/%2e%2e/`、/.env 均 404；无 `--pwa-dir` 时 `/` 仍是冒烟页。
12. **信令桥联调**：起本地 signaling 服务，建配对后用 `--signaling http://127.0.0.1:8787 --room … --host-token … --pairing-id …`（`XISLAND_PAIRING_TOKEN` 注入二维码 token）启动 host，日志出现 join → welcome；guest 进房间后收到 hello，`control listWindows/startCapture` 能拿到窗口列表与 frame-chunk 帧流并重组显示，ack 回传后自适应 RTT 有反应；guest 离开后 host 不再发帧、重连后恢复；杀掉信令服务看退避重连日志，恢复后自动回房间；错 host-token 时升级 401 且不无限重试。
13. **审批验签**：guest 用 `SHA-256(二维码 token)` 派生密钥签 HS256 决定，host 回 `approval-result`；改 payload 一字、过期、重放同一 nonce、sessionId 不符、未签名决定，五种都回 `approval_*` error 且不执行（不注入）。Ed25519 路径：确认 PWA 注册的 `devicePublicKey` 实际格式（SPKI base64 还是 raw base64url），host 日志出现「device Ed25519 public key registered」，EdDSA 决定验签通过；若格式不符，把实际样本回填到 `rawEd25519PublicKey` 并补单测向量。
14. **v2 兼容**：旧冒烟页仍能选窗口看帧发文字（帧头已升 v2、旧字段镜像保留）；旧形 ack 与 v2 ack 都能驱动 RTT；信令服务未白名单 v2 时日志出现 wrapped transport 切换且功能不中断。

### 第三阶段（WebRTC 媒体轨）追加清单

15. **双门控构建**：无变量 `swift build && swift test` 全绿且不拉取任何依赖（断网可过）；`XISLAND_WEBRTC=1 swift build` 拉取 stasel/WebRTC 159.0.0 并链接成功，记录下载体积与 `.build` 增量；再切回无变量构建确认仍可过（必要时 `swift package clean` 后重试并记录）。
16. **运行门**：WebRTC 构建的二进制不带变量启动 → 日志明说 disabled、hello `webrtc.enabled=false`、PWA 立刻帧流降级；带 `XISLAND_WEBRTC=1` 启动 → 日志明说 enabled。零依赖构建带变量启动 → 日志明说需重构建，不崩溃。
17. **媒体联调**：本地 signaling + PWA（HTTPS 或 localhost 安全上下文）+ `startCapture` 后，host 日志依次出现 peer connection created → sending sdp-offer → local ICE candidate (host/srflx) → ICE connected → DataChannel open；PWA 显示实时画面（非帧流）、路径类型为 host/srflx；此时 frame-chunk 中继暂停（房间无帧片流量）。
18. **DataChannel 闭环**：PWA 经 DataChannel 发 hello/text/inject 与审批决定，host 同样执行且审批验签不放宽（改一字签名仍拒）；断开 Wi-Fi 或杀 PWA 后 ICE disconnected、frame-chunk 自动恢复；PWA 点「重试画面」触发 host ICE restart 重新连通。
19. **静帧与长稳**：静态窗口 30 秒画面不被判冻结（心跳重推）；连续推流 10 分钟 CPU/内存无异常增长，H.264 硬编是否生效以 Activity Monitor 的 VideoToolbox/GPU 占用佐证并记录实际协商 codec（PWA getStats 或 host 日志）。
