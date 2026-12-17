# Companion Bridge Protocol v2（第二阶段统一信封）

**目标：手机扫码 → PWA 看帧 → 审批 → 注入全链路打通。所有通道共用一套信封，不再各说各话。**

> clean-room 独立实现。分支 `muse/companion-48h`，不合并 main、不发布。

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
- PWA 优先 WebCrypto Ed25519：密钥对本机生成，公钥经 redeem 的 `devicePublicKey` 注册，host 从配对状态取公钥验签。不支持 Ed25519 时 HS256：密钥由配对二维码 token 派生（SHA-256(token) 原始字节，host 创建配对时已知、guest 扫码已知；guestToken 服务端只存哈希、host 不可见，不得用作派生材料）。kid=deviceFingerprint 前 16 位。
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
