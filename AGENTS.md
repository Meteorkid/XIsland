# X Island 开发速查

本文适用于仓库根目录的 macOS Swift 包。
Windows 客户端的构建和测试另见 [windows/AGENTS.md](windows/AGENTS.md)。

## 构建

- 从含有 `Package.swift` 和 `VERSION` 的目录运行命令。
- macOS 14 及以上，使用项目 README 指定的 Xcode 工具链。
- 本地调试构建用 `swift build`。
- 单独构建桥接程序用 `swift build --product DIBridge`。
- 需要可启动的应用包时查看 [源码构建说明](README_zh.md) 与 `Scripts/build.sh`。

## 测试

- 全量 Swift 回归用 `swift test`。
- 接入流程用 `swift test --filter 'IntegrationSetup|EditionHookFilesTests'`。
- 客户端事件、审批或支持范围变化时，同步更新 `docs/compatibility/client-capabilities.json`，执行 `python3 -B Scripts/check-client-capabilities.py --write` 和 `swift test --filter ClientCapabilityMatrixTests`。配置存在不能代替原生事件或决定回执。
- Hermes 与 Antigravity 用 `swift test --filter 'HermesHookTests|AntigravityHook'`。
- 会话隔离用 `swift test --filter SessionManagerMirrorIsolationTests`。
- 文档链接、Swift 安全检查与发布元数据用 `bash Scripts/run-quality-gates.sh`。
- 构建目录内的旧校验文件会影响发布预检，先核对其版本。
- 检查更新须覆盖网页超时、API 限流和官网版本滞后。仅在原清单验签通过后尝试备用包，禁止因校验失败换源。
- 发布后用 `python3 -B Scripts/verify_published_release.py` 检查官网两种语言、GitHub Latest、main 和独立 Tap，逐个下载核对，避免旧版本入口遗漏。
- 两仓 Cask 保持一致，使用默认 URL 校验和 `depends_on macos: :sonoma`，用 `brew info --cask --json=v2 meteorkid/tap/x-island` 核对最低版本并确认无弃用警告。
- 应用联调脚本依赖运行中的客户端，先看脚本对测试目录和接收端的要求。

接入页快照使用独立目录。

```bash
output="$(mktemp -d)"
X_ISLAND_RENDER_INTEGRATION_SETUP=1 \
X_ISLAND_RENDER_INTEGRATION_SETUP_DIR="$output" \
swift test --filter IntegrationSetupRenderTests
```

## 核心目录

- `Sources/DynamicIsland` 包含 macOS 应用、视图、会话模型和管理器。
- `Sources/DIBridge` 解析客户端原生事件并生成统一消息。
- `Sources/DIShared` 定义应用和桥接程序共享的消息及 socket 协议。
- `Sources/CompanionShared` 存放设备端共享协议。
- `Sources/XIslandVSCode` 是独立的扩展工程。
- `Tests/TowerIslandTests` 包含应用、桥接、配置及界面回归。
- `docs/compatibility` 保存接入指南、验证记录和能力矩阵。

## 架构边界

- 客户端发现由 `IntegrationSetupDiscovery` 负责，文件操作通过 `IntegrationSetupIO` 后台执行。
- 配置写入和移除复用 `HookConfigurationFile`，保留第三方条目及损坏的原文件。
- **同品牌多版本按实际安装路径写入和核对，测试覆盖单装和共存，不能用另一版的配置证明已接入。**
- `IntegrationSetupManager` 区分文件就绪、客户端信任和实际活动。用户在原客户端决定信任。
- 插件导出目录属于 X Island，导入后的插件属于用户。禁用时忽略迟到事件。
- WorkBuddy 验收要区分单次加载和市场加显式加载。重复上报只记一次，同文新回合或其他会话不得合并。
- `SessionManager` 根据统一消息维护会话，工具前后事件优先用原生调用标识配对。
- 合成回调可验证协议和桥接。原生验收另记客户端版本、操作和接收结果。
- 测试使用独立偏好、临时配置及私有 socket，避免更改用户会话库。
- 渲染会话视图须注入 SessionManager 和 ThemeManager。多轮比较时指定 X_ISLAND_RENDER_AUX_DIR，从独立目录读取截图。
- Muse 桌面版只接受用户主动开启的文件报告。不要将 Muse Code 的 CLI hooks、应用已安装或旧文件当作桌面端已接入。
- 带进程名的终端适配须分别验证 Stop 与 SessionEnd 在 SessionManager 中的最终状态，不能只断言桥接消息类型。
- Cursor 只接受已通过原回合去重的后继提示作为回执。同文的迟到副本不能清空草稿，过期后回车不自动复制或跳转。
- 续聊须在清除当前回合前核对原生身份。仅凭前台窗口、历史 ID、进程退出或 socket 写入成功不能判定回复已送达。
- 配置目录在首次创建前后必须有相同的作用域标识，覆盖 macOS 的 /private/tmp 与 /tmp 两种路径。
- 隔离启动要覆盖诊断文件尚不存在的首轮，并核对解析软链接后越出临时目录的路径仍被拒绝。
- 展开高度按受限内容的实测值计算，不能回读外层窗口高度。测单任务、多任务、同数量正文变化、过滤与回复框切换。
- 岛外壳只在形状内部描边。修改背景或动效后运行 `IslandShellRenderingTests`，确认深浅外观和展开过渡的外沿保持透明。
- 构建变更不得自动重置系统权限。辅助功能以当前进程的无弹窗检测为准，本地签名固定后需核对两次构建的 designated requirement，并验证分发流程不隐式使用本机开发证书。
- 正式包按 Config/ReleaseSigningCertificate.json 固定证书，发布前和下载后同时核对三个可执行文件的证书与跨账户执行权限，禁止静默降级为临时签名。私有工作树打包须显式设置 CLI 库为 0644，不继承源码的 0600。
- 接入验收按任务活动和 MCP 握手分别取证。两种到达顺序、撤销后重连与旧记录恢复都要测，连接器握手不能代替任务上报。
