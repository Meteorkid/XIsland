#!/bin/bash
# package-companion.sh — 把 mac-host 打成嵌套 helper .app，并（可选）嵌入主应用。
# 目标落点：companion-48h/packaging/package-companion.sh（在 Mac 上运行）
#
# 用法：
#   bash package-companion.sh [--embed-into <X Island.app>] [--dmg]
# 环境变量：
#   CODESIGN_IDENTITY   缺省 "-"（ad-hoc，仅本地验证）；正式分发填
#                       "Developer ID Application: <Name> (<TEAMID>)"
#   XISLAND_VERSION     缺省读仓库根 VERSION
#   OUT_DIR             缺省 companion-48h/packaging/dist
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# 脚本位于 companion-48h/packaging/ 时的相对布局；草稿目录运行时可用
# COMPANION_DIR 显式指定 companion-48h 路径。
COMPANION_DIR="${COMPANION_DIR:-$(dirname "$SCRIPT_DIR")}"
REPO_DIR="${REPO_DIR:-$(dirname "$COMPANION_DIR")}"
MAC_HOST_DIR="$COMPANION_DIR/mac-host"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/dist}"
IDENTITY="${CODESIGN_IDENTITY:--}"
VERSION="${XISLAND_VERSION:-$(tr -d '[:space:]' < "$REPO_DIR/VERSION")}"
HELPER_APP="$OUT_DIR/XIslandMacHost.app"
EMBED_INTO=""
MAKE_DMG=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --embed-into) EMBED_INTO="$2"; shift 2 ;;
    --dmg) MAKE_DMG=1; shift ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

[[ "$(uname)" == "Darwin" ]] || { echo "必须在 Mac 上运行" >&2; exit 1; }

echo "==> swift build -c release (mac-host, v$VERSION, identity: $IDENTITY)"
(cd "$MAC_HOST_DIR" && swift build -c release)
BIN="$MAC_HOST_DIR/.build/release/XIslandMacHost"
[[ -x "$BIN" ]] || { echo "构建产物缺失: $BIN" >&2; exit 1; }

echo "==> 组装 $HELPER_APP"
rm -rf "$HELPER_APP"
mkdir -p "$HELPER_APP/Contents/MacOS" "$HELPER_APP/Contents/Resources"
cp "$BIN" "$HELPER_APP/Contents/MacOS/XIslandMacHost"
cp "$MAC_HOST_DIR/Packaging/Info.plist" "$HELPER_APP/Contents/Info.plist"
# 版本与主应用锁步：Sparkle 只更新主包，helper 不单独发版，避免版本偏斜。
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$HELPER_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$HELPER_APP/Contents/Info.plist"
printf 'APPL????' > "$HELPER_APP/Contents/PkgInfo"

# 签名：由内向外。正式分发必须 hardened runtime + secure timestamp；
# ad-hoc 本地验证同样开 runtime，提前暴露 entitlement 问题。
# 注意：不要用 --deep 代替逐个签名（Apple 已弃用 --deep 做签名）。
SIGN_FLAGS=(--force --options runtime --sign "$IDENTITY")
if [[ "$IDENTITY" != "-" ]]; then
  SIGN_FLAGS+=(--timestamp)
fi
echo "==> codesign helper (inside-out)"
codesign "${SIGN_FLAGS[@]}" \
  --entitlements "$SCRIPT_DIR/XIslandMacHost.entitlements" \
  "$HELPER_APP/Contents/MacOS/XIslandMacHost"
codesign "${SIGN_FLAGS[@]}" \
  --entitlements "$SCRIPT_DIR/XIslandMacHost.entitlements" \
  "$HELPER_APP"
codesign --verify --deep --strict --verbose=2 "$HELPER_APP"

if [[ -n "$EMBED_INTO" ]]; then
  [[ -d "$EMBED_INTO/Contents" ]] || { echo "主应用不存在: $EMBED_INTO" >&2; exit 1; }
  DEST="$EMBED_INTO/Contents/Helpers/XIslandMacHost.app"
  echo "==> 嵌入 $DEST（嵌入后必须重签主应用，见 notarize.sh）"
  mkdir -p "$EMBED_INTO/Contents/Helpers"
  rm -rf "$DEST"
  cp -R "$HELPER_APP" "$DEST"
  echo "提醒：主应用启动 helper 必须走 LaunchServices"
  echo "  (NSWorkspace.openApplication)，不要用 Process/posix_spawn 直接"
  echo "  拉起二进制，否则 TCC 责任进程会记到主应用头上，分离授权失效。"
fi

if [[ "$MAKE_DMG" == "1" ]]; then
  DMG="$OUT_DIR/XIslandMacHost-$VERSION.dmg"
  STAGE="$(mktemp -d)"
  cp -R "$HELPER_APP" "$STAGE/"
  hdiutil create -volname "XIsland Mac Host" -srcfolder "$STAGE" \
    -ov -format UDZO "$DMG" >/dev/null
  rm -rf "$STAGE"
  echo "DMG: $DMG"
  shasum -a 256 "$DMG"
fi

echo "完成: $HELPER_APP"
if [[ "$IDENTITY" == "-" ]]; then
  echo "警告: ad-hoc 签名，仅本地验证。正式分发需 Developer ID + 公证（notarize.sh）。"
fi
