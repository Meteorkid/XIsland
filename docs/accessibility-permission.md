# 辅助功能权限

X Island 使用 macOS 的「辅助功能」定位部分终端标签页和会话窗口。原生会话链接、[快捷回复](compatibility/quick-reply.md)、复制草稿和任务上报无需这项权限。

## 什么时候需要操作

打开 X Island 的「设置 → 权限」，核对页面显示的应用路径。

- **已允许**。可以直接使用。应用启动、升级或重新构建时都不会主动重置授权。
- **未允许**。如果用不到窗口定位，可以保持现状。需要时点「打开并浮起图标」，在「系统设置 → 隐私与安全性 → 辅助功能」中添加并开启当前应用。
- **此前已允许，当前未授权**。只有 X Island 曾经检测到允许、现在又检测到不可用时，权限页才会显示这条提示。切回应用或点击「刷新」，恢复后提示会消失。

X Island 在启动时静默查询当前进程的权限。旧版的更新标记不会触发清理或弹窗。只有你实际使用需要权限的定位功能时，才可能看到对应的失败提示。「自动化」由 macOS 按目标应用单独管理。

## 系统里已勾选，定位仍然失败

1. 核对「权限」页显示的路径，避免选中下载目录或旧的构建副本。勾选后切回 X Island，等待一两秒再确认。
2. 若状态仍然不符，点「重启应用」后复查。状态为「已允许」时，请检查目标会话是否存在、客户端是否支持精确定位。
3. 若系统返回未授权且先前确实授予过，可以在确认旧条目失效后选择「重置授权」。需要再次确认，且操作前会重新检查权限。它只会清除 X Island 的辅助功能记录，完成后需要你在系统设置中重新允许。日常更新无需这一步。

## 从旧版本升级

2.5.1 首次使用 X Island 独立的固定自签名证书，未经过 Apple 公证。由旧临时签名或其他开发签名切换过来时，系统可能要求首次确认辅助功能或钥匙串访问。请核对应用路径和来源，只在系统提示中操作。产品激活和各客户端的原生信任分别管理。正常升级无需删除历史或重装所有接入配置。

## 开发者如何保持本机签名一致

macOS 根据[代码签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)识别应用。临时签名的标识可能随代码变化。改用固定身份时，系统仍可能要求首次确认。应用不会代替用户批准，也不会自动清除其他应用的权限。

本地运行 `Scripts/build.sh` 时，可以把钥匙串中已有代码签名证书的 SHA-1 指纹单独存为 `~/.xisland/local-signing-identity` 的一行。旧版的 `~/.xisland/signing-identity` 仍可读取，新文件优先。该文件只存公开标识，私钥留在钥匙串。固定项无效或签名失败时构建会报错。未配置时保留临时签名的默认行为。

- 本机调试构建优先使用显式传入的 `CODESIGN_IDENTITY`。CI 和 DMG 构建不会自动使用本机固定项。分发构建不会安装桥接工具或修改 PATH。
- `X_ISLAND_BUILD_DMG=1` 和 `Scripts/package-dmg.sh` 只接受 [Config/ReleaseSigningCertificate.json](../Config/ReleaseSigningCertificate.json) 指定的发行证书。仓库只保存公开指纹，私钥由发行者在钥匙串中保管。缺失或不匹配时构建停止，不能退回临时签名。
- 在 macOS 上运行 `python3 -B Scripts/release_signing.py verify ".build/X Island.app"`，核对主程序与两项工具。运行 `bash Scripts/preflight-release.sh --require-dmg` 验证安装包。遇到证书不匹配时先检查钥匙串中的原身份和缓存包，请勿自动生成替代证书。
- 用 `bash Scripts/test-signing-identity.sh` 检查身份选择。连续构建两次，用 `codesign --verify --deep --strict` 验签，再用 `codesign -d -r-` 比较指定要求。代码变化时二进制摘要允许不同。
- 用 `swift test --filter AccessibilityGrantTests` 检查首次未授权、旧更新标记、撤销和恢复。测试使用隔离偏好，无需撤销本机真实权限。
