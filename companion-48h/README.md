# XIsland Companion 48h

**核心超越版：Mac 窗口直连推流 + 手机 PWA 扫码查看 + 结构化审批与真实代理状态，零中转服务器。**

> clean-room 独立实现。分支 `muse/companion-48h`，未合并 main、未发布。

## 模块

| 目录 | 职责 | 验证 |
| --- | --- | --- |
| `signaling/` | 扫码配对、SDP/ICE 房间转发、状态降级排队、v2.2 附件分片/关注推送/设备注册表 | 自测 37 项 |
| `mac-host/` | ScreenCaptureKit 窗口捕获、JPEG 自适应+静帧心跳、本地 HTTP/WS、文字注入、approval-request 发起闭环 | 语法自检过，待 Mac 构建 |
| `pwa/` | 手机查看端：配对、WebRTC 接收、审批大按钮、降级状态模式、v2.2 口述草稿/截图附件/任务关注/设备管理 | 逻辑测试过 |
| `approval/` | 结构化审批、Ed25519 签名、微信桥推送、分类静音、agent-bridge 发起闭环 | 自测见验收报告 |
| `tests-lab/` | 丢包/乱序/断线/打洞失败模拟与压测 | 25/25，信令 42,000/42,000 |

## 快速演示

```bash
cd signaling && PORT=48700 node server.mjs   # 信令
cd ../pwa && python3 -m http.server 8765     # 手机端，打开 ?demo=1 看界面
cd ../approval && npm run demo               # 审批通道演示
```

Mac Host 构建见 `mac-host/README.md` 验证清单（需 macOS 工具链）。
