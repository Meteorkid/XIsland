# XIsland Companion 连接异常实验室（tests-lab）

48h 冲刺子任务 E。**Clean-room**：不看、不抄任何竞品实现；
这里是一套种子化、可复现的连接损伤模拟，用来把「陪伴/远程审批通道
在弱网下必须满足什么语义」钉成可执行规格，供生产实现对照验收。

语义模型零依赖，Node ≥ 20 即可运行。唯一例外是 WebRTC 端到端用例：
它用纯 JS WebRTC 栈 **werift 0.29.4**（MIT，`devDependencies` exact 锁定，
仅实验室、不进任何生产代码；零依赖约束只绑 mac-host/signaling/pwa），
需要 Node ≥ 22 且先 `npm install`；没装时该文件 7 项 e2e 明确 skip、
5 项 SDP/ICE 结构单测照常跑。

## 快速开始

```bash
cd companion-48h/tests-lab
npm install           # 仅 WebRTC e2e 需要（werift devDependency）
npm test              # 全部测试（node:test，含端到端桥接 + WebRTC 协商）
npm run test:webrtc   # 只跑 WebRTC SDP/ICE/DTLS/SRTP 端到端
npm run stress        # 信令压测 + 状态通道压测
npm run stress:signaling -- --rooms 1000 --ice 20 --churn 5000
npm run stress:state -- --channels 20 --messages 500 --loss 0.2 --jitter 100
node scripts/stress-state.mjs --json > results/stress-state.json
```

## 设计：为什么可复现

- **种子 PRNG**（mulberry32）：丢包、抖动、重复、退避抖动全部由种子驱动，
  同一种子逐比特重放（有专门 determinism 测试断言虚拟时间与计数全同）。
- **虚拟时钟**（二叉堆事件队列）：30 秒断线在微秒级墙钟内重放，
  事件顺序只由虚拟时间决定，不受机器负载影响。
- **损伤链路** `ImpairedLink`：双向独立配置丢包率、基础延迟、抖动
  （乱序由抖动自然产生，不做假乱序）、重复率、硬断线
  （发送时与在途时断线都丢包）。

## 被测语义模型（src/）

| 文件 | 内容 |
|---|---|
| `src/sim.mjs` | 种子 PRNG、虚拟时钟、损伤链路、延迟分位数统计 |
| `src/channel.mjs` | `ReliableEndpoint` 可靠通道（序号 + 累积 ACK + **SACK** + 退避重传 + 去重 + 断线检出/重连/resume + 心跳）；`LatestStateSync` 版本化快照同步（latest-wins、离线合并）；`FallbackManager` 降级梯子 direct → relay → degraded 排队 |
| `src/signaling.mjs` | `SignalingHub` 信令面模型：房间隔离、offer/answer/ICE 转发、跨房/未知 peer 拒绝、重连重加入、空房回收 |
| `src/webrtc-sdp.mjs` | SDP/ICE 结构校验（零依赖）：JSEP 拓扑（video sendonly/recvonly + SCTP DC、BUNDLE、rtcp-mux、fingerprint/setup 互补、H264 首选与 packetization-mode=1）、RFC 8445 candidate 语法、Swift `preferringVideoCodec` 的 JS 移植 |
| `src/webrtc-sim.mjs` | werift 真实栈模拟 host/guest：协商逻辑镜像 Swift `WebRTCSession`/`SignalingClient`（host offerer、撞车不礼貌、pending candidate、hello 能力位、unsupported 通知、媒体通时暂停 frame-chunk）与 PWA（礼貌回滚、pending ICE、降级）；帧处理直接 import 真实 `pwa/bridge-v2.mjs` |

核心语义分工：**审批事件走可靠通道（恰好一次、有序、断线排队）；
会话状态走快照同步（latest-wins、离线只留最新一份）**，两者不混用。

## 测试矩阵（test/，35 项）

- `impairment.test.mjs`（11 项）：干净链路 1000 条零重传；双向丢包 10%/30%；
  0–200ms 抖动乱序；400ms×2 高延迟零误重传；延迟尖峰超 RTO 重传去重；
  20% 重复包抑制；双向并发；同种子重放；20 种子随机损伤组合；
  SACK 防重传风暴回归。
- `reconnect-fallback.test.mjs`（6 项）：5s 中途断线排队+resume 恰好一次；
  1s 通/1s 断抖动收敛；心跳检出静默断线；打洞超时→中继；
  双失败→degraded 排队→恢复刷出；直连中途死亡→re-ladder 中继不乱序。
- `state-signaling.test.mjs`（8 项）：快照防回滚、版本跳跃计数、
  100 次离线更新合并为 1；信令转发、跨房零泄漏、错误分类、
  重加入幂等、广播范围。
- `e2e-bridge.test.mjs`（1 父测试 + 9 子步）：真实起 `signaling/` 服务，
  模拟 host（建配对、进房间、发审批请求、发 frame-chunk、验 HS256 签名
  决定含重放拒绝、收 inject 回 injected 回执）与模拟 guest/PWA（redeem、
  进房间、收帧重组校验 JPEG 魔数、发 ack、发带 sessionId 的签名决定、
  发 injectText），全链路逐步断言；另钉 payload 上限（帧片 64KB / 其余
  8KB）。TCC 授权与真手机扫码仍在人工清单，不在此冒充完成。
- `webrtc-e2e.test.mjs`（12 项，5 单测 + 7 e2e）：真实 signaling 房间 +
  werift 双端真实 SDP/ICE/DTLS 1.2/SRTP/SCTP。覆盖 host-offer 主路径
  （hello 能力位 → offer/answer/双向 trickle → ICE connected → H264 RTP
  帧 seq/sessionId/PT/NAL 校验 → DataChannel XI 帧信封 + ack 回程 →
  媒体通时 frame-chunk 暂停）、ICE restart（ufrag 轮换、媒体恢复）、
  guest-offer 兜底、glare 撞车礼貌回滚、门控关（hello enabled=false →
  degraded → webrtc-unsupported 只发一次 → 70KB frame-chunk 重组 + 信令
  ack）、ICE 不可达（candidate 永不到达 → 媒体超时 degraded →
  frame-chunk 接管）、畸形信令（坏 offer/坏 candidate/抢跑 answer 不
  卡死后续协商）。**诚实边界**：host 是 werift 不是 Swift+libwebrtc，
  guest 是 werift 不是浏览器 PWA，媒体是合成 H264 NAL/JPEG 魔数字节
  不是真屏幕，ICE 只走 loopback host candidate（沙盒 UDP 全拦，实际
  选中的是 ICE-TCP pair，协议从 getStats 断言不预设）——证明的是
  信令信封 + 协商逻辑 + 传输栈互通，**不证明** libwebrtc/Safari
  互通、NAT 穿透与真机画面。零中转口径保持：`iceServers: []` 且显式
  关掉 werift 内置公共 STUN 兜底（`iceUseDefaultStunServer: false`，
  不关它会自己去连 stun.l.google.com）。实验室还抓到两个栈行为差异：
  werift 在 gathering 完成时就报 `iceConnectionState=completed`
  （checking 之前），媒体连通判定必须以 DTLS 的
  `connectionState=connected` 为准；werift ICE restart 的 ufrag/pwd
  是 base64url（含 `-`/`_`），严格 RFC 8445 ice-char 校验会误杀真实
  协商，`webrtc-sdp.mjs` 已放行并注明。

## 真实浏览器 guest（scripts/headless-chrome-guest.mjs）

werift 双端模拟证明不了浏览器引擎行为，这支脚本补上：无头 Chrome
（CDP 直驱，零 puppeteer/playwright 依赖，临时 profile、静音）打开
最小 guest 页（镜像 `pwa/app.js` 的 WebRTC 切片：礼貌回滚、pending
ICE、ontrack→静音 `<video>`、DataChannel hello、XI 帧→v2 ack），
经真实 signaling 房间与 werift host 协商，host 发**真实可解码
H.264**（RFC 6184 打包：STAP-A SPS/PPS、单 NAL、FU-A；ffmpeg 现场
生成 320×240@15，无 ffmpeg 时用 `scripts/fixtures/` 内嵌
176×144@10 循环片）。19 项检查：SDP offer sendonly / answer
recvonly 形状与配对校验、双向 trickle、零中转（无 relay
candidate）、ICE connected、DTLS connected、选中 pair 协议
（沙盒 UDP 全拦，实际选中 ICE-TCP）、ontrack、DataChannel 开 +
hello 信封、`<video>` 尺寸与 `currentTime` 推进、getStats
inbound-rtp `framesDecoded` 增长、XI 帧 ack 回程、页面零错误。

```bash
npm run test:chrome            # 本地 werift host
node scripts/headless-chrome-guest.mjs --json > results/headless-chrome-guest.json
# 对真实 Mac host（信令 + 一次性配对令牌，或已兑换 guestToken）：
node scripts/headless-chrome-guest.mjs --signal wss://<host> \
  --pairing-id <id> --token <one-time-token>
node scripts/headless-chrome-guest.mjs --signal ws://127.0.0.1:<port> \
  --room <roomId> --guest-token <guestToken> --headful
```

Chrome 自动发现：`--chrome` > `$CHROME_PATH` > Playwright 浏览器
缓存 > PATH > macOS `/Applications` 常见浏览器；Mac 上装有 Google
Chrome 即可直接跑。**诚实边界**：本地模式证明浏览器↔werift 互通
与真解码，不证明 Swift/libwebrtc host（外部模式对真 host 跑才算）
与 Safari 接收；外部模式只验媒体/DataChannel，不发签名审批。

## 压测脚本（scripts/）

- `stress-signaling.mjs`：多房间并发握手（offer/answer/ICE trickle）+
  跨房/未知 peer 拒绝 + leave/rejoin churn，输出吞吐与转发延迟分位数。
- `stress-state.mjs`：多条可靠通道并发跑在独立损伤链路上，
  逐条校验恰好一次有序，输出重传/去重/乱序计数与虚拟交付延迟分位数
  （含窗口排队时间，为突发提交口径）。

## 实测结果（2026-12-18 本机 Node v24.22.1，`results/*.json` 存档）

| 项目 | 结果 |
|---|---|
| 模拟测试 | **25/25 通过**，墙钟约 3.2s |
| 信令压测（默认） | 250 房间 / 500 peer，转发 **10,500/10,500**，约 **98,709 msg/s**；拒绝 500（跨房 250 + 未知 250），泄漏 0；2,000 次 churn 2.33ms |
| 信令压测（放大） | 1,000 房间 / 2,000 peer，转发 **42,000/42,000**，约 **398,256 msg/s**；拒绝 2,000，泄漏 0 |
| 状态通道压测（默认） | 50 通道 × 400 条，丢包 5% + 抖动 50ms：**20,000/20,000** 恰好一次有序；重传 1,108，去重 0，乱序到达 19,246；虚拟排空 1,600ms，交付延迟 p50 546ms / p95 1,115ms |
| 状态通道压测（严苛） | 20 通道 × 500 条，丢包 20% + 抖动 100ms：**10,000/10,000** 恰好一次有序；重传 3,519，虚拟排空 5,400ms |

> 吞吐为进程内模型数字，只证明语义与算法量级，**不含** socket/TLS/真实
> NAT 成本，不得当作线上容量宣称。交付延迟为虚拟时间、突发提交口径
> （含 64 窗口排队），审批类低频流量实际延迟以路径 RTT 为主。

## 实验室抓到的两个真问题（已固化为规格）

1. **无 SACK 的累积 ACK 会重传风暴**：一个包丢失，其后已缓冲的后继包
   全部超时重传。压测实测重传 21,017 次（超过 20,000 条消息本身）、
   去重 18,872 次；加 SACK 后重传 1,108、去重 0。
   生产传输必须有选择确认等价机制。
2. **断线判定不能按超时次数**：64 窗口内多个独立丢包会在同一 tick
   触发多次超时，计数判定误报断线并引发重连+全量重传风暴。
   正确语义：按「距上次 ACK 进展的时间」判定（模型默认 1,500ms）。

## 验收清单

见 [`docs/acceptance-checklist.md`](docs/acceptance-checklist.md)：
对照 Sharkode 功能类目的逐项标准、本实验室证据、仍需真机/真网验收项，
以及未覆盖类目（端到端加密、推送唤醒、多设备等）的诚实清单。

## 边界与局限

- 这是**语义模型**，不是生产传输实现；线协议、加密、鉴权不在范围内。
- NAT 只建模为「直连成功/超时/失败」的结果分布，不模拟真实打洞报文；
  真实 NAT 类型矩阵须真机验收。
- 语义模型载荷为小消息；大载荷分片只在 `e2e-bridge` 走真实信令验证
  重组正确性，背压/自适应质量未建模。
- 新增场景：在 `test/` 加用例并固定种子；改模型语义必须同步更新
  验收清单对应行。
