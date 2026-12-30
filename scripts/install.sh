#!/bin/zsh
# Builds the app, replaces /Applications/Dictation.app and launches it.
set -euo pipefail
cd "${0:A:h}/.."

scripts/build-app.sh

dest=/Applications/Dictation.app
if pgrep -xq Dictation; then
  osascript -e 'tell application id "com.ym.dictation" to quit' 2>/dev/null || true
  for _ in {1..20}; do pgrep -xq Dictation || break; sleep 0.25; done
  pkill -x Dictation 2>/dev/null || true
fi
rm -rf "$dest"
cp -Rc build/Dictation.app "$dest"
open "$dest"
echo "Installed and launched $dest"
