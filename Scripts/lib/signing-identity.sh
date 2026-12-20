#!/bin/bash
# 身份选择只在构建时进行。应用运行时不访问签名私钥。
xisland_distribution_build() {
    [[ "${X_ISLAND_BUILD_DMG:-0}" == 1 || "${CI:-}" == true || "${CI:-}" == 1 ]]
}

xisland_signing_identity() {
    local dir="$HOME/.xisland" pin identity
    if [[ "${X_ISLAND_BUILD_DMG:-0}" == 1 ]]; then
        python3 -B "$(dirname "${BASH_SOURCE[0]}")/../release_signing.py" identity
        return
    fi
    if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
        printf '%s\n' "$CODESIGN_IDENTITY"
        return
    fi
    if xisland_distribution_build; then
        printf '%s\n' '-'
        return
    fi
    if [[ ( -e "$dir" || -L "$dir" ) && ( ! -d "$dir" || ! -x "$dir" ) ]]; then
        echo "Cannot access the X Island signing directory." >&2
        return 1
    fi
    # 新文件只供本地构建使用，避免旧分支的分发脚本误读。保留原配置的兼容入口。
    for pin in "$dir/local-signing-identity" "$dir/signing-identity"; do
        [[ -e "$pin" || -L "$pin" ]] || continue
        if [[ ! -f "$pin" || ! -r "$pin" ]]; then
            echo "X Island local signing identity is unavailable." >&2
            return 1
        fi
        identity="$(tr -d '\r' < "$pin")" || return 1
        if [[ -z "${identity//[[:space:]]/}" || "$identity" == *$'\n'* || "$identity" == '-' ]]; then
            echo "Invalid X Island local signing identity. Refusing ad-hoc fallback." >&2
            return 1
        fi
        printf '%s\n' "$identity"
        return
    done
    printf '%s\n' '-'
}

xisland_require_update_key() {
    local key="${X_ISLAND_UPDATE_SIGNING_KEY:-$HOME/.xisland/update-signing/xisland-update-2026-11.private.key}"
    if [[ ! -f "$key" || ! -r "$key" || ! -s "$key" ]]; then
        echo "Release packaging requires the existing Ed25519 update signing key." >&2
        return 1
    fi
}
