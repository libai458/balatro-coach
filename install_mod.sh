#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
MOD_DIR="$HOME/Library/Application Support/Balatro/Mods/BalatroCoach"

mkdir -p "$MOD_DIR"
cp "$DIR/lovely.toml" "$MOD_DIR/lovely.toml"
cp "$DIR/coach.lua" "$MOD_DIR/coach.lua"

echo "已安装 BalatroCoach 插件到：$MOD_DIR"
echo "提示：请使用 Lovely 启动脚本运行 Balatro（或直接运行 ./start_modded.sh）。"
