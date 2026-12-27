#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$DIR/balatro-coach"

if [[ ! -x "$BIN" || "$DIR/BalatroCoach.swift" -nt "$BIN" ]]; then
  echo "正在编译 Balatro 军师..."
  swiftc -O \
    "$DIR/BalatroCoach.swift" \
    -framework AppKit \
    -framework Carbon \
    -framework CoreGraphics \
    -o "$BIN"
  echo "编译完成：$BIN"
fi

echo "启动 Balatro 军师（默认 ⌥W 问 AI，⌥E 显示/隐藏浮窗）..."
exec "$BIN"
