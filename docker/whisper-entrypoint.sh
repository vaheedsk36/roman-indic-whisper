#!/bin/sh
set -e
MODEL="${WHISPER_MODEL:-large-v3-q5_0}"
F="/models/ggml-${MODEL}.bin"
if [ ! -f "$F" ]; then
  echo "Downloading ggml-${MODEL}.bin ..."
  curl -L --fail -o "$F.part" \
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-${MODEL}.bin"
  [ "$(head -c 4 "$F.part")" = "lmgg" ] || { echo "model download corrupt"; exit 1; }
  mv "$F.part" "$F"
fi
exec whisper-server -m "$F" --host 0.0.0.0 --port 8080 \
  --inference-path /audio/transcriptions -l auto --convert --tmp-dir /tmp
