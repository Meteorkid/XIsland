#!/bin/bash
# make-appcast.sh — 生成/更新 Sparkle appcast（EdDSA 签名 + 灰度 + 频道）。
# 目标落点：companion-48h/packaging/make-appcast.sh（在 Mac 上运行）
#
# 前置（等 Meteorkid 一次性完成）：
#   1. Sparkle 以 SPM 引入主应用；工具在
#      .build/artifacts/sparkle/Sparkle/bin/{generate_keys,sign_update,generate_appcast}
#   2. ./bin/generate_keys 一次：私钥进登录钥匙串，公钥写入 Info.plist
#      SUPublicEDKey；私钥另做离线备份（generate_keys -x 导出后加密保管），
#      绝不进仓库/聊天。CI 签名用 sign_update --ed-key-file - 从 stdin 读。
#   3. appcast 托管 https://www.imagentx.top/updates/xisland/appcast.xml
#      （SUFeedURL 写死在 Info.plist；appcast 短缓存、归档文件不可变长缓存）
#
# 用法：
#   bash make-appcast.sh <XIsland-<version>.dmg|zip> <version> [stable|beta] [phased-days]
# 例： bash make-appcast.sh dist/XIsland-2.5.0.dmg 2.5.0 stable 7
set -euo pipefail

ARCHIVE="${1:-}"; VERSION="${2:-}"; CHANNEL="${3:-stable}"; PHASED_DAYS="${4:-7}"
BASE_URL="${XISLAND_UPDATE_BASE_URL:-https://www.imagentx.top/updates/xisland}"
OUT="${APPCAST_OUT:-$(dirname "$ARCHIVE")/appcast.xml}"
SIGN_UPDATE="${SPARKLE_SIGN_UPDATE:-}"

fail() { echo "make-appcast: $*" >&2; exit 1; }
[[ -f "$ARCHIVE" && -n "$VERSION" ]] || \
  fail "用法: make-appcast.sh <archive> <version> [stable|beta] [phased-days]"
[[ "$CHANNEL" == "stable" || "$CHANNEL" == "beta" ]] || fail "channel 只能 stable|beta"

if [[ -z "$SIGN_UPDATE" ]]; then
  for cand in \
    ".build/artifacts/sparkle/Sparkle/bin/sign_update" \
    "$HOME/Library/Developer/Xcode/DerivedData"/*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update; do
    [[ -x "$cand" ]] && SIGN_UPDATE="$cand" && break
  done
fi
[[ -n "$SIGN_UPDATE" && -x "$SIGN_UPDATE" ]] || \
  fail "找不到 Sparkle sign_update（先 SPM 引入 Sparkle，或设 SPARKLE_SIGN_UPDATE）"

# EdDSA 签名：私钥从钥匙串取（generate_keys 存入），不落文件。
# CI 场景改：printf '%s' "$SPARKLE_PRIVATE_KEY" | "$SIGN_UPDATE" --ed-key-file - "$ARCHIVE"
SIG_ATTRS="$("$SIGN_UPDATE" "$ARCHIVE")"   # 输出 sparkle:edSignature="..." length="..."
LENGTH="$(stat -f%z "$ARCHIVE" 2>/dev/null || stat -c%s "$ARCHIVE")"
PUBDATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
PHASED_INTERVAL=$(( PHASED_DAYS > 0 ? 86400 : 0 ))  # 7 组逐日放量；0=全量
ARCHIVE_NAME="$(basename "$ARCHIVE")"

# 注意 sparkle:version 必须与包内 CFBundleVersion 同格式且单调递增。
# 现有 build.sh 两者都写 VERSION（如 2.4.4），保持一致即可，切勿混用整数 build 号。
cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>X Island Updates</title>
    <link>$BASE_URL/appcast.xml</link>
    <item>
      <title>X Island $VERSION</title>
      <pubDate>$PUBDATE</pubDate>
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:channel>$CHANNEL</sparkle:channel>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:phasedRolloutInterval>$PHASED_INTERVAL</sparkle:phasedRolloutInterval>
      <sparkle:releaseNotesLink>$BASE_URL/notes/$VERSION.html</sparkle:releaseNotesLink>
      <enclosure url="$BASE_URL/$ARCHIVE_NAME" length="$LENGTH" type="application/octet-stream" $SIG_ATTRS />
    </item>
  </channel>
</rss>
XML

echo "appcast 已生成: $OUT"
echo "发布顺序（不可颠倒）：1) 上传归档 $ARCHIVE_NAME  2) 上传 release notes"
echo "  3) 最后上传 appcast.xml（短缓存）。回滚=下架该 item 并发更高版本修复，"
echo "  不要同版本号覆盖归档（已更新用户不会重拉）。"
echo "灰度: phasedRolloutInterval=${PHASED_INTERVAL}s（7 组）；紧急安全修复设 phased-days=0。"
