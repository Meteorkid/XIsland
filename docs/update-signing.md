# 更新签名密钥

X Island 2.3.4 起，应用内更新不再依赖 Developer ID Team ID，而是验证独立的 Ed25519 更新清单签名。

## 应用内更新（3.0.1 起）

- 点菜单栏的「检查更新」，或打开「设置 → 关于」。看到「更新至 … 并重启」后点一次，程序会下载、验签、保存历史并在替换后请求重启。后台定时检查不会自动安装。未提交的快捷回复草稿仅在内存中，请先处理草稿。
- 先读取 GitHub 最新正式版的跳转地址。已是同版时不会继续请求 API。有新版本时读取对应发布记录，API 限流仍可使用已核对的正式标签。网页入口不可用时，独立查询发布 API。
- 两个入口均没有有效结果时，从官网固定下载入口读取重定向中的 X Island 版本。不会保存临时下载链接。官网提供 DMG，签名清单和签名文件仍由 GitHub 提供。若它们也无法取得，界面会提示稍后重试。
- GitHub 的安装包下载发生可重试网络错误时，已通过原清单验签的安装流程会再从官网下载一次。备用包也须与指定版本、文件名、SHA-256 和代码签名检查匹配。签名或摘要不符时停止，不自动换源重试。
- 如果磁盘上的副本已被手动更新，请重新打开「应用程序」里的 X Island。若从只读磁盘映像运行，请先复制到可写的应用目录再使用更新功能。

开发验证使用独立的构建位置，避免对日常安装执行替换。

    swift test --scratch-path "$(mktemp -d)" --filter 'UpdateManager|AppUpdater|AppUpdateTermination|PreferencesView|AppDiagnosticsSnapshot'

## 文件位置

- 公钥：`Config/UpdateSigningPublicKey.txt`，随源码提交，构建时写入 App 的 `XIslandUpdatePublicKey`。
- Key ID：`Config/UpdateSigningKeyID.txt`，构建时写入 `XIslandUpdateKeyID`。
- 私钥：默认在 `~/.xisland/update-signing/xisland-update-2026-11.private.key`，权限 `0600`，**不进入仓库、不上传 CI**。

## 发布流程

1. 构建并打包 DMG。
2. 运行 `bash Scripts/sign-update.sh <version> <dmg>`。
3. 同时上传 DMG、`XIsland-<version>.manifest.json`、`XIsland-<version>.manifest.sig`。
4. 运行 `bash Scripts/preflight-release.sh --require-dmg`，确认清单字段、DMG SHA256 和 Ed25519 签名一致。

## 发布后的分发校验

稳定版在 GitHub 发布时，[Published release checks](https://github.com/Meteorkid/XIsland/actions/workflows/published-release.yml) 在 macOS 上自动运行。它只读检查，不自动改官网、Tap 或信任设置。也能在 Actions 中选择 main，手动指定当前版本重跑。首次配置这一工作流前已发布的版本需要手动触发一次。

1. 用正式发布分支合入 main。确认发行代码、`VERSION`、`Casks/x-island.rb` 以及发布说明同步，保留原 tag。
2. 在 [独立 Tap](https://github.com/Meteorkid/homebrew-tap/blob/main/Casks/x-island.rb) 同步版本、DMG 地址及 SHA-256。不要从 Cask 自动执行外部 Ruby 代码来取版本。
3. 官网通过现有产品更新功能检查并同步已核验的 X Island 安装包。只改 X Island 的下载目录，保留其他产品的版本和旧安装包。
4. 校验器要求 GitHub Latest 为目标稳定版。先用仓库公钥验证 Ed25519 清单，再从正式附件、主仓库 Cask、独立 Tap、中文与英文官网分别下载完整文件。五份必须与签名清单和发行记录的字节数、哈希一致，并具备 DMG 尾部标记。正式包另做只读挂载、应用身份、包内版本、更新公钥和代码签名检查。官网检查直接读取下载按钮与真实重定向，不把更新日志中的版本号当作下载证明。

本地复核需 macOS、Python 3.9+ 和 Swift 工具链。校验器默认使用当前检出的 `VERSION`。匿名 GitHub API 额度不足时可使用已登录的 `gh`。下载不依赖商店管理员凭据。

```bash
python3 -B Scripts/test-verify-published-release.py
python3 -B Scripts/verify_published_release.py
```

如需留下五份已核验副本，附加 `--save-dir "$(mktemp -d)"`。线上任务不保存安装包或临时下载链接。若官网尚未同步或 CDN 仍返回旧版本，检查会失败，修正后再运行。输出里的 `main` 和 `homebrew` 分别对应两个仓库的 Cask。发布机另用干净缓存执行 `brew fetch --cask meteorkid/tap/x-island` 检验 Homebrew 本身的解析与下载。

## 备份与轮换

私钥丢失后无法继续签出旧版本可验证的更新。备份私钥时应使用加密介质，不要复制到仓库或云端明文目录。

轮换密钥的步骤：

1. 生成新密钥对，更新 `Config/UpdateSigningPublicKey.txt` 和 `Config/UpdateSigningKeyID.txt`。
2. 发布一个包含新公钥的版本；该版本仍需手动安装一次。
3. 从该版本起，旧私钥不能再签出可被新版本接受的清单。

公钥可以公开；私钥只用于发布机签名。
