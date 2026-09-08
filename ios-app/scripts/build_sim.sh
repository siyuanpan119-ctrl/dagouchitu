#!/usr/bin/env bash
#
# build_sim.sh —— 用模拟器目标编译一遍（不需要开发者账号 / 签名）
#
# 用途：改完代码先跑这个，确认整个工程能编过；再上真机试手感。
# 注意：音效与震动在模拟器上没有真实体验（Taptic Engine 不存在，音频延迟也不准），
#       手感必须上真机（见 run_device.sh）。
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

xcodebuild \
  -project SwipeClean.xcodeproj \
  -scheme SwipeClean \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build | tail -40

echo "✓ 模拟器目标编译通过"
