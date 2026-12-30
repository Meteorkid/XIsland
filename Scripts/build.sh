#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="${X_ISLAND_BUILD_DIR:-$PROJECT_DIR/.build}"
APP_NAME="X Island"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
UI_DRIVER_BIN="$BUILD_DIR/release/XIslandUITestDriver"
DEFAULT_BRIDGE_INSTALL_DIR="$HOME/.xisland/bin"
BRIDGE_INSTALL_DIR="${X_ISLAND_BIN_DIR:-$DEFAULT_BRIDGE_INSTALL_DIR}"
CLI_SRC="$PROJECT_DIR/Scripts/xisland"
CLI_LIB_DIR="$PROJECT_DIR/Scripts/lib"
APP_CLI_DIR="$APP_BUNDLE/Contents/Resources/cli"

# 正式 DMG 只能使用固定的发行证书，日常构建可以单独指定本机身份。
source "$CLI_LIB_DIR/signing-identity.sh"
CODE_SIGN_IDENTITY="$(xisland_signing_identity)"
if xisland_distribution_build; then
    # 打包不应覆盖正在使用的桥接工具，也不改动用户的 shell 配置。
    X_ISLAND_SKIP_BRIDGE_INSTALL=1
    X_ISLAND_SKIP_PATH_CONFIGURE=1
fi

if [[ "${X_ISLAND_BUILD_DMG:-0}" == 1 ]]; then
    xisland_require_update_key
    umask 022
fi

# 从 VERSION 文件读取版本号（单一版本源）
VERSION=$(cat "$PROJECT_DIR/VERSION" | tr -d '[:space:]')

# 公钥不是秘密，但缺失时打出的安装包无法试用或激活，发布构建必须明确配置。
SOFTWARE_LICENSE_API_BASE_URL="${SOFTWARE_LICENSE_API_BASE_URL:-https://www.imagentx.top}"
export SOFTWARE_LICENSE_API_BASE_URL
python3 - <<'PY'
import base64
import os
from urllib.parse import urlparse

try:
    key = base64.b64decode(os.environ.get('SOFTWARE_LICENSE_PUBLIC_KEY', ''), validate=True)
except ValueError:
    raise SystemExit('SOFTWARE_LICENSE_PUBLIC_KEY must be a base64-encoded Ed25519 public key.')
if len(key) != 32 or not any(key):
    raise SystemExit('Set SOFTWARE_LICENSE_PUBLIC_KEY to the 32-byte Ed25519 public key before packaging.')
url = urlparse(os.environ['SOFTWARE_LICENSE_API_BASE_URL'])
if url.scheme != 'https' or not url.hostname or url.username or url.password or url.query or url.fragment or url.path not in ('', '/'):
    raise SystemExit('SOFTWARE_LICENSE_API_BASE_URL must be an HTTPS origin without credentials, query, or fragment.')
PY

# 更新公钥不是秘密；私钥只保存在发布机上。公钥缺失时自动更新会退回
# Team ID fail-closed，ad-hoc 包将无法更新，因此发布构建必须显式配置。
UPDATE_PUBLIC_KEY_FILE="${X_ISLAND_UPDATE_PUBLIC_KEY_FILE:-$PROJECT_DIR/Config/UpdateSigningPublicKey.txt}"
UPDATE_KEY_ID_FILE="${X_ISLAND_UPDATE_KEY_ID_FILE:-$PROJECT_DIR/Config/UpdateSigningKeyID.txt}"
if [[ -n "${X_ISLAND_UPDATE_PUBLIC_KEY:-}" ]]; then
    UPDATE_PUBLIC_KEY="$X_ISLAND_UPDATE_PUBLIC_KEY"
elif [[ -f "$UPDATE_PUBLIC_KEY_FILE" ]]; then
    UPDATE_PUBLIC_KEY="$(tr -d '[:space:]' < "$UPDATE_PUBLIC_KEY_FILE")"
else
    echo "Set X_ISLAND_UPDATE_PUBLIC_KEY or create $UPDATE_PUBLIC_KEY_FILE before building." >&2
    exit 1
fi
if [[ -n "${X_ISLAND_UPDATE_KEY_ID:-}" ]]; then
    UPDATE_KEY_ID="$X_ISLAND_UPDATE_KEY_ID"
elif [[ -f "$UPDATE_KEY_ID_FILE" ]]; then
    UPDATE_KEY_ID="$(tr -d '[:space:]' < "$UPDATE_KEY_ID_FILE")"
else
    echo "Set X_ISLAND_UPDATE_KEY_ID or create $UPDATE_KEY_ID_FILE before building." >&2
    exit 1
fi
export UPDATE_PUBLIC_KEY UPDATE_KEY_ID
python3 - <<'PY'
import base64
import os

try:
    key = base64.b64decode(os.environ['UPDATE_PUBLIC_KEY'], validate=True)
except ValueError:
    raise SystemExit('X_ISLAND_UPDATE_PUBLIC_KEY must be base64-encoded Ed25519 public key material.')
if len(key) != 32 or not any(key):
    raise SystemExit('X_ISLAND_UPDATE_PUBLIC_KEY must be a 32-byte Ed25519 public key.')
if not os.environ['UPDATE_KEY_ID'].strip():
    raise SystemExit('X_ISLAND_UPDATE_KEY_ID must not be empty.')
PY

cd "$PROJECT_DIR"

# shellcheck source=/dev/null
source "$CLI_LIB_DIR/xisland-cli.sh"

echo "==> Building X Island..."
# 某些 Xcode/SDK 组合下 SwiftPM 的 manifest 沙箱会失败（sandbox-exec: Operation not permitted），
# 可通过 SWIFT_BUILD_FLAGS=--disable-sandbox 显式关闭；默认行为不变。
SWIFT_BUILD_FLAGS="${SWIFT_BUILD_FLAGS:-}"
# shellcheck disable=SC2086
swift build -c release --scratch-path "$BUILD_DIR" $SWIFT_BUILD_FLAGS

echo "==> Creating app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p "$APP_CLI_DIR/lib"

ICON_SRC="$PROJECT_DIR/Assets/app-icon.png"
ICON_WORK="$BUILD_DIR/app-icon-normalized.png"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
if [[ -f "$ICON_SRC" ]]; then
    echo "==> Building app icon..."
    rm -rf "$ICONSET_DIR"
    mkdir -p "$ICONSET_DIR"
    sips -s format png "$ICON_SRC" --out "$ICON_WORK" >/dev/null
    sips -z 16 16 "$ICON_WORK" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
    sips -z 32 32 "$ICON_WORK" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
    sips -z 32 32 "$ICON_WORK" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
    sips -z 64 64 "$ICON_WORK" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
    sips -z 128 128 "$ICON_WORK" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
    sips -z 256 256 "$ICON_WORK" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
    sips -z 256 256 "$ICON_WORK" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
    sips -z 512 512 "$ICON_WORK" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
    sips -z 512 512 "$ICON_WORK" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
    sips -z 1024 1024 "$ICON_WORK" --out "$ICONSET_DIR/icon_512x512@2x.png" >/dev/null
    iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
    rm -rf "$ICONSET_DIR" "$ICON_WORK"
else
    echo "Warning: $ICON_SRC not found; app bundle will have no custom icon."
fi

# 编译缓存可能来自严格的 umask。正式包内的程序应对安装它的各个账户可执行。
install -m 755 "$BUILD_DIR/release/XIsland" "$APP_BUNDLE/Contents/MacOS/XIsland"
install -m 755 "$BUILD_DIR/release/DIBridge" "$APP_BUNDLE/Contents/MacOS/di-bridge"
install -m 755 "$BUILD_DIR/release/XIslandUpdateVerifier" "$APP_BUNDLE/Contents/MacOS/xisland-update-verify"
install -m 755 "$CLI_SRC" "$APP_CLI_DIR/xisland"
install -m 644 "$CLI_LIB_DIR/xisland-cli.sh" "$APP_CLI_DIR/lib/xisland-cli.sh"
# 先签独立工具，再由外层签名覆盖主可执行文件。签名失败不能继续安装。
for tool in di-bridge xisland-update-verify; do
    codesign --force --sign "$CODE_SIGN_IDENTITY" "$APP_BUNDLE/Contents/MacOS/$tool"
done

# 构建并内嵌手机查看端（Mac Host + 纯净信令 + 纯净 PWA），使「设置 → 手机查看端（扫码连接）」开箱即用。
COMPANION_SRC="$PROJECT_DIR/companion-48h"
if [[ -f "$COMPANION_SRC/mac-host/Package.swift" && -f "$COMPANION_SRC/signaling/server.mjs" && -f "$COMPANION_SRC/pwa/index.html" ]]; then
    echo "==> Building embedded XIslandMacHost companion helper..."
    swift build -c release \
        --package-path "$COMPANION_SRC/mac-host" \
        --scratch-path "$BUILD_DIR/companion-mac-host" \
        $SWIFT_BUILD_FLAGS

    HELPER_APP="$APP_BUNDLE/Contents/Helpers/XIslandMacHost.app"
    mkdir -p "$HELPER_APP/Contents/MacOS" "$HELPER_APP/Contents/Resources"
    install -m 755 "$BUILD_DIR/companion-mac-host/release/XIslandMacHost" "$HELPER_APP/Contents/MacOS/XIslandMacHost"
    install -m 644 "$COMPANION_SRC/mac-host/Packaging/Info.plist" "$HELPER_APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "$HELPER_APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${VERSION}" "$HELPER_APP/Contents/Info.plist"
    printf 'APPL????' > "$HELPER_APP/Contents/PkgInfo"
    chmod 644 "$HELPER_APP/Contents/PkgInfo"

    APP_COMPANION_DIR="$APP_BUNDLE/Contents/Resources/companion-48h"
    mkdir -p "$APP_COMPANION_DIR/signaling" "$APP_COMPANION_DIR/pwa/icons"
    install -m 644 "$COMPANION_SRC/signaling/server.mjs" "$APP_COMPANION_DIR/signaling/server.mjs"
    if [[ -f "$COMPANION_SRC/signaling/package.json" ]]; then
        install -m 644 "$COMPANION_SRC/signaling/package.json" "$APP_COMPANION_DIR/signaling/package.json"
    fi
    for f in index.html app.js glass.js sw.js tokens.css styles.css manifest.webmanifest; do
        if [[ -f "$COMPANION_SRC/pwa/$f" ]]; then
            install -m 644 "$COMPANION_SRC/pwa/$f" "$APP_COMPANION_DIR/pwa/$f"
        fi
    done
    for f in "$COMPANION_SRC/pwa"/*.mjs; do
        base="$(basename "$f")"
        case "$base" in
            test-*) continue ;;
            *) install -m 644 "$f" "$APP_COMPANION_DIR/pwa/$base" ;;
        esac
    done
    for f in "$COMPANION_SRC/pwa/icons"/*; do
        if [[ -f "$f" ]]; then
            install -m 644 "$f" "$APP_COMPANION_DIR/pwa/icons/$(basename "$f")"
        fi
    done

    # 由内向外签名嵌套 helper，避免使用 --deep 签名。
    codesign --force --sign "$CODE_SIGN_IDENTITY" "$HELPER_APP/Contents/MacOS/XIslandMacHost"
    codesign --force --sign "$CODE_SIGN_IDENTITY" "$HELPER_APP"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>X Island</string>
    <key>CFBundleDisplayName</key>
    <string>X Island</string>
    <key>CFBundleIdentifier</key>
    <string>dev.xisland.app</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleExecutable</key>
    <string>XIsland</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSMultipleInstancesProhibited</key>
    <true/>
    <key>LSUIElement</key>
    <true/>
    <key>IslandPreviewProtocolVersion</key>
    <integer>1</integer>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
    <key>NSAppleEventsUsageDescription</key>
    <string>X Island needs Apple Events access to jump to terminal tabs.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>dev.xisland.app</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>xisland</string>
            </array>
        </dict>
    </array>
    <key>NSLocalNetworkUsageDescription</key>
    <string>X Island needs local network access to discover iPhone and Apple Watch companions on the same Wi-Fi.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_xisland-buddy._tcp</string>
        <string>_xisland-buddy._udp</string>
    </array>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Add :SoftwareLicensePublicKey string $SOFTWARE_LICENSE_PUBLIC_KEY" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :SoftwareLicenseAPIBaseURL string $SOFTWARE_LICENSE_API_BASE_URL" "$APP_BUNDLE/Contents/Info.plist"

# 独立更新签名公钥：更新器用它在安装前验证 manifest 的 Ed25519 签名。
/usr/libexec/PlistBuddy -c "Add :XIslandUpdatePublicKey string $UPDATE_PUBLIC_KEY" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :XIslandUpdateKeyID string $UPDATE_KEY_ID" "$APP_BUNDLE/Contents/Info.plist"

# 若同时指定发行团队，更新器会在已签名清单之外额外验证 Team ID。
if [[ -n "${X_ISLAND_UPDATE_TEAM_ID:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Add :XIslandUpdateTeamIdentifier string $X_ISLAND_UPDATE_TEAM_ID" "$APP_BUNDLE/Contents/Info.plist"
fi

if [[ -f "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ]]; then
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP_BUNDLE/Contents/Info.plist"
fi

cat > "$APP_BUNDLE/Contents/PkgInfo" << 'EOF'
APPL????
EOF

codesign --force --sign "$CODE_SIGN_IDENTITY" "$APP_BUNDLE"
if [[ "${X_ISLAND_BUILD_DMG:-0}" == 1 ]]; then
    python3 -B "$SCRIPT_DIR/release_signing.py" verify "$APP_BUNDLE"
else
    codesign --verify --deep --strict "$APP_BUNDLE"
fi

echo "==> Installing bridge binary..."
if [[ "${X_ISLAND_SKIP_BRIDGE_INSTALL:-0}" == "1" ]]; then
    echo "Skipping bridge binary installation."
else
    mkdir -p "$BRIDGE_INSTALL_DIR"
    cp "$APP_BUNDLE/Contents/MacOS/di-bridge" "$BRIDGE_INSTALL_DIR/di-bridge"
    chmod +x "$BRIDGE_INSTALL_DIR/di-bridge"
    cp "$CLI_SRC" "$BRIDGE_INSTALL_DIR/xisland"
    mkdir -p "$BRIDGE_INSTALL_DIR/lib"
    cp "$CLI_LIB_DIR/xisland-cli.sh" "$BRIDGE_INSTALL_DIR/lib/xisland-cli.sh"
    chmod +x "$BRIDGE_INSTALL_DIR/xisland"
fi

echo ""
echo "Build complete!"
echo "  App:    $APP_BUNDLE"
echo "  UI:     $UI_DRIVER_BIN"
echo "  Bridge: $BRIDGE_INSTALL_DIR/di-bridge"
echo "  CLI:    $BRIDGE_INSTALL_DIR/xisland"
if [[ "${X_ISLAND_SKIP_PATH_CONFIGURE:-0}" == "1" ]]; then
    echo ""
    echo "Skipping CLI PATH configuration."
else
    xisland_configure_cli_path
fi
echo ""
echo "To install, run:"
echo "  cp -R \"$APP_BUNDLE\" /Applications/"
echo ""
echo "Or run directly:"
echo "  open \"$APP_BUNDLE\""

# 打包 DMG（可选，用于发布）
if [[ "${X_ISLAND_BUILD_DMG:-0}" == "1" ]]; then
    echo ""
    echo "==> Packaging DMG..."

    # 规范化版本号：去掉预发布后缀（如 -beta, -rc1）用于 DMG 文件名
    NORMALIZED_VERSION=$(echo "$VERSION" | sed -E 's/-[a-zA-Z0-9.]+$//')
    DMG_FILENAME="XIsland-${NORMALIZED_VERSION}.dmg"
    DMG_PATH="$BUILD_DIR/$DMG_FILENAME"
    TEMP_DMG_DIR="$BUILD_DIR/dmg-staging"

    # 清理临时目录
    rm -rf "$TEMP_DMG_DIR" "$DMG_PATH"
    mkdir -p "$TEMP_DMG_DIR"

    # 复制 app 到临时目录
    cp -R "$APP_BUNDLE" "$TEMP_DMG_DIR/"

    # 创建 DMG
    hdiutil create -volname "X Island" \
        -srcfolder "$TEMP_DMG_DIR" \
        -ov -format UDZO \
        "$DMG_PATH"

    # 清理临时目录
    rm -rf "$TEMP_DMG_DIR"

    # 计算 SHA256
    SHA256=$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')

    echo ""
    echo "DMG created:"
    echo "  File:   $DMG_PATH"
    echo "  Size:   $(du -h "$DMG_PATH" | cut -f1)"
    echo "  SHA256: $SHA256"
    echo ""
    bash Scripts/sign-update.sh "$NORMALIZED_VERSION" "$DMG_PATH"
    echo ""
    echo "To upload to GitHub release:"
    echo "  gh release upload v$VERSION $DMG_PATH"
    echo "  gh release upload v$VERSION \"$BUILD_DIR/XIsland-${NORMALIZED_VERSION}.manifest.json\" \"$BUILD_DIR/XIsland-${NORMALIZED_VERSION}.manifest.sig\""
fi
