# roman-indic-whisper

**Local, private, free speech-to-text that outputs Roman-script Hinglish, Tenglish & more** — Hindi plus the major South-Indian languages (Telugu, Kannada, Tamil, Malayalam) romanized automatically, for dictation and meeting transcription. Runs natively on macOS, or on **any OS via Docker**. Nothing leaves your machine.

Whisper transcribes Indian languages in their native script (Hindi → देवनागरी, Telugu → తెలుగు). This stack puts a small **transliteration proxy** in front of a local [whisper.cpp](https://github.com/ggerganov/whisper.cpp) server so you get back natural Roman text like *"Bhai kal meeting mein hum ye feature deploy karenge"* instead.

It works with any OpenAI-compatible transcription client — built and tuned against **[FreeFlow](https://github.com/zachlatta/freeflow)** (dictation) and **[OpenOats](https://github.com/yazinsai/OpenOats)** (meeting recorder).

![roman-indic-whisper architecture](assets/architecture.svg)

---

## How it works

```mermaid
flowchart LR
    A["Your app<br/><small>FreeFlow · OpenOats · curl</small>"] -->|audio| P["translit-proxy<br/>:8090"]
    P -->|audio| W["whisper.cpp server<br/>:8080 · auto-detect · ffmpeg"]
    W -. native script .-> P
    P -. Roman text .-> A
    P ==>|"Hindi (+English)"| L["Ollama LLM<br/><small>natural Hinglish</small>"]
    P ==>|"Telugu·Kannada·Tamil·Malayalam"| R["indic-transliteration<br/><small>per script-run</small>"]
    P ==>|"English / other"| E["passthrough"]
    style P fill:#16a34a,stroke:#0f5132,color:#fff
    style W fill:#4f46e5,stroke:#312e81,color:#fff
    style A fill:#334155,stroke:#1e293b,color:#fff
```

The proxy also rewrites a hardcoded `language=en` field to `auto`, so clients that pin English don't force-transcribe Hindi/Telugu as garbage. The whisper server runs with `--convert` (ffmpeg) so it accepts any audio format (m4a, mp3, wav, …).

## Supported languages

| Language | Script | Romanizer | Quality |
|---|---|---|---|
| Hindi (Hinglish) | Devanagari | Ollama LLM | natural, English preserved |
| Telugu (Tenglish) | Telugu | rule-based | clean |
| Kannada | Kannada | rule-based | clean |
| Tamil | Tamil | rule-based | clean |
| Malayalam | Malayalam | rule-based | good (minor diacritics) |
| English / other | Latin | passthrough | unchanged |

Mixed scripts in one line are handled per script-run (e.g. Hindi + English + Telugu each romanized correctly). Adding more Indic scripts (Bengali, Gujarati, Marathi, Punjabi, Odia) is a one-line entry in `_SCRIPTS` inside [`proxy/translit_proxy.py`](proxy/translit_proxy.py).

## Requirements

- **macOS** (native install) — Apple Silicon or Intel, [Homebrew](https://brew.sh); uses the Metal GPU.
- **Any OS** (Linux / Windows / macOS) via **Docker** — see [Run anywhere](#run-anywhere-docker).

### Minimum system requirements

|  | Minimum | Recommended |
|---|---|---|
| **RAM** | 8 GB | 16 GB (Whisper ~1.5 GB + Ollama ~2–3 GB load together during romanization) |
| **Free disk** | ~4 GB | 6 GB+ (Whisper model 0.5–1.1 GB + Ollama `llama3.2:3b` ~2 GB + build cache) |
| **CPU** | 64-bit, 4 cores | Apple Silicon (M1+) or modern multi-core x86-64 |
| **GPU** | none (CPU works) | Apple Metal (M1+) or NVIDIA CUDA — needed for near-real-time dictation |
| **OS** | macOS 12+ **or** Docker Engine 20.10+ / Compose v2 | macOS 14+ / recent Linux |

Notes:
- On **8 GB RAM or an older/Intel CPU**, use the faster, lighter model: `WHISPER_MODEL=large-v3-turbo-q5_0` (≈0.7 GB RAM, much faster — weaker on low-resource languages like Telugu).
- `large-v3` on a CPU-only machine works but is slow; a GPU (Metal/CUDA) is strongly recommended for live dictation.
- The client apps have their own needs — e.g. **OpenOats** requires macOS 13+ for system-audio capture.

## Install (macOS, native)

```bash
git clone https://github.com/vaheedsk36/roman-indic-whisper.git
cd roman-indic-whisper
./install.sh
```

The installer brews `whisper-cpp`, `ffmpeg`, `ollama`; pulls the `llama3.2:3b` and Whisper models; sets up the proxy; and installs two LaunchAgents that auto-start at login:

| Service | Port | What |
|---|---|---|
| `com.romanindic.whisper-server` | `8080` | whisper.cpp, auto-detect language, ffmpeg convert |
| `com.romanindic.translit-proxy` | `8090` | romanizes the output → **point your apps here** |

**Options** (env vars):

```bash
# Faster but weaker on low-resource languages like Telugu:
WHISPER_MODEL=large-v3-turbo-q5_0 ./install.sh
# Custom ports / summary model:
WHISPER_PORT=8080 PROXY_PORT=8090 OLLAMA_MODEL=llama3.2:3b ./install.sh
```

## Run anywhere (Docker)

Works on Linux, Windows, and macOS — no Homebrew, no launchd:

```bash
docker compose up -d --build
docker compose exec ollama ollama pull llama3.2:3b     # one-time, for Hindi→Hinglish
```

The proxy is then at `http://localhost:8090`. Override the model with
`WHISPER_MODEL=large-v3-turbo-q5_0 docker compose up -d --build`.

Notes:
- Docker can't use Apple's Metal GPU, so **on macOS prefer the native `./install.sh`** (much faster). Docker is ideal for Linux/Windows.
- For an NVIDIA GPU on Linux, uncomment the `deploy:` blocks in `docker-compose.yml` (requires `nvidia-container-toolkit`); otherwise it runs on CPU.

## Point your apps at the proxy

- **FreeFlow** — Settings → *Transcription API URL* = `http://127.0.0.1:8090`. Turn **off** realtime streaming and LLM cleanup for raw, verbatim dictation.
- **OpenOats** — Settings → AI → *Transcription backend* = **Custom server**, Address = `http://127.0.0.1:8090`.
- **Anything else / curl**:
  ```bash
  curl http://127.0.0.1:8090/audio/transcriptions \
    -F file=@meeting.m4a -F response_format=json
  ```

Want **native script** instead of Roman? Point the app at the whisper server directly (`http://127.0.0.1:8080`).

## Limitations (be realistic)

- Whisper detects **one language per audio window**, so meetings that genuinely switch Hindi ↔ Telugu mid-sentence will have rough patches. This is an ASR limitation, not fixable in the proxy.
- **Telugu** accuracy from vanilla Whisper is mediocre even with `large-v3`. Hindi/Hinglish is strong. If you need production-grade Telugu code-switching, a purpose-built Indian-language ASR (e.g. a cloud service) will beat this — at the cost of privacy/price.
- Hindi romanization uses a 3B LLM: natural but occasionally imperfect on unusual words.

## Uninstall

```bash
./uninstall.sh      # removes services + ~/.translit-proxy (keeps downloaded models)
```

## License

MIT — see [LICENSE](LICENSE). Not affiliated with FreeFlow, OpenOats, or whisper.cpp.
