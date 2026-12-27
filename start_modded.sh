#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
BALATRO_DIR="$HOME/Library/Application Support/Steam/steamapps/common/Balatro"

# Restart coach overlay in background. -x matches the process name regardless
# of whether it was launched as ./balatro-coach or by absolute path.
pkill -x balatro-coach 2>/dev/null || true
sleep 0.3
if [[ ! -x "$DIR/balatro-coach" || "$DIR/BalatroCoach.swift" -nt "$DIR/balatro-coach" ]]; then
  "$DIR/run.sh" &
else
  "$DIR/balatro-coach" &
fi

# Launch Balatro with Lovely injector
echo "正在启动带插件的 Balatro..."
exec "$BALATRO_DIR/run_lovely_macos.sh"
