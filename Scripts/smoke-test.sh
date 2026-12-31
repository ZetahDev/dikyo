#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
say -v Mónica -o "$TMP/spanish.aiff" 'Hola, esta es una prueba de dictado local. Mi ciudad digital facilita la atención al ciudadano.'
say -v Samantha -o "$TMP/english.aiff" 'This is a local dictation test. The microphone only records when I start dictation.'
# Generate PCM silence with a WAV header; no network or microphone.
python3 - "$TMP/silence.wav" <<'PY'
import sys, wave
with wave.open(sys.argv[1], 'wb') as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000); w.writeframes(b'\0' * 64000)
PY
BIN=".build/release/ZetahDictate"
"$BIN" --transcribe "$TMP/spanish.aiff" es .assets | tee "$TMP/spanish.txt"
"$BIN" --transcribe "$TMP/english.aiff" en .assets | tee "$TMP/english.txt"
"$BIN" --transcribe "$TMP/silence.wav" es .assets | tee "$TMP/silence.txt"
grep -qi 'dictado local' "$TMP/spanish.txt"
grep -qi 'local dictation test' "$TMP/english.txt"
test -z "$(cat "$TMP/silence.txt")"
echo "ASR smoke tests passed"
