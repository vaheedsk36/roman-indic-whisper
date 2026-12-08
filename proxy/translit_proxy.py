#!/usr/bin/env python3
"""Transliteration proxy for local Whisper — romanized Hinglish / Tenglish output.

It sits in front of a whisper.cpp server and romanizes Indic-script transcripts:

    app -> :PROXY_PORT (this) -> whisper-server -> native-script text
         -> romanize  -> Roman-script (Hinglish / Tenglish) -> back to app

Routing by script:
  * Pure Hindi (+English)  -> Ollama LLM (natural Hinglish, English preserved)
  * Telugu / mixed scripts -> indic-transliteration per script-run (deterministic)
  * Pure English / other   -> passed through untouched

It also rewrites a hardcoded `language=en` form field to `auto` so clients that
pin English don't force-transcribe Hindi/Telugu as English.

Config via environment variables (all optional):
  WHISPER_URL   (default http://127.0.0.1:8080)
  OLLAMA_URL    (default http://127.0.0.1:11434/api/generate)
  OLLAMA_MODEL  (default llama3.2:3b)
  PROXY_HOST    (default 127.0.0.1)
  PROXY_PORT    (default 8090)

Exposes the one path whisper.cpp serves (/audio/transcriptions) but is tolerant
of any client URL (/, /v1/audio/transcriptions, ...).
"""
import json
import os
import re
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

WHISPER = os.environ.get("WHISPER_URL", "http://127.0.0.1:8080")
OLLAMA = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434/api/generate")
OLLAMA_MODEL = os.environ.get("OLLAMA_MODEL", "llama3.2:3b")
LISTEN = (os.environ.get("PROXY_HOST", "127.0.0.1"), int(os.environ.get("PROXY_PORT", "8090")))

try:
    from indic_transliteration import sanscript
    from indic_transliteration.sanscript import transliterate
    _HAVE_RULE = True
except Exception:
    _HAVE_RULE = False

# Supported scripts: (key, unicode_lo, unicode_hi, sanscript scheme, pre-normalization map).
# Hindi (Devanagari) is romanized by LLM for natural Hinglish; the Dravidian
# scripts romanize cleanly by rule (ITRANS). The pre-normalization maps patch a
# few glyphs the library leaves untransliterated (Tamil alveolar na; Malayalam
# chillu letters).
_SCRIPTS = [
    ("deva", 0x0900, 0x097F, "DEVANAGARI", {}),                  # Hindi / Marathi
    ("telu", 0x0C00, 0x0C7F, "TELUGU", {}),                      # Telugu
    ("knda", 0x0C80, 0x0CFF, "KANNADA", {}),                     # Kannada
    ("taml", 0x0B80, 0x0BFF, "TAMIL", {"ன": "ந"}),              # Tamil
    ("mlym", 0x0D00, 0x0D7F, "MALAYALAM",                        # Malayalam
        {"ൺ": "ണ്", "ൻ": "ന്", "ർ": "ര്", "ൽ": "ല്", "ൾ": "ള്", "ൿ": "ക്"}),
]
_SCHEME = {k: getattr(sanscript, s) for k, _, _, s, _ in _SCRIPTS} if _HAVE_RULE else {}
_PRENORM = {k: m for k, _, _, _, m in _SCRIPTS}
_INDIC = re.compile("[" + "".join(f"{chr(lo)}-{chr(hi)}" for _, lo, hi, _, _ in _SCRIPTS) + "]")


def _script_of(ch):
    o = ord(ch)
    for k, lo, hi, _, _ in _SCRIPTS:
        if lo <= o <= hi:
            return k
    return "other"

LLM_PROMPT = (
    "You transliterate Hindi text into Roman script (Hinglish). "
    "Convert Hindi/Devanagari words to how Indians type them in Roman letters (phonetic). "
    "Keep English words exactly as they are. Do NOT translate the meaning. "
    "Do NOT add any commentary, labels, or quotes. Output ONLY the converted line.\n\nText: "
)


def llm_romanize(text):
    body = json.dumps({
        "model": OLLAMA_MODEL,
        "prompt": LLM_PROMPT + text,
        "stream": False,
        "options": {"temperature": 0},
    }).encode()
    req = urllib.request.Request(OLLAMA, data=body, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        out = json.loads(r.read()).get("response", "").strip()
    out = re.sub(r"^(here('s| is).*?:|output:|text:|hinglish:)\s*", "", out, flags=re.I).strip()
    return out or text


def rule_romanize(run, key):
    if not _HAVE_RULE:
        return run
    for a, b in _PRENORM[key].items():
        run = run.replace(a, b)
    return transliterate(run, _SCHEME[key], sanscript.ITRANS)


def _script_runs(text):
    cur, buf = None, []
    for ch in text:
        k = _script_of(ch)
        if k == "other" and ch.strip() == "" and cur is not None:
            buf.append(ch)
            continue
        if k != cur and buf:
            yield cur, "".join(buf)
            buf = []
        cur = k
        buf.append(ch)
    if buf:
        yield cur, "".join(buf)


def romanize(text):
    if not text or not text.strip() or not _INDIC.search(text):
        return text
    present = {_script_of(c) for c in text} - {"other"}
    # Pure Hindi (+English) -> LLM gives the most natural Hinglish.
    if present == {"deva"}:
        try:
            return llm_romanize(text)
        except Exception:
            return rule_romanize(text, "deva")
    # Dravidian scripts, or mixed scripts -> deterministic per script-run.
    out = []
    for k, run in _script_runs(text):
        out.append(rule_romanize(run, k) if k != "other" else run)
    return "".join(out)


def transform(payload):
    if isinstance(payload.get("text"), str):
        payload["text"] = romanize(payload["text"])
    for seg in payload.get("segments") or []:
        if isinstance(seg, dict) and isinstance(seg.get("text"), str):
            seg["text"] = romanize(seg["text"])
    return payload


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):  # quiet (never log audio bytes)
        pass

    def _proxy(self):
        length = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(length) if length else b""
        if self.command == "POST" and raw:
            raw = raw.replace(b'name="language"\r\n\r\nen\r\n',
                              b'name="language"\r\n\r\nauto\r\n')
        upstream = WHISPER + ("/audio/transcriptions" if self.command == "POST" else "/")
        headers = {k: v for k, v in self.headers.items()
                   if k.lower() not in ("host", "content-length")}
        if raw:
            headers["Content-Length"] = str(len(raw))
        fwd = urllib.request.Request(upstream, data=raw if raw else None,
                                     headers=headers, method=self.command)
        try:
            with urllib.request.urlopen(fwd, timeout=300) as r:
                status, ctype, body = r.status, r.headers.get("Content-Type", ""), r.read()
        except urllib.error.HTTPError as e:
            status, ctype, body = e.code, e.headers.get("Content-Type", ""), e.read()
        except Exception as e:
            self.send_response(502)
            self.end_headers()
            self.wfile.write(str(e).encode())
            return
        if "application/json" in ctype:
            try:
                body = json.dumps(transform(json.loads(body))).encode()
            except Exception:
                pass
        self.send_response(status)
        self.send_header("Content-Type", ctype or "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_POST = _proxy
    do_GET = _proxy


if __name__ == "__main__":
    print(f"translit-proxy {LISTEN[0]}:{LISTEN[1]} -> {WHISPER} "
          f"(ollama={OLLAMA_MODEL}, rule={_HAVE_RULE})", flush=True)
    ThreadingHTTPServer(LISTEN, Handler).serve_forever()
