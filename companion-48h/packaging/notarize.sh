#!/bin/bash
# notarize.sh — Developer ID 签名（由内向外）+ notarytool 公证 + staple + Gatekeeper 验收。
# 目标落点：companion-48h/packaging/notarize.sh（在 Mac 上运行）
#
# 前置（等 Meteorkid，脚本无法代办）：
#   1. Apple Developer Program 会员（Account Holder 才能建 Developer ID 证书）
#   2. 本机钥匙串有 "Developer ID Application: <Name> (<TEAMID>)"
#   3. 一次性存公证凭据（App 专用密码或 App Store Connect API Key）：
#        xcrun notarytool store-credentials xisland-notary \
#          --apple-id <id> --team-id <TEAMID> --password <app-specific-password>
#      密码只进钥匙串，绝不写进脚本/仓库/聊天。
#
# 用法：
#   CODESIGN_IDENTITY="Developer ID Application: ... (TEAMID)" \
#   NOTARY_PROFILE=xisland-notary \
#   bash notarize.sh <X Island.app> [--dmg-out <path.dmg>]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="${1:-}"
DMG_OUT=""
[[ "${2:-}" == "--dmg-out" ]] && DMG_OUT="${3:-}"
IDENTITY="${CODESIGN_IDENTITY:-}"
PROFILE="${NOTARY_PROFILE:-xisland-notary}"

fail() { echo "notarize: $*" >&2; exit 1; }
[[ "$(uname)" == "Darwin" ]] || fail "必须在 Mac 上运行"
[[ -d "$APP/Contents" ]] || fail "用法: notarize.sh <App.app> [--dmg-out <path>]"
[[ -n "$IDENTITY" && "$IDENTITY" != "-" ]] || \
  fail "缺 Developer ID：设置 CODESIGN_IDENTITY（ad-hoc 无法公证，等 Meteorkid 证书）"
security find-identity -v -p codesigning | grep -Fq "$IDENTITY" || \
  fail "钥匙串里找不到签名身份: $IDENTITY（等 Meteorkid 安装证书）"
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || \
  fail "公证凭据 profile 不可用: $PROFILE（先跑 store-credentials，等 Meteorkid）"

sign_one() { # <path> [entitlements]
  local target="$1" ent="${2:-}"
  local flags=(--force --options runtime --timestamp --sign "$IDENTITY")
  [[ -n "$ent" ]] && flags+=(--entitlements "$ent")
  codesign "${flags[@]}" "$target"
}

echo "==> 由内向外签名（禁止 --deep 代签）"
# 1) 嵌套 helper app（若已嵌入）
HELPER="$APP/Contents/Helpers/XIslandMacHost.app"
if [[ -d "$HELPER" ]]; then
  sign_one "$HELPER/Contents/MacOS/XIslandMacHost" "$SCRIPT_DIR/XIslandMacHost.entitlements"
  sign_one "$HELPER" "$SCRIPT_DIR/XIslandMacHost.entitlements"
fi
# 2) Sparkle framework 与其 XPC/Updater（接入 Sparkle 后自动覆盖）
if [[ -d "$APP/Contents/Frameworks/Sparkle.framework" ]]; then
  find "$APP/Contents/Frameworks/Sparkle.framework" \
    \( -name "*.xpc" -o -name "Updater.app" -o -name "Autoupdate" \) -print0 |
    while IFS= read -r -d '' nested; do sign_one "$nested"; done
  sign_one "$APP/Contents/Frameworks/Sparkle.framework"
fi
# 3) 主包内其他可执行文件（di-bridge / xisland-update-verify 等）
for bin in "$APP/Contents/MacOS/"*; do
  [[ -f "$bin" && -x "$bin" ]] || continue
  [[ "$(basename "$bin")" == "XIsland" ]] && continue
  sign_one "$bin"
done
# 4) 主应用本体最后签
sign_one "$APP" "$SCRIPT_DIR/XIsland.entitlements"

echo "==> 签名自检"
codesign --verify --deep --strict --verbose=2 "$APP"
if codesign -d --entitlements :- "$APP" 2>/dev/null | grep -q "get-task-allow"; then
  fail "entitlements 含 get-task-allow，公证必拒，先移除"
fi
codesign -dvv "$APP" 2>&1 | grep -E "Authority|TeamIdentifier|flags" || true

echo "==> 打包提交公证（zip 提交、staple 回 app；DMG 则 staple DMG）"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
SUBMIT="$WORK/submit.zip"
ditto -c -k --keepParent "$APP" "$SUBMIT"
xcrun notarytool submit "$SUBMIT" --keychain-profile "$PROFILE" --wait
echo "==> staple + Gatekeeper 验收"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type exec -vvv "$APP"

if [[ -n "$DMG_OUT" ]]; then
  echo "==> 生成并公证 DMG: $DMG_OUT"
  STAGE="$WORK/stage"; mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "X Island" -srcfolder "$STAGE" -ov -format UDZO "$DMG_OUT" >/dev/null
  codesign --force --timestamp --sign "$IDENTITY" "$DMG_OUT"
  xcrun notarytool submit "$DMG_OUT" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$DMG_OUT"
  spctl --assess --type open --context context:primary-signature -vvv "$DMG_OUT"
  shasum -a 256 "$DMG_OUT"
fi
echo "公证完成。失败时取日志: xcrun notarytool log <submission-id> --keychain-profile $PROFILE"
