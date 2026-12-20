#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$PROJECT_DIR/.build"
APP_NAME="X Island"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"

# 从 VERSION 文件读取版本号（单一版本源），或使用命令行参数
VERSION="${1:-$(cat "$PROJECT_DIR/VERSION" | tr -d '[:space:]')}"
DMG_OUTPUT="$BUILD_DIR/XIsland-${VERSION}.dmg"

cd "$PROJECT_DIR"
[[ "$VERSION" == "$(tr -d '[:space:]' < VERSION)" ]] || { echo "VERSION mismatch." >&2; exit 1; }
source "$SCRIPT_DIR/lib/signing-identity.sh"
xisland_require_update_key
umask 022
release_identity="$(python3 -B "$SCRIPT_DIR/release_signing.py" identity)"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "==> App bundle not found. Running build first..."
    # 只构建一次，由本脚本制作 DMG。
    CODESIGN_IDENTITY="$release_identity" X_ISLAND_BUILD_DMG=0 X_ISLAND_BUILD_DIR="$BUILD_DIR" \
        X_ISLAND_SKIP_BRIDGE_INSTALL=1 X_ISLAND_SKIP_PATH_CONFIGURE=1 bash Scripts/build.sh
fi

# 缓存包也必须完整匹配发行身份，验签失败时保留上一份 DMG。
python3 -B "$SCRIPT_DIR/release_signing.py" verify "$APP_BUNDLE"

echo "==> Packaging DMG (v$VERSION)..."
rm -f "$DMG_OUTPUT"

create-dmg \
    --volname "$APP_NAME" \
    --volicon "Assets/AppIcon.icns" \
    --window-pos 200 120 \
    --window-size 600 400 \
    --icon-size 100 \
    --icon "$APP_NAME.app" 150 190 \
    --app-drop-link 450 190 \
    --no-internet-enable \
    "$DMG_OUTPUT" \
    "$APP_BUNDLE"

echo ""
echo "DMG created: $DMG_OUTPUT"
echo "Size: $(du -h "$DMG_OUTPUT" | cut -f1)"
DMG_SHA256="$(shasum -a 256 "$DMG_OUTPUT" | awk '{print $1}')"
DMG_BASENAME="$(basename "$DMG_OUTPUT")"
echo "SHA256: $DMG_SHA256"

echo ""
echo "==> Signing update manifest..."
bash "$SCRIPT_DIR/sign-update.sh" "$VERSION" "$DMG_OUTPUT"
MANIFEST_BASENAME="$(basename "$BUILD_DIR/XIsland-${VERSION}.manifest.json")"
SIGNATURE_BASENAME="$(basename "$BUILD_DIR/XIsland-${VERSION}.manifest.sig")"
echo ""
echo "==> GitHub release assets"
echo "  $DMG_BASENAME"
echo "  $MANIFEST_BASENAME"
echo "  $SIGNATURE_BASENAME"

echo ""
echo "==> GitHub release notes (required)"
echo "Every release MUST include the Gatekeeper / xattr block from:"
echo "  $SCRIPT_DIR/release-notes-required-always.md"
echo ""
cat "$SCRIPT_DIR/release-notes-required-always.md"
echo ""
echo "## Checksums"
echo ""
echo "$DMG_BASENAME SHA256: $DMG_SHA256"
echo ""
echo "Example (prepend your changelog, then append the file above):"
echo "  NOTES=\$(mktemp)"
echo "  { echo '## Changes'; echo ''; echo '- your items'; echo ''; cat \"$SCRIPT_DIR/release-notes-required-always.md\"; echo ''; echo '## Checksums'; echo ''; echo '$DMG_BASENAME SHA256: $DMG_SHA256'; } > \"\$NOTES\""
echo "  gh release create v$VERSION \"$DMG_OUTPUT\" \"$BUILD_DIR/$MANIFEST_BASENAME\" \"$BUILD_DIR/$SIGNATURE_BASENAME\" --title \"X Island v$VERSION\" --notes-file \"\$NOTES\""
echo "  rm -f \"\$NOTES\""
