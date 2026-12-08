#!/usr/bin/env bash
#
# roman-indic-whisper installer (macOS).
# Sets up a local Whisper server + transliteration proxy that returns
# romanized Hinglish / Tenglish, for dictation and meeting-transcription apps.
#
# Usage:   ./install.sh
# Options (env vars):
#   WHISPER_MODEL=large-v3-q5_0     # or large-v3-turbo-q5_0 (faster, weaker Telugu)
#   WHISPER_PORT=8080  PROXY_PORT=8090  OLLAMA_MODEL=llama3.2:3b
#
set -euo pipefail

WHISPER_MODEL="${WHISPER_MODEL:-large-v3-q5_0}"
WHISPER_PORT="${WHISPER_PORT:-8080}"
PROXY_PORT="${PROXY_PORT:-8090}"
OLLAMA_MODEL="${OLLAMA_MODEL:-llama3.2:3b}"

MODEL_DIR="$HOME/.cache/whisper"
PROXY_DIR="$HOME/.translit-proxy"
AGENTS="$HOME/Library/LaunchAgents"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UID_N="$(id -u)"

c()   { printf "\033[1;36m==>\033[0m %s\n" "$*"; }
warn(){ printf "\033[1;33m!  \033[0m %s\n" "$*"; }
die() { printf "\033[1;31mERROR:\033[0m %s\n" "$*" >&2; exit 1; }

[ "$(uname)" = "Darwin" ] || die "macOS only."
command -v brew >/dev/null || die "Homebrew is required. See https://brew.sh"
BREW="$(brew --prefix)"

c "Installing dependencies (whisper-cpp, ffmpeg, ollama)…"
for pkg in whisper-cpp ffmpeg ollama; do
  brew list "$pkg" >/dev/null 2>&1 || brew install "$pkg"
done
command -v python3 >/dev/null || brew install python
WHISPER_SERVER="$BREW/bin/whisper-server"
[ -x "$WHISPER_SERVER" ] || die "whisper-server not found at $WHISPER_SERVER"

c "Ensuring Ollama is running and pulling $OLLAMA_MODEL (for natural Hindi→Hinglish)…"
if ! curl -s -o /dev/null "http://127.0.0.1:11434/" 2>/dev/null; then
  nohup ollama serve >/tmp/ollama.log 2>&1 & sleep 3
fi
ollama list 2>/dev/null | grep -q "${OLLAMA_MODEL%%:*}" || ollama pull "$OLLAMA_MODEL"

c "Downloading Whisper model ggml-$WHISPER_MODEL.bin (if missing)…"
mkdir -p "$MODEL_DIR"
MODEL_FILE="$MODEL_DIR/ggml-$WHISPER_MODEL.bin"
if [ ! -f "$MODEL_FILE" ]; then
  curl -L --fail --progress-bar -o "$MODEL_FILE.part" \
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-$WHISPER_MODEL.bin"
  [ "$(head -c 4 "$MODEL_FILE.part")" = "lmgg" ] || die "Downloaded model looks corrupt."
  mv "$MODEL_FILE.part" "$MODEL_FILE"
fi

c "Setting up transliteration proxy at $PROXY_DIR…"
mkdir -p "$PROXY_DIR"
cp "$REPO_DIR/proxy/translit_proxy.py" "$PROXY_DIR/proxy.py"
[ -d "$PROXY_DIR/venv" ] || python3 -m venv "$PROXY_DIR/venv"
"$PROXY_DIR/venv/bin/pip" install --quiet --upgrade pip
"$PROXY_DIR/venv/bin/pip" install --quiet indic-transliteration

c "Installing LaunchAgents…"
mkdir -p "$AGENTS"

cat > "$AGENTS/com.romanindic.whisper-server.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.romanindic.whisper-server</string>
  <key>ProgramArguments</key><array>
    <string>$WHISPER_SERVER</string>
    <string>-m</string><string>$MODEL_FILE</string>
    <string>--host</string><string>127.0.0.1</string>
    <string>--port</string><string>$WHISPER_PORT</string>
    <string>--inference-path</string><string>/audio/transcriptions</string>
    <string>-l</string><string>auto</string>
    <string>--convert</string><string>--tmp-dir</string><string>/tmp</string>
  </array>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>$BREW/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>/tmp/roman-indic-whisper-server.log</string>
  <key>StandardErrorPath</key><string>/tmp/roman-indic-whisper-server.log</string>
</dict></plist>
PLIST

cat > "$AGENTS/com.romanindic.translit-proxy.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.romanindic.translit-proxy</string>
  <key>ProgramArguments</key><array>
    <string>$PROXY_DIR/venv/bin/python</string>
    <string>$PROXY_DIR/proxy.py</string>
  </array>
  <key>EnvironmentVariables</key><dict>
    <key>WHISPER_URL</key><string>http://127.0.0.1:$WHISPER_PORT</string>
    <key>PROXY_PORT</key><string>$PROXY_PORT</string>
    <key>OLLAMA_MODEL</key><string>$OLLAMA_MODEL</string>
  </dict>
  <key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>/tmp/roman-indic-translit-proxy.log</string>
  <key>StandardErrorPath</key><string>/tmp/roman-indic-translit-proxy.log</string>
</dict></plist>
PLIST

for L in com.romanindic.whisper-server com.romanindic.translit-proxy; do
  launchctl bootout "gui/$UID_N/$L" 2>/dev/null || true
  launchctl bootstrap "gui/$UID_N" "$AGENTS/$L.plist"
done

c "Waiting for services…"; sleep 6
ws=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:$WHISPER_PORT/" 2>/dev/null || echo 000)
px=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:$PROXY_PORT/"  2>/dev/null || echo 000)
[ "$ws" = "200" ] && c "whisper-server  :$WHISPER_PORT  OK" || warn "whisper-server not responding (see /tmp/roman-indic-whisper-server.log)"
[ "$px" = "200" ] && c "translit-proxy  :$PROXY_PORT  OK" || warn "translit-proxy not responding (see /tmp/roman-indic-translit-proxy.log)"

cat <<DONE

$(c "Done. Point any OpenAI-compatible transcription client at the proxy:")

    http://127.0.0.1:$PROXY_PORT        (returns romanized Hinglish / Tenglish)

  FreeFlow (dictation):  Settings → set "Transcription API URL" to the proxy URL,
                         turn OFF realtime streaming and LLM cleanup.
  OpenOats (meetings):   Settings → AI → Transcription backend = Custom server,
                         Address = http://127.0.0.1:$PROXY_PORT
  Any app / curl:        POST audio to http://127.0.0.1:$PROXY_PORT/audio/transcriptions

  Native script instead of Roman?  Point the app at the whisper server directly
  (http://127.0.0.1:$WHISPER_PORT).  Uninstall:  ./uninstall.sh
DONE
