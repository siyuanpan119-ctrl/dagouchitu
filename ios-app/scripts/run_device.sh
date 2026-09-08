#!/usr/bin/env bash
#
# run_device.sh —— 一条命令装到真机并启动（手感必须在真机上验）
#
#   ./scripts/run_device.sh                       # 自动挑第一台已连接的 iPhone
#   ./scripts/run_device.sh <UDID>                # 指定设备
#   TEAM_ID=XXXXXXXXXX ./scripts/run_device.sh    # 指定签名团队（第一次务必带上）
#
# 第一次运行前：
#   1) Xcode 打开 SwipeClean.xcodeproj → Signing & Capabilities → 选你的 Apple ID 团队
#      （或者用 TEAM_ID 环境变量传进来，脚本会写进 DEVELOPMENT_TEAM）
#   2) iPhone 上「设置 → 隐私与安全性 → 开发者模式」打开
#   3) Bundle ID 默认 com.swipeclean.m1，如与已有描述文件冲突，改 PRODUCT_BUNDLE_IDENTIFIER
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BUNDLE_ID="com.swipeclean.m1"
UDID="${1:-}"

if [[ -z "$UDID" ]]; then
  echo "▶ 正在寻找已连接的 iPhone…"
  UDID="$(xcrun devicectl list devices 2>/dev/null \
    | awk '/iPhone/ && /connected/ {print $(NF-1); exit}')"
fi

if [[ -z "$UDID" ]]; then
  echo "✗ 没找到已连接的 iPhone。请用数据线连上、解锁屏幕并信任这台 Mac。"
  echo "  也可以手动查 UDID：xcrun devicectl list devices"
  exit 1
fi
echo "▶ 目标设备: $UDID"

EXTRA=()
if [[ -n "${TEAM_ID:-}" ]]; then
  EXTRA+=("DEVELOPMENT_TEAM=$TEAM_ID")
fi

xcodebuild \
  -project SwipeClean.xcodeproj \
  -scheme SwipeClean \
  -configuration Debug \
  -destination "id=$UDID" \
  -derivedDataPath build/DerivedData \
  -allowProvisioningUpdates \
  "${EXTRA[@]}" \
  build | tail -30

APP="$(find build/DerivedData/Build/Products/Debug-iphoneos -maxdepth 1 -name '*.app' | head -1)"
if [[ -z "$APP" ]]; then
  echo "✗ 没找到构建产物 .app"
  exit 1
fi
echo "▶ 安装: $APP"
xcrun devicectl device install app --device "$UDID" "$APP"

echo "▶ 启动: $BUNDLE_ID"
xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID"

echo "✓ 已在真机启动。第一次进入会要相册权限；不给权限就去设置里开「示例图片模式」先试手感。"
