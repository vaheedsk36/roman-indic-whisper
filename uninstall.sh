#!/usr/bin/env bash
# Remove the roman-indic-whisper services. Leaves downloaded models in
# ~/.cache/whisper and Ollama models in place (delete manually if you want).
set -euo pipefail
UID_N="$(id -u)"
AGENTS="$HOME/Library/LaunchAgents"

for L in com.romanindic.whisper-server com.romanindic.translit-proxy; do
  launchctl bootout "gui/$UID_N/$L" 2>/dev/null || true
  rm -f "$AGENTS/$L.plist"
done
rm -rf "$HOME/.translit-proxy"

echo "Removed services and ~/.translit-proxy."
echo "Kept Whisper models in ~/.cache/whisper and the Ollama model (remove manually if desired)."
