#!/usr/bin/env bash
# 用 XCUITest 驱动 App，并用 simctl 在 iPhone / iPad 模拟器上截取 README 展示图到 docs/assets/。
# 用法：scripts/capture-screenshots.sh
# 说明：测试在 /tmp/mr-snap/ 写 <name>.request 标记，本脚本截图后写 <name>.done。
#       仅使用内置原创示例漫画；运行前会卸载 App，保证从首次启动状态开始。
set -euo pipefail

cd "$(dirname "$0")/.."
OUT_DIR="docs/assets"
SYNC_DIR="/tmp/mr-snap"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

run_device() {
  local name="$1"
  echo "==> $name"
  local udid
  udid="$(xcrun simctl list devices available | grep -F "$name (" | head -n 1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
  xcrun simctl boot "$udid" 2>/dev/null || true
  xcrun simctl uninstall "$udid" com.ppwstack.mangareader 2>/dev/null || true
  rm -rf "$SYNC_DIR"; mkdir -p "$SYNC_DIR" "$OUT_DIR"

  xcodebuild test -project MangaReader.xcodeproj -scheme MangaReader \
    -destination "platform=iOS Simulator,id=$udid" \
    -only-testing:MangaReaderUITests \
    -derivedDataPath "$WORK/dd" -quiet CODE_SIGNING_ALLOWED=NO \
    >"$WORK/xcodebuild.log" 2>&1 &
  local pid=$!

  while kill -0 "$pid" 2>/dev/null; do
    for req in "$SYNC_DIR"/*.request; do
      [ -e "$req" ] || continue
      local snap
      snap="$(basename "$req" .request)"
      xcrun simctl io "$udid" screenshot "$OUT_DIR/$snap.png" >/dev/null 2>&1
      echo "  -> $OUT_DIR/$snap.png"
      rm -f "$req"; touch "$SYNC_DIR/$snap.done"
    done
    sleep 0.3
  done
  wait "$pid" || { tail -n 40 "$WORK/xcodebuild.log"; exit 1; }
}

# 模拟器截图是 3x PNG，直接入库单张可达 10 MB。书库以 UI 色块为主保留 PNG，
# 阅读器画面以插画为主转 JPEG，宽度压到 README 展示够用的 2x。
optimize_assets() {
  sips -Z 1000 "$OUT_DIR/iphone-bookshelf.png" >/dev/null
  sips -Z 1500 "$OUT_DIR/ipad-bookshelf.png" >/dev/null
  local f
  for f in iphone-reader iphone-reader-hud; do
    sips -Z 1000 -s format jpeg -s formatOptions 82 "$OUT_DIR/$f.png" --out "$OUT_DIR/$f.jpg" >/dev/null
    rm -f "$OUT_DIR/$f.png"
  done
  for f in ipad-reader ipad-reader-hud; do
    sips -Z 1500 -s format jpeg -s formatOptions 80 "$OUT_DIR/$f.png" --out "$OUT_DIR/$f.jpg" >/dev/null
    rm -f "$OUT_DIR/$f.png"
  done
}

xcodegen generate
run_device "iPhone 17"
run_device "iPad Pro 13-inch (M5)"
optimize_assets
