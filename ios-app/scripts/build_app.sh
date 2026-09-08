#!/usr/bin/env bash
#
# build_app.sh —— 完整打包一次 SwipeClean.app（真机 arm64，不签名）
#
# 这是最可靠的一条"整体编译"路径：用 -target 而不是 -scheme，
# 绕开 destination 解析（有些 Mac 装了 iOS SDK 但没装 iOS 平台支持包，
# -scheme 会报 "iOS xx.x is not installed"，而这条命令照样能编完）。
#
# 产物：build/Debug-iphoneos/SwipeClean.app（未签名，不能直接装机）
# 想装机请用 run_device.sh（会走真实签名）。
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIG="${1:-Debug}"

echo "▶ 编译 SwipeClean.app（$CONFIG · iphoneos · arm64 · 不签名）"

xcodebuild \
  -project SwipeClean.xcodeproj \
  -target SwipeClean \
  -configuration "$CONFIG" \
  -sdk iphoneos \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build 2>&1 | grep -E "error:|warning:|BUILD" || true

APP="build/$CONFIG-iphoneos/SwipeClean.app"
if [[ ! -d "$APP" ]]; then
  echo "✗ 没生成 $APP"
  exit 1
fi

echo "✓ 产物: $APP"
echo "▶ 校验资源是否被打进 bundle："
WAV=$(ls "$APP"/*.wav 2>/dev/null | wc -l | tr -d ' ')
JPG=$(ls "$APP"/*.jpg 2>/dev/null | wc -l | tr -d ' ')
echo "  · 音节 wav: $WAV / 9"
echo "  · 示例图 jpg: $JPG / 12"
if /usr/libexec/PlistBuddy -c 'Print :NSPhotoLibraryUsageDescription' "$APP/Info.plist" >/dev/null 2>&1; then
  echo "  · 相册权限文案: ✓"
else
  echo "  · 相册权限文案: ✗ 缺 NSPhotoLibraryUsageDescription"
fi
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CADisableMinimumFrameDurationOnPhone' "$APP/Info.plist" 2>/dev/null)" == "true" ]]; then
  echo "  · 120Hz 高刷解锁: ✓"
else
  echo "  · 120Hz 高刷解锁: ✗ 缺 CADisableMinimumFrameDurationOnPhone"
fi

[[ "$WAV" == "9" && "$JPG" == "12" ]] && echo "✓ 资源齐全" || { echo "✗ 资源不齐"; exit 1; }
