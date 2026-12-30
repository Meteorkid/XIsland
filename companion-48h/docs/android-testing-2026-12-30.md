# X Island 安卓测试版 3

先在手机首页点 **体验演示**。这一步无需登录、配对或授予权限。画面、4 个窗口、3 条任务和 1 项待审批都是本地示例。演示中的发送与审批不会操作 Mac。

## 安装

1. 把 `XIsland-Companion-1.0.0-test3-20261230.apk` 传到手机，使用文件管理器打开。请确认来源和文件名。系统若询问安装来源，只为本次使用的可信来源授权。保留其他安全设置。
2. 应用名称为 XIsland，版本为 `1.0.0-debug.3`，包名为 `dev.xisland.companion.debug`。Android 最低版本声明为 8.0，模拟器验收使用 Android 15。这是供本人测试的调试包。
3. 前两个本轮测试包可直接覆盖安装。若系统提示签名冲突，请先记录报错和旧版本，保留旧应用数据。不要卸载日常使用的其他版本。
4. 核对下载文件时可用 `shasum -a 256 XIsland-Companion-1.0.0-test3-20261230.apk`。本次包为 2,885,082 字节，SHA-256 为 `c6a2aa3f49dc73134f43f940c43aca53bf3f09945e72a81e598433cef97e6f35`。

## Find X8 上优先试这几步

| 操作 | 预期 |
| --- | --- |
| 从「体验演示」进入，点「窗口」并切换两个窗口 | 当前窗口高亮随选择改变。顶部标题、状态和底部手势条不遮挡操作 |
| 在「发文字给 Mac」里输入一行草稿，竖屏转横屏，再进入全屏的「输入」 | 草稿保留，输入框、麦克风和发送按钮都能点到。手势返回优先收起输入法和工具 |
| 在全屏中打开「审批」，查看原因后点一次批准 | 高风险示例要求再次确认。演示请求约 5 分钟后过期，再进演示可重新生成 |
| 调整系统字体、显示大小，或在分屏中缩窄应用 | 观察标题是否重叠、键盘能否完整操作、草稿是否保留。测完恢复自己平时的设置 |
| 在「设置」切换底色、调节玻璃透明度，再重新打开 | 主题和透明度应保留。触控板默认关闭 |

大屏或横屏双栏时，任务与输入面板在另一栏，部分布局隐藏底部导航，可直接滚动。若出现问题，打开「设置 → 设备与显示诊断」，记录系统版本、可用宽高、字体比例、安全区及操作步骤。截图请遮住配对信息和对话内容。

## 连接 Mac

已安装的 X Island 3.0.1 没有内置这套测试配对服务。需要匹配的[独立 Mac 主机](../mac-host/README.md)和测试配对房间。未配置主机时先用演示即可。连接时用自己的短期配对码，不向他人发送二维码或令牌。整屏默认关闭，须先在 Mac 主动选屏、手机再确认。直接连接不可用时，帧分片可能经过你配置的信令服务。只在你控制的环境中使用测试窗口。

普通文字会交给 Mac 当前输入焦点。测试时请先核对焦点，避免把内容发到其他会话。结构化审批按请求和会话定位。现场扫码、实际麦克风和通知、锁屏重连与跨网传输继续按[真机清单](real-device-checklist.md)记录。

## 怎样核对不同品牌和尺寸

同一个 APK 读取应用实际获得的窗口、安全区、字体比例、系统键盘和折叠状态。应用进入分屏、横屏或外接键盘场景时会重排。测试密度是为覆盖多种逻辑宽度选取的参数。屏幕面板的物理 PPI、逻辑 DPI 和应用可用区域需要分别记录。窗口尺寸分类参考 [Android 自适应应用指南](https://developer.android.com/develop/adaptive-apps/guides/use-window-size-classes)。

| 分辨率参考 | 测试像素 | 模拟 DPI |
| --- | --- | --- |
| [OPPO Find X8](https://www.oppo.com/cn/smartphones/series-find-x/find-x8/specs/) | 1256 × 2760 | 440、480、520、560 |
| [小米 15](https://www.mi.com/global/product/xiaomi-15/specs/) | 1200 × 2670 | 480 |
| [vivo X200 Pro](https://www.vivo.com/en/products/param/x200-pro) | 1260 × 2800 | 480 |
| [荣耀 Magic7 Pro](https://www.honor.com/global/phones/honor-magic7-pro/spec/) | 1280 × 2800 | 480 |
| [一加 13](https://www.oneplus.com/global/13/specs) | 1440 × 3168 | 560 |
| [三星 Galaxy S25 和 S25 Ultra](https://www.samsung.com/uk/support/mobile-devices/what-are-the-differences-between-the-galaxy-s25-ultra-s25-plus-and-s25/) | 1080 × 2340、1440 × 3120 | 420、520 |
| [小米平板 7](https://www.mi.com/global/product/xiaomi-pad-7/specs/) | 2136 × 3200 | 350 |
| [一加 Pad 2](https://www.oneplus.com/global/oneplus-pad-2/specs) | 2120 × 3000 | 320 |
| [三星 Galaxy Tab S10 Ultra](https://news.samsung.com/ca/galaxy-tab-s10-series-is-samsungs-ai-ready-tablet) | 1848 × 2960 | 280 |

同一模拟器还覆盖小屏、类分屏窄窗口、折叠内外屏与平板。厂商名称只说明尺寸来源。真实 ColorOS、OriginOS、MagicOS、HyperOS、One UI 等系统的通知、后台保活、输入法和权限行为须各自验收。仅能运行原生鸿蒙应用的设备不在该 APK 的验收范围内。

[本次测试结果、截图与限制](mobile-validation-2026-12-29.md) · [浏览器和原生回归入口](../tests-lab/browser/README.md)
