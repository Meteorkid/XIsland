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
（查看端用 WebCrypto 生成 ECDH P-256 公钥登记）→ 拿到 `{roomId, guestToken, wsPath, host, device}`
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
{"type":"status","kind":"approval-result","id":"…","payload":{"requestId":"r1","decision":"approved"}}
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
| `approval-decision` | `id`, `decision:"approve"\|"deny"` | 审批决定 |
| `text` | `id`, `text` | 文字输入 |

host 发来（查看端渲染）：

| kind | 字段 | 渲染 |
|---|---|---|
| `status` | `items:[{id,title,detail,state,updatedAt}]` | 状态列表（全量替换，`replace:false` 改增量） |
| `approval` | `requestId`（或 `id`）`,title,detail,risk:"low\|medium\|high",source,expiresAt` | 审批卡 + 批准/拒绝大按钮（高风险二次确认） |
| `approval-resolved` | `id` | 撤下对应审批卡 |
| `text` | `text` | 消息气泡 |
| `frame` | `data`（base64 或 data URL）, `mime`, `seq` | 帧流降级显示（乱序旧帧自动丢弃） |
| `hello` | `name` | 顶部状态胶囊显示 Mac 名称 |

另外，DataChannel 上的**二进制消息**约定为一张 JPEG 帧，直接进帧流显示。
`state` 取值：`running / waiting / approval / completed / failed / idle`（常见别名自动归一）。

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
