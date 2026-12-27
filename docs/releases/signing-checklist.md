# 正式签名与更新检查

3.0.0 延续 2.5.1 的固定自签名身份。应用尚未通过 Apple 公证。分发应用的代码签名、下载材料的更新签名与软件设备授权相互独立。这里记录仓库现行流程。

| 检查 | 材料 | 合格条件 |
| --- | --- | --- |
| 安装包身份 | [固定发行证书指纹](../../Config/ReleaseSigningCertificate.json) | XIsland、di-bridge、xisland-update-verify 的签名都匹配预期证书。旧版升级时再比较指定要求。 |
| 更新来源 | [更新签名说明](../update-signing.md) | 随包公钥和 Key ID 正确，版本与 DMG 文件名相符，清单 Ed25519 验签通过。 |
| 下载内容 | [本仓库 Cask](../../Casks/x-island.rb)、独立 Tap、发布说明和更新清单 | 完整下载并核对字节数和 SHA-256，只读挂载后检查包内版本及权限。 |
| 授权 | [软件授权说明](../software-licensing.md) | 使用正确的产品授权公钥和 HTTPS 服务地址，保留原设备授权。 |
| 首次运行 | 系统来源提示、钥匙串、辅助功能 | 首次信任由用户决定。不能承诺未经公证的下载在所有机器上免提示。 |

## 发行前

1. 用干净的独立工作目录，核对基线和发布文件清单。发行机需能使用固定代码签名身份和现有更新签名密钥。私钥不进入源码、制品或日志。
2. 配置产品授权公钥后，运行 `X_ISLAND_BUILD_DMG=1 bash Scripts/build.sh`。脚本在分发模式下跳过安装日常桥接程序和配置 PATH。独立工具先签名，再签主包。缺少固定身份时停止，不能改用临时身份。
3. 通过 `python3 -B Scripts/release_signing.py verify ".build/X Island.app"` 检查包内版本、所有组件权限和公开指纹。私有源码目录也应生成可跨账户读取的 CLI 库。
4. 同步 `VERSION`、发行说明、更新日志和 Cask 后运行 `bash Scripts/run-quality-gates.sh` 与 `bash Scripts/preflight-release.sh --require-dmg`。
5. 核对草稿包含 DMG、`.manifest.json` 与 `.manifest.sig`，重新下载，逐文件比较，再核对标签和将要发布的提交。

## 发布后

- 从公开地址重新下载。根据[发行后验证流程](../update-signing.md)分别检查 GitHub、主分支、Tap 和中英文商店入口，记录缺失或未同步的渠道。
- 本地安装前保留旧应用并验证回档。检查当前运行路径、版本、授权状态、桥接与接收端所在目录。测试副本与日常配置保持分开，隔离验收不能证明现有配置已迁移。
- 未来若采用 Developer ID 和 Apple 公证，需单独验证证书迁移、签名要求、系统权限、首次下载和更新路径。当前流程不包含这些步骤。
