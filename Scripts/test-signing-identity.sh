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
[[ "$(X_ISLAND_BUILD_DMG=1 xisland_signing_identity)" == '-' ]]
[[ "$(CI=true xisland_signing_identity)" == '-' ]]
[[ "$(CI=1 xisland_signing_identity)" == '-' ]]
[[ "$(X_ISLAND_BUILD_DMG=1 CODESIGN_IDENTITY=Distribution xisland_signing_identity)" == Distribution ]]
for invalid in '' '   ' '-' $'one\ntwo'; do
    printf '%s\n' "$invalid" > "$pin"
    reject_invalid_pin
done
rm "$pin"
ln -s "$fixture/missing" "$pin"
reject_invalid_pin

# 实际运行独立打包入口。只在临时目录中模拟签名和打包，不接触发布密钥。
mkdir -p "$fixture/Scripts" "$fixture/bin" "$fixture/.build"
cp "$scripts/package-dmg.sh" "$fixture/Scripts/"
export PATH="$fixture/bin:$PATH"
cat > "$fixture/Scripts/build.sh" <<'SH'
set -eu
[[ "$CODESIGN_IDENTITY" == "-" && "$X_ISLAND_BUILD_DMG" == 0 ]]
[[ "$X_ISLAND_SKIP_BRIDGE_INSTALL" == 1 && "$X_ISLAND_SKIP_PATH_CONFIGURE" == 1 ]]
mkdir -p "$X_ISLAND_BUILD_DIR/X Island.app"
SH
cat > "$fixture/bin/codesign" <<'SH'
#!/bin/bash
if [[ "$1" == --verify ]]; then
    [[ "$SCENARIO" != invalid ]]
elif [[ "$SCENARIO" == local || ( "$SCENARIO" == mixed && "$3" == */di-bridge ) ]]; then
    echo 'Authority=Apple Development: Test'
elif [[ "$SCENARIO" == release ]]; then
    echo 'Authority=Developer ID Application: Test'
else
    echo 'Signature=adhoc'
fi
SH
printf '#!/bin/bash\nexit 72\n' > "$fixture/bin/create-dmg"
chmod +x "$fixture/bin/"*
check_package() {
    local result=0
    echo preserved > "$fixture/.build/XIsland-1.0.dmg"
    SCENARIO="$1" CODESIGN_IDENTITY="$2" bash "$fixture/Scripts/package-dmg.sh" 1.0 > "$fixture/result" 2>&1 || result=$?
    [[ "$result" == "$3" ]]
    if [[ "$result" == 72 ]]; then
        [[ -d "$fixture/.build/X Island.app" ]]
    else
        [[ "$(cat "$fixture/.build/XIsland-1.0.dmg")" == preserved ]]
    fi
}
# 72 表示已到达模拟的 create-dmg，1 表示入口拒绝包。
check_package missing '' 72
check_package invalid '' 1
check_package local '' 1
check_package mixed '' 1
check_package adhoc 'Developer ID Application: Test' 1
check_package release '-' 1
check_package release 'Developer ID Application: Other' 1
check_package release 'Developer ID Application: Test' 72
echo 'Signing selection and package safeguards passed.'
