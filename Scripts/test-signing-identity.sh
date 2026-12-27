#!/bin/bash
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$scripts/lib/signing-identity.sh"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/xi-signing-test.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
export HOME="$fixture"
unset CI CODESIGN_IDENTITY X_ISLAND_BUILD_DMG X_ISLAND_BUILD_DIR
pin="$HOME/.xisland/local-signing-identity"
reject_invalid_pin() {
    if xisland_signing_identity >/dev/null 2>&1; then
        echo "Invalid or inaccessible pin was accepted" >&2
        exit 1
    fi
}

[[ "$(xisland_signing_identity)" == '-' ]]
ln -s "$fixture/missing" "$HOME/.xisland"
reject_invalid_pin
rm "$HOME/.xisland"
mkdir -p "$HOME/.xisland"
printf 'Legacy Signing\n' > "$HOME/.xisland/signing-identity"
[[ "$(xisland_signing_identity)" == 'Legacy Signing' ]]
printf 'Example Local Signing\r\n' > "$pin"
[[ "$(xisland_signing_identity)" == 'Example Local Signing' ]]
[[ "$(CODESIGN_IDENTITY=Explicit xisland_signing_identity)" == Explicit ]]
[[ "$(CODESIGN_IDENTITY=- xisland_signing_identity)" == '-' ]]
[[ "$(CI=true xisland_signing_identity)" == '-' ]]
[[ "$(CI=1 xisland_signing_identity)" == '-' ]]
for invalid in '' '   ' '-' $'one\ntwo'; do
    printf '%s\n' "$invalid" > "$pin"
    reject_invalid_pin
done
rm "$pin"
ln -s "$fixture/missing" "$pin"
reject_invalid_pin

# 真实调用打包入口，仅在隔离目录模拟签名和制盘，不读取本机证书。
mkdir -p "$fixture/Scripts/lib" "$fixture/bin" "$fixture/.build" "$fixture/Config"
cp "$scripts/package-dmg.sh" "$scripts/release_signing.py" "$fixture/Scripts/"
cp "$scripts/lib/signing-identity.sh" "$fixture/Scripts/lib/"
source "$fixture/Scripts/lib/signing-identity.sh"
export PATH="$fixture/bin:$PATH"
config="$fixture/Config/ReleaseSigningCertificate.json"
if X_ISLAND_BUILD_DMG=1 xisland_signing_identity >/dev/null 2>&1; then exit 1; fi
echo '{}' > "$config"
if X_ISLAND_BUILD_DMG=1 xisland_signing_identity >/dev/null 2>&1; then exit 1; fi
python3 -B - "$config" <<'PY'
import hashlib, json, sys
from pathlib import Path
leaf = b'fixture-release'
Path(sys.argv[1]).write_text(json.dumps({
    'codesign': hashlib.sha1(leaf, usedforsecurity=False).hexdigest(),
    'sha256': hashlib.sha256(leaf).hexdigest(),
}))
PY
expected="$(X_ISLAND_BUILD_DMG=1 xisland_signing_identity)"
[[ "$expected" =~ ^[[:xdigit:]]{40}$ ]]
export TEST_RELEASE_ID="$expected"
export X_ISLAND_UPDATE_SIGNING_KEY="$fixture/update-key-fixture"
echo 1.0 > "$fixture/VERSION"
echo test-id > "$fixture/Config/UpdateSigningKeyID.txt"
echo test-key > "$fixture/Config/UpdateSigningPublicKey.txt"
cat > "$fixture/Scripts/build.sh" <<'SH'
set -eu
[[ "$CODESIGN_IDENTITY" == "$TEST_RELEASE_ID" && "$X_ISLAND_BUILD_DMG" == 0 ]]
[[ "$X_ISLAND_SKIP_BRIDGE_INSTALL" == 1 && "$X_ISLAND_SKIP_PATH_CONFIGURE" == 1 ]]
bin="$X_ISLAND_BUILD_DIR/X Island.app/Contents/MacOS"
mkdir -p "$bin"
touch "$bin/XIsland" "$bin/di-bridge" "$bin/xisland-update-verify"
chmod 755 "$bin/"*
python3 - "$bin/../Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as out:
    plistlib.dump(dict(CFBundleIdentifier='dev.xisland.app', CFBundleVersion='1.0',
                       CFBundleShortVersionString='1.0', XIslandUpdateKeyID='test-id',
                       XIslandUpdatePublicKey='test-key'), out)
PY
SH
cat > "$fixture/bin/codesign" <<'SH'
#!/bin/bash
if [[ "$1" == --force ]]; then exit 73; fi
if [[ "$1" == --verify ]]; then
    [[ "$SCENARIO" != invalid ]]
    exit $?
fi
[[ "$1" == -d && "$2" == --extract-certificates=* ]] || exit 2
cert="fixture-release"
case "$SCENARIO:$3" in
    adhoc:*|missing-tool:*/di-bridge) exit 0 ;;
    local:*|mixed:*/di-bridge|mixed-verifier:*/xisland-update-verify) cert=wrong ;;
esac
printf '%s' "$cert" > "${2#*=}0"
SH
printf '#!/bin/bash\nexit 72\n' > "$fixture/bin/create-dmg"
chmod +x "$fixture/bin/"*
check_package() {
    local result=0
    echo preserved > "$fixture/.build/XIsland-1.0.dmg"
    SCENARIO="$1" CODESIGN_IDENTITY="$2" bash "$fixture/Scripts/package-dmg.sh" 1.0 > "$fixture/result" 2>&1 || result=$?
    if [[ "$result" != "$3" ]]; then
        echo "Unexpected status in $1: $result, expected $3" >&2
        cat "$fixture/result" >&2
        exit 1
    fi
    if [[ "$result" == 72 ]]; then
        [[ -d "$fixture/.build/X Island.app" ]]
    else
        [[ "$(cat "$fixture/.build/XIsland-1.0.dmg")" == preserved ]]
    fi
}
# 72 表示已到达模拟的 create-dmg，1 表示入口拒绝包。
check_package no-key '' 1
echo mock > "$X_ISLAND_UPDATE_SIGNING_KEY"
check_package missing '' 72
for scenario in invalid local mixed mixed-verifier missing-tool adhoc; do
    check_package "$scenario" '' 1
done
check_package release '-' 1
check_package release 'other-identity' 1
check_package release "$expected" 72
chmod 700 "$fixture/.build/X Island.app/Contents/MacOS/di-bridge"
check_package release '' 1
chmod 755 "$fixture/.build/X Island.app/Contents/MacOS/di-bridge"
chmod 700 "$fixture/.build/X Island.app/Contents"
check_package release '' 1
chmod 755 "$fixture/.build/X Island.app/Contents"
chmod 600 "$fixture/.build/X Island.app/Contents/Info.plist"
check_package release '' 1
chmod 644 "$fixture/.build/X Island.app/Contents/Info.plist"
# 在独立目录运行真实构建脚本，桩程序跳过编译，在首次签名前返回 73。
cp "$scripts/build.sh" "$fixture/Scripts/stage.sh"
cp "$scripts/xisland" "$fixture/Scripts/"
cp "$scripts/lib/xisland-cli.sh" "$fixture/Scripts/lib/"
chmod 600 "$fixture/Scripts/lib/xisland-cli.sh"
printf '#!/bin/bash\nexit 0\n' > "$fixture/bin/swift"
chmod +x "$fixture/bin/swift"
mkdir -p "$fixture/staging/release"
touch "$fixture/staging/release/"{XIsland,DIBridge,XIslandUpdateVerifier}
test_public="$(python3 -c 'import base64; print(base64.b64encode(bytes(range(32))).decode())')"
status=0
X_ISLAND_BUILD_DIR="$fixture/staging" X_ISLAND_BUILD_DMG=1 \
    SOFTWARE_LICENSE_PUBLIC_KEY="$test_public" X_ISLAND_UPDATE_PUBLIC_KEY="$test_public" \
    bash "$fixture/Scripts/stage.sh" > "$fixture/stage.log" 2>&1 || status=$?
if [[ "$status" != 73 ]]; then cat "$fixture/stage.log" >&2; exit 1; fi
lib="$fixture/staging/X Island.app/Contents/Resources/cli/lib/xisland-cli.sh"
cmp "$scripts/lib/xisland-cli.sh" "$lib"
python3 -c 'import os, sys; sys.exit((os.stat(sys.argv[1]).st_mode & 0o777) != 0o644)' "$lib"
echo wrong > "$fixture/Config/UpdateSigningPublicKey.txt"
check_package release '' 1
echo test-key > "$fixture/Config/UpdateSigningPublicKey.txt"
check_package release '' 72
echo 'Signing selection and package safeguards passed.'
