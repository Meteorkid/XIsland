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
| `TextInjector.swift` | 文字注入：粘贴模式（剪贴板 + Cmd+V）与打字模式（Unicode 按键事件） |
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

`WindowInfo`：`{id, title, appName, bundleID?, pid, x, y, width, height, isOnScreen}`，按面积从大到小排序，已过滤桌面窗口与过小窗口（<80×60pt）。

### WebSocket 控制消息（文本帧，JSON）

客户端 → 服务端：

```jsonc
{"type":"listWindows"}
{"type":"startCapture","windowID":123,"maxWidth":1280,"fps":15}  // maxWidth/fps 可选
{"type":"stopCapture"}
{"type":"setQuality","fps":10}
{"type":"injectText","text":"你好","submit":true,"mode":"paste","pid":456} // mode: paste|type，pid 可选（先激活该 App）
{"type":"ping","ts":1718000000000}
{"type":"ack","seq":42}        // 每收到一帧回 ack，服务端据此估 RTT 做自适应
{"type":"permissions"}
```

服务端 → 客户端（文本帧）：`hello`（含权限与捕获状态）、`windows`、`captureStarted`、`captureStopped`、`quality`、`injected`、`pong`、`permissions`、`stats`（每 30 帧：当前 fps/quality/scale/seq）、`error`（`{code, message}`，code 如 `windowNotFound` / `captureFailed` / `injectFailed` / `badJSON`）。

多客户端共享一条捕获流：后发 `startCapture` 的客户端会切换所有人看的窗口（last writer wins）。伴侣场景是一个手机看一个窗口，这是刻意取舍。

### 帧流（二进制帧）

每帧一个 WebSocket binary 消息，自描述信封，避免元数据与像素错位、避免 base64 膨胀：

```text
byte 0-1   "XI" 魔数
byte 2     版本 = 1
byte 3-4   JSON 头长度，UInt16 大端
其后       JSON 头 {windowID, seq, width, height, tsMs, quality, fps}
其后       JPEG 字节
```

PWA 侧把 JPEG 切片成 `Blob` 喂 `<img>`/canvas 即可，冒烟页 `EmbeddedPage.swift` 里有可抄的最小实现（含 ack 回传）。

## 自适应策略

三级降级、缓慢恢复，带冷却防抖（`AdaptiveController`，纯逻辑有单测）：

- 编码耗时吃掉帧预算 70% 以上 → 先缩分辨率（编码成本与像素数平方相关），`scale` 1.0 → 0.4；
- 否则先降 JPEG 质量（0.85 → 0.35），再降帧率（30 → 2）；
- 客户端 ack RTT > 350ms 或丢帧率 > 25% 同样触发降级；
- 连续舒适（编码 < 预算 30%、RTT < 120ms、丢帧 < 5%）才逐级回升，回升上限 fps 20 / quality 0.75，避免顶格抖动。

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
