# XIsland Companion 48h

手机、折叠屏和平板共用一套查看、输入和审批界面。Mac Host 默认只共享单个窗口，整屏需要 Mac 端显式选定屏幕并经手机再次确认。

> **3.1.0 起已内建到桌面设置与正式发行包**：打开 **X Island → 设置 → 关于 → 手机查看端（扫码连接）** 即可启停并生成一次性二维码（默认关闭，需本机 Node.js 18+）。安装包已内置 `Contents/Helpers/XIslandMacHost.app` 与纯净 `Contents/Resources/companion-48h/{signaling,pwa}`。Android / iOS 原生壳仍需按各自文档单独构建；真机扫码、WebKit、麦克风与推送需单独验收。

[安卓安装与 Find X8 试用](docs/android-testing-2026-12-30.md) · [使用与构建](docs/mobile-shells.md) · [适配矩阵](docs/mobile-devices.md) · [本轮验收与截图](docs/mobile-validation-2026-12-29.md) · [真机清单](docs/real-device-checklist.md)

## 模块

| 目录 | 职责 | 验证 |
| --- | --- | --- |
| `signaling/` | 扫码配对、SDP/ICE 房间转发、状态降级排队、v2.2 附件分片/关注推送/设备注册表 | 自测 40 项 |
| `mac-host/` | ScreenCaptureKit 窗口捕获、JPEG 自适应+静帧心跳、本地 HTTP/WS、文字注入、approval-request 发起闭环 | Release 构建并内嵌主包 |
| `pwa/` | 手机查看端：4 页独立导航、Liquid Glass 规范、配对、WebRTC 接收、审批大按钮、v2.2 口述草稿/截图附件/任务关注/设备管理 | 8 个脚本 + 220 项浏览器审计通过 |
| `approval/` | 结构化审批、Ed25519 签名、微信桥推送、分类静音、agent-bridge 发起闭环 | 30 个测试通过 |
| `tests-lab/` | 丢包/乱序/断线/打洞失败模拟与压测 | 57 个测试通过 |
| `android/` | 安卓原生壳：WebView 装同一份 PWA，补通知/回跳/语音/触觉/保活/扫码/日志/安全区与深浅色系统栏同步 | Debug APK 构建通过，实机待验 |
| `ios/` | iOS 原生壳：WKWebView + 内置 localhost 静态服务，补通知/语音/触感/扫码/日志/安全区与深浅色主题同步 | 模拟器构建通过，真机待验 |
| `scripts/stage-pwa.sh` | 摊平 PWA 运行时资产（两端共用，排除测试与截图） | 19 个运行时文件 |

## 快速演示

```bash
cd signaling && PORT=48700 node server.mjs   # 信令
cd ../pwa && python3 -m http.server 8765 --bind 127.0.0.1     # 手机端，打开 ?demo=1 看界面
cd ../approval && npm run demo               # 审批通道演示
```

上述服务需分别运行。仅体验界面时，在本目录运行 `python3 -m http.server 8765 --bind 127.0.0.1 -d pwa`，访问 [演示页](http://127.0.0.1:8765/?demo=1)。演示不会连接 Mac。Mac 主机构建和整屏选项见 [Mac Host 使用说明](mac-host/README.md)，原生壳说明见 [`docs/mobile-shells.md`](docs/mobile-shells.md)。
