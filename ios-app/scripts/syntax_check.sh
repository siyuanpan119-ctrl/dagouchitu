#!/usr/bin/env bash
#
# syntax_check.sh —— 不打开 Xcode 也能验证所有 Swift 文件（语法 + 类型）
#
#   ./scripts/syntax_check.sh            # 语法 + 类型检查（默认）
#   ./scripts/syntax_check.sh parse      # 只做语法解析（更快）
#   ./scripts/syntax_check.sh compile    # 一路走到代码生成（最严，也只要几秒）
#
# 说明：用 iOS SDK 做 -typecheck，等价于 Xcode 编译前端那一遍，
# 能抓出绝大多数 API / 类型错误；真机专有的运行时行为仍需上机验证。
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="${1:-typecheck}"

if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
  echo "✗ 找不到 iOS SDK：请先安装 Xcode 并执行 sudo xcode-select -s /Applications/Xcode.app"
  exit 1
fi

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
TARGET="arm64-apple-ios17.0"

# shellcheck disable=SC2207
FILES=($(find "$ROOT/SwipeClean" -name '*.swift' | sort))
echo "▶ 待检查文件 ${#FILES[@]} 个 · SDK: $(basename "$SDK") · target: $TARGET"

case "$MODE" in
  parse)
    xcrun swiftc -parse -sdk "$SDK" -target "$TARGET" "${FILES[@]}"
    echo "✓ 语法解析通过"
    ;;
  typecheck)
    xcrun swiftc -typecheck -sdk "$SDK" -target "$TARGET" \
      -swift-version 5 \
      "${FILES[@]}"
    echo "✓ 语法 + 类型检查通过"
    ;;
  compile)
    OUT="$(mktemp -d)"
    xcrun swiftc -emit-object -sdk "$SDK" -target "$TARGET" \
      -swift-version 5 -module-name SwipeClean -whole-module-optimization \
      -o "$OUT/SwipeClean.o" \
      "${FILES[@]}"
    echo "✓ 代码生成通过（产物: $OUT/SwipeClean.o）"
    ;;
  *)
    echo "用法: $0 [parse|typecheck|compile]"
    exit 2
    ;;
esac
