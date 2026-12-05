# PearAI 接入 X Island

更新日期 2026-12-05

适用于 macOS 上的 X Island 2.3.7 和本地运行的 **PearAI Roo fork**。观察目标固定为扩展 `PearAI.pearai-roo-cline` 3.15.3。PearAI 同时维护其他扩展，Continue fork 使用不同入口。 [PearAI 官方项目结构](https://github.com/trypear/pearai-app/blob/main/CONTRIBUTING.md)

## 配置

1. 在实际作业的编辑器窗口中核对 Roo fork 的扩展 ID、版本和状态。确认它能正常发起任务。
2. 从可信的 X Island 仓库构建或取得 **X Island Bridge** VSIX（`meteorkid.xisland-vscode`）。若已有锁定的 TypeScript 依赖，可在仓库根目录运行 `python3 Scripts/package-vscode-extension.py`，候选包默认位于 `.build/xisland-vscode-dev.vsix`。 [扩展与打包说明](../../Sources/XIslandVSCode/README.md)
3. 在目标编辑器选择 **Extensions: Install from VSIX**，安装后重新加载窗口。 [VSIX 安装说明](https://code.visualstudio.com/docs/configure/extensions/extension-marketplace#_install-from-a-vsix)
4. 在该编辑器的用户设置中把 `xisland.observePearAIExperimental` 设为 `true`。在 X Island 的「设置 → Agent 配置 → 软件接入与授权」中开启 PearAI。宿主扩展开关控制订阅，X Island 开关控制接收。

## 启用与授权

选择本地 macOS 工作区。编辑器要求工作区信任时，审阅该目录及扩展来源，再由你决定是否信任。扩展观察已激活的目标 Agent。实际任务授权、问答和回复仍通过 PearAI 的原有流程处理。

## 验证真实活动

1. 在已经激活 Roo fork 的侧栏新建任务，发送「只回复 PEARAI-XISLAND-CHECK-01，暂不使用工具」。
2. 在 X Island 中核对 PearAI 来源与同一时段的新任务、活动或回复。任务的识别依赖实际宿主 API，因此当标记不出现在任务标题时，查看新会话及可见的回复内容。
3. 如需验证失联恢复，在一次测试结束后另开一条任务，用新标记核对。心跳、扩展已安装或状态栏就绪属于各自的准备结果。接通以新任务活动到达为准。

**已有验证**包括模拟 PearAI 事件 API、编译扩展经原生桥接进入隔离 X Island，以及同任务多窗口、重载、正常退出和崩溃租约。**待实测**包括实际 PearAI 发行产物、真客户端加载与发送事件、完整交互及标签页覆盖。版本号相符时也需要本机验证。 [历史验证摘要](release-verification-2.0.0.json)

## 失败后如何重试

| 现象 | 处理与重试 |
| --- | --- |
| 扩展未开始观察 | 检查本地宿主、工作区信任、扩展 ID 和已激活的 3.15.3 Roo fork。核对实验开关和 X Island 接收开关，再重新加载窗口。 |
| 目标客户端使用 Continue fork | 先核对扩展身份。当前测试路线需要实际能运行的 Roo fork；继续使用现有 fork 时按该产品自身能力验收。 |
| 已发出任务，X Island 没有新活动 | 确认两端使用同一本机用户环境，`~/.xisland/bin/di-bridge` 可执行。检查任务是否出现在目标扩展的原生侧栏，随后用新标记重试。 |
| 界面显示观察中断 | 检查窗口是否重载或桥接是否断开。出现新的观察片段后核对当前原生任务。失联按观察租约收敛，任务是否完成仍由 PearAI 确认。 |

## 复制给 LLM

```text
请帮我验证本机 PearAI Roo fork 与 X Island 的接入。先核对目标编辑器、实际扩展 ID、版本、X Island Bridge 的可信 VSIX 和用户级桥接路径。核对我的工作区信任及 PearAI 实验观察开关，让我确认需要的安装或启用操作。使用新任务的唯一标记分别核对 PearAI 侧栏和 X Island 的活动。报告扩展身份、下一步重试方法和真实活动结果。
```
