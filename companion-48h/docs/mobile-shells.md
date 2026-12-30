# 手机原生壳：Android / iOS

> 同一份 `pwa/` 代码，两个原生壳。壳只补网页拿不到的能力，界面、协议、审批逻辑一行都不复制。
> 2026-12-29 更新。Android API 35、iOS 27.2 的 iPhone 和 iPad 模拟器已完成回环测试。参见[验收结果](mobile-validation-2026-12-29.md)、[真机清单](real-device-checklist.md)和[复跑说明](../tests-lab/browser/README.md)。

## 手机怎么用

Android 测试包见[安装与试用](android-testing-2026-12-30.md)。未配对时点「体验演示」，无需授予相机、麦克风或通知权限。点击「设置」后展开「设备与显示诊断」，可看到可用宽高、系统字体比例和安全区。

1. **先选分享范围。** 默认点选 Mac 窗口。要查看整屏，在 [Mac Host](../mac-host/README.md) 启动时加 `--share-display ask`，在 Mac 弹窗里选一块屏幕。选“仅共享窗口”或取消，手机端均不会列出整屏选项。
2. **选择入口。** 已配置配对房间时，扫描短期配对码或粘贴配对信息。Mac Host 同源网页入口用它给出的链接，在浏览器打开。不要把链接当作房间码转发，不要把含令牌的地址放进截图或公开文档。
3. **看画面。** 从“Mac 窗口”选择一个窗口。只有整屏已被允许时才出现“查看整屏”。确认后，屏幕上的其他窗口和通知会一并显示。可点“停止整屏”，或在 Mac 菜单栏点“停止整屏共享”。手机重开不会自动接管此前的整屏。
4. **处理任务。** 用项目名、应用名或关键词搜索当前已上报任务，按状态筛选。点“查看审批”或“查看提问”，核对来源、操作、风险和期限后决定。只有主机收到且确认，界面才会从等待回执切换为已处理。普通输入会发往 Mac 当前焦点，不能据此认定已进入原聊天。
5. **全屏和外观。** 全屏工具可直接调出同一张输入卡或审批卡。触控板默认关闭，在设置中开启。只读配对不开放全屏输入工具。背景可选浅蓝、牛皮纸、薄荷、雾灰，玻璃滑杆连续可调。
6. **系统权限。** 通知状态查询期间可先配对。点“开启系统通知”才发起系统申请，被拒后点“打开通知设置”重试。麦克风、相机由设备持有人自行决定。听写只写入草稿。换设备会取消未完成的听写并清掉旧草稿。
7. **恢复或清除。** 选“记住”后重开可点连接。若配对已撤销或过期，需要在 Mac 重新生成。先检查时间和目标地址，避免把旧配对发往其他主机。清除配对会断开本机连接。旧页面被替换后，只有再次主动点连接才会切回。

## 一、为什么用「壳 + PWA」而不是重写原生界面

| 方案 | 代价 | 结论 |
| --- | --- | --- |
| 双端各写一套原生 UI | 三份界面（Web/Android/iOS）必然漂移，审批签名、帧重组要各写一遍 | ✗ |
| 壳里跑同一份 PWA | 只需维护 `pwa/`，壳薄到只剩系统能力 | ✓ 采用 |

Sharkode 的形态价值在「手机上真能用」：系统通知、语音输入、触感、后台活着。
这些能力网页确实拿不到，但界面与协议没必要重写，所以壳只做转接。

## 二、协议：一套信封，两端同构

```
页面                               壳
├─ XIslandNative.post(json)   →    Android：@JavascriptInterface
└─ webkit.messageHandlers…    →    iOS：WKScriptMessageHandler
   {v:1, method, args}                method ∈ ready/notify/enableNotifications/speak/cancelSpeech/vibrate/
                                             session/openExternal/setInsets/scan/log

页面 ← 壳：window.XIslandShellNative.{ready,speechResult,insets,fold,back,notifyTap,scanResult}
```

纯逻辑在 `pwa/shell-bridge.mjs`（平台识别、信封、语音插入、能力降级、通知去重），
`node pwa/test-shell-bridge.mjs` 覆盖。页面侧只认 `shell.available`，不散落平台分支。

## 三、两端各自怎么装 PWA

| | Android | iOS |
| --- | --- | --- |
| 资产来源 | `dist/mobile-pwa` → APK `assets/` | `dist/mobile-pwa` → bundle `mobile-pwa/` |
| 页面地址 | `https://appassets.androidplatform.net/index.html`（WebViewAssetLoader） | `http://127.0.0.1:<本次安装保存的端口>/index.html`（内置只读静态服务） |
| 为什么这么选 | 安全上下文，WebCrypto 可用，页面资源随包分发，比 `file://` 稳 | file 源不是安全上下文；回环地址支持签名，应用内不依赖 SW |
| 明文 ws | `usesCleartextTraffic` + `MIXED_CONTENT_ALWAYS_ALLOW`（局域网信令就是 ws） | ATS `NSAllowsArbitraryLoadsInWebContent` |
| 资源同源 | 与页面同源，无需额外 CORS | 与页面同源 |

`scripts/stage-pwa.sh` 负责摊平运行时文件（排除测试与截图），两端共用，APK 和 iOS 包的 18 个运行文件逐字节一致，另有构建时间戳。

## 四、能力对照（对齐 Sharkode 的功能类目）

| 类目 | Android 壳 | iOS 壳 | 说明 |
| --- | --- | --- | --- |
| 系统通知（后台审批提醒） | ✅ `NotificationChannel` + 权限检测（被拒降级） | ✅ `UNUserNotificationCenter` + 如实查授权状态 | 前台不弹，避免和页内 toast 重复；通知带 `requestId`/`sessionId` |
| 通知点击回跳定位审批 | ✅ `PendingIntent` extras + `onNewIntent` + 冷启动暂存 | ✅ `UNUserNotificationCenterDelegate` + 冷启动暂存 | 点击定位到 `.approval[data-request-id]` 并高亮 `.is-focused`；Android 模拟器实测通过，iOS 待真机 |
| 后台恢复 / 断线重连 | ✅ `onResume` 刷新能力 + 指数退避（2/4/8/15/30s，最多 5 次） | ✅ `visibilitychange` 重连 + 同款退避 | UI 胶囊与日志同步展示 `重连中（n/5，Xs后）` |
| 壳侧可观测性（日志/自检） | ✅ 设置页「设备与显示诊断」面板 + logcat `XIslandShell` | ✅ 同面板 + `os_log` | 显示型号/系统/权限/安全区 `raw*`/连接状态 + 最近 20 条事件 |
| 语音输入 | ✅ `RecognizerIntent` + 运行时麦克风授权 | ✅ `SFSpeechRecognizer`（端上优先） | 结果插到光标处，前后补空格不粘句 |
| 触觉反馈 | ✅ `Vibrator` / `VibrationEffect` | ✅ `UIImpactFeedbackGenerator` | 审批重一点（70ms），普通 35ms |
| 连接保活 | ✅ 前台服务（dataSync），live/degraded 才开 | ⚠️ 只保持屏幕常亮 | iOS 后台挂起 WebSocket，真保活要 APNs 推送，未做 |
| 硬件/手势返回 | ✅ 先问页面（关扫码浮层），页面不要就退到后台 | ⚠️ 无系统返回键 | iOS 靠页面内按钮 |
| 选文件 / 截图附件 | ✅ `onShowFileChooser` | ✅ `WKUIDelegate`（系统选择器） | |
| 站外链接 | ✅ 系统浏览器打开 | ✅ 系统浏览器打开 | 本地回环留在壳内 |
| 安全区 / 刘海 | ✅ `WindowInsets`（`systemBars`+`displayCutout`）原生让位 + `insets` 下发自检 | ⚠️ 仅编译；SwiftUI 安全区 + `reportSafeArea()` 已对齐 | Android 15 竖/横屏实测零重叠，CSS 用 `max(env(), var(--shell-inset-*))` |
| 应用内扫码 | ✅ zxing 相机页 | ✅ AVFoundation 元数据输出 | 页面拿不到 `BarcodeDetector`，只能壳里做；扫到的串走与网页相同的配对解析 |
| 后台推送 | ❌ 无服务端 | ❌ 无 APNs | 缺口：与 Sharkode 的「任务完成提醒」还差一层推送通道 |
| 灵动岛 / Live Activity | — | ❌ | 缺口：需要 ActivityKit + Widget Extension |

## 四之二、启动、外观与系统权限

- **启动**：Android 12+ 用系统启动画面（纸色底 + 应用图标，`values-v31/themes.xml`），
  紧接着压一层同色自绘遮罩（图标 + XIsland），页面 `ready` 或 `onPageFinished` 时摘掉，
  冷启动不会出现白屏。iOS 用 `UILaunchScreen` 指向 `Paper` 颜色资产，`WKWebView` 本身
  也设成纸色、`isOpaque=false`，两级都不闪白。
- **常亮**：连接（`live`/`degraded`/`connecting`）期间 Android 加 `FLAG_KEEP_SCREEN_ON`、
  iOS 置 `isIdleTimerDisabled`，断开即撤。
- **通知权限降级**：Android `sendInfo()` 实查通知权限，被拒则 `supportsNotify=false` 上报；
  后台发通知时不强弹系统权限框，避免打扰。iOS 改为异步查 `getNotificationSettings` 如实上报，
  不再硬编码 `true`。页面据此把系统通知退化成站内提示（首次提示一次，不重复弹）。
  `onResume` 与 `REQ_NOTIFY_PERM` 回调会自动刷新 `supportsNotify`。
  麦克风、相机都是「按下才申请」，不在启动时打扰。

## 五、构建与验证

```bash
# 1) 摊平 PWA 运行时资产（两端共用）
cd companion-48h && ./scripts/stage-pwa.sh

# 2) Android（AGP 8.7.2 / compileSdk 35 / minSdk 26，JDK 21）
cd companion-48h/android
JAVA_HOME=$(/usr/libexec/java_home -v 21) ./gradlew :app:assembleDebug
# 产物：app/build/outputs/apk/debug/app-debug.apk

# 3) iOS（XcodeGen 生成工程，模拟器免签名）
cd companion-48h/ios
xcodegen generate
xcodebuild -project XIslandCompanion.xcodeproj -scheme XIslandCompanion \
  -destination 'generic/platform=iOS Simulator' build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO

# 4) PWA 逻辑回归（含壳桥）
cd companion-48h/pwa && for t in test-*.mjs; do node "$t" || echo "FAIL $t"; done
```

## 六、此前各轮记录（保留历史，当前验证结果见页首）

**已验证**

- `:app:assembleDebug` BUILD SUCCESSFUL；首版 1.3MB，接 zxing 后 3.5MB；`aapt2 dump badging` 确认包名
  `dev.xisland.companion.debug`、minSdk 26、targetSdk 35；assets 18 个文件齐全。
- `xcodebuild … -destination 'generic/platform=iOS Simulator'` **BUILD SUCCEEDED**，产物 `XIslandCompanion.app`
  内含 `mobile-pwa/` folder reference。
- PWA 八套测试全绿（原七套 + `test-shell-bridge.mjs`），壳桥纯逻辑 60+ 断言。
- 真机尺寸渲染实测（CDP `Emulation.setDeviceMetricsOverride`，mobile=true、DPR2）：390×844 横向溢出 0，
  麦克风按钮 50×50 可见，输入区高 68；320/430 也无横向溢出。
- **Android 模拟器（Pixel 7 / API 35 / arm64）装机实测**：APK 安装启动，首屏为纸色启动画面
  （图标 + XIsland），随后进入页面；点「体验演示」进演示模式，进度条、窗口卡、审批角标都正常渲染。
  证据图：`docs/screenshots/android-splash.png`、`docs/screenshots/android-demo.png`。
- **壳桥握手实测**（adb 转发 WebView 调试口，CDP 读页面状态）：`data-shell=android`、
  `data-shell-version=1`、`html.in-shell`、`window.XIslandNative` 与 `window.XIslandShellNative` 都在，
  UA 含 `XIslandCompanion/1.0`。
- **通知权限降级实测**：系统通知被拒时 `supportsNotify=false` 上报到页面，页面弹出
  「系统通知没开，审批提醒只在本页显示」，提醒不会被静默吞掉。
- **前台保活实测**：页面报 `session=live` 后 `CompanionService` 出现在 `dumpsys activity services`，
  并带 `foregroundServiceType=dataSync`。
- **通知点击回跳与日志透传实测（Android 模拟器）**：
  - 冷启动带 `EXTRA_NOTIFY_*` Intent 时，logcat 确认 `notifyTap category=approval requestId=cold-req-1 ready=false`，
    待页面 `ready` 握手完成后补发 `js[info/notifyTap] approval #cold-req-1`。
  - 热启动带 `requestId=demo-approval` Intent 时，`onNewIntent` 触发定位，CDP 验证
    `focusedIds: ["demo-approval"]`、`toast: "已定位到待审批"`、`#installHint` 显示
    `原生 App · android v1（通知关 · 语音 · 扫码 · 保活）`。
  - 证据图：`docs/screenshots/android-notify-tap.png`（可见审批卡片蓝色 `.is-focused` 高亮框）。
- **Android 15（API 35）安全区双保险实测**：
  - 原生 `root` 通过 `ViewCompat.setOnApplyWindowInsetsListener` 应用 `systemBars | displayCutout` 纸色 padding；
    同时下发 `top/right/bottom/left: 0`、`appliedByNative: true` 与 `rawTop/rawBottom`（dp），避免 CSS 双倍留白。
  - CSS 全部 `env(safe-area-inset-*)` 升级为 `max(env(safe-area-inset-*), var(--shell-inset-*, 0px))`。
  - 竖屏实测 `rawTop=52dp / rawBottom=24dp`、横屏实测 `rawTop=28dp / rawBottom=24dp`，顶部状态栏与底部手势条均零重叠。
  - 证据图：`docs/screenshots/android-insets-portrait.png`、`docs/screenshots/android-insets-landscape.png`。
- **壳自检面板与真实信令配对闭环实测（Android 模拟器，无 ANR 弹窗）**：
  - 缓存 `hasCamera`/`hasSpeechService`（避免每次 `onResume` 调 `PackageManager` IPC）并对 `sendInsets` 去重后，
    冷启动降至 **1519ms**，`insets` 事件不再刷屏占满 20 条环缓冲。
  - 本机临时启动 `signaling/server.mjs`（端口 `48700`）并通过 `adb reverse tcp:48700 tcp:48700` 暴露给模拟器；
    `POST /v1/pairings` 创建真实一次性配对→ `XIslandShellNative.scanResult` 注入 →
    App 自动兑换令牌并建立 WebSocket 入房（顶部胶囊「Mac 在房间里，协商中…」、进度条「配对 ✓ / 信令 ✓ / 协商中…」）→
    宿主机推送真实 `approval-request`（`real-sig-ap-1`），App 实时收到并渲染、角标显示 `1`、toast 提示「有新的待审批」。
  - 干净无弹窗证据图：
    - `docs/screenshots/android-pairing-live.png`（真实信令入房协商 + 收到审批角标）
    - `docs/screenshots/android-shell-diag.png`（展开的「壳自检与日志」面板，无 ANR 弹窗）
    - `docs/screenshots/android-insets-portrait.png`（竖屏安全区零重叠）
  - **第四轮收尾与实测结果（全部干净无弹窗）**：
    - `#notifyState` 改为按 `shell.info.supports.notify` 显示真实原生状态（「系统通知未开启，可在系统设置打开」/「系统通知已开启」）。
    - `ws.onopen`、`failConnect`、`disconnect` 时实时调用 `renderShellDiag()`（实测未打开面板前已自动更新为 `连接状态：connecting · 信令 已连 · 重试 0/5`）。
    - 返回键 `shellBack()` 新增优先级：先关扫码浮层，再收起已展开的 `#shellDiag`，最后才退到后台（模拟器 `KEYCODE_BACK` 实测 `open=false`）。
    - 系统大字号 `font_scale 1.3` 实测：`scrollWidth=412 / innerWidth=412`，横向溢出 **0**。
    - 前后台切换：`KEYCODE_HOME` 切后台 2s 再 `am start` 回前台，Activity 正常恢复 `topResumedActivity`。
    - 独立横屏证据图：`docs/screenshots/android-insets-landscape.png`（实测 `top 28 / right 0 / bottom 24 / left 52 dp（原生让位）`，顶部/左侧挖孔/底部手势条零重叠）。
    - 竖屏自检证据图：`docs/screenshots/android-shell-diag.png`（可见原生 `#notifyState` 文案与 `52/24 → 28/24 → 52/24` insets 变化记录）。

**未验证（需要真机/真网）**

- 旧轮 iOS 模拟器未运行：本机 CoreSimulator 1174.21 落后于 Xcode 27.3 要求的 1215.3，
  旧轮只能确认编译通过。第八轮已有 iPhone 和 iPad 模拟器结果，真机仍待验。

- 真实手机（非模拟器）首启；模拟器里 WebCrypto 与 Service Worker 都正常，但真机 ROM 仍要复验。
- 通知真正弹到通知栏：本轮没点系统授权弹窗（按项目红线不代点），权限为拒绝状态，
  所以只验到「拒绝时降级」这一条路径；允许后的送达需人工在真机上点一次。
- iOS 真机麦克风/语音识别授权链路（模拟器无音频输入）。
- 锁屏后的通知到达时机、后台 WebSocket 是否被系统挂起。
- 局域网跨网段 / NAT 场景（与 Web 端同一批未验证项）。

**诚实局限**

- iOS 没有前台服务，锁屏久了连接会断，这是平台事实，不靠后台音频之类的取巧绕过。
- **扫码闭环**：Android 走 zxing 相机页，iOS 走 `AVCaptureMetadataOutput`；但两端都没在真机验证过
  「扫 Mac 屏幕上的配对码 → 直接连上」的完整闭环。
- **真实通知送达与点击**：本轮在 Android 模拟器验了 Intent 注入冷/热回跳到具体审批卡片的路径；
  真机授权后由 `NotificationManager` / `UNUserNotificationCenter` 真正弹出并手点仍待人工验证。
