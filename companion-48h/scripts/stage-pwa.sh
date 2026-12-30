#!/usr/bin/env bash
# 把 PWA 运行时要用的文件摊到 dist/mobile-pwa，供 Android（assets）与 iOS（Resources）共用。
# 只搬运行时资产：测试脚本、截图、README 不打包，APK/IPA 体积差几 MB。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"       # companion-48h
SRC="$ROOT/pwa"
DST="$ROOT/dist/mobile-pwa"

rm -rf "$DST"
mkdir -p "$DST/icons"

copy() { [ -f "$SRC/$1" ] && cp "$SRC/$1" "$DST/$1"; }

for f in index.html app.js glass.js sw.js \
         tokens.css styles.css manifest.webmanifest; do copy "$f"; done
for f in "$SRC"/*.mjs; do
  base="$(basename "$f")"
  case "$base" in
    test-*) continue ;;   # 单测不进包
    *) cp "$f" "$DST/$base" ;;
  esac
done
cp "$SRC"/icons/* "$DST/icons/" 2>/dev/null || true

# 壳里没有「添加到主屏幕」概念，安装按钮由页面自己隐藏；这里只做一致性标记
printf '%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$DST/staged-at.txt"

echo "staged $(find "$DST" -type f | wc -l | tr -d ' ') files -> $DST"
du -sh "$DST" | awk '{print "size "$1}'
