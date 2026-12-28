#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${TINYASR_ROOT:-$HOME/AI/tinyasr}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-file-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
(cd "$ROOT" && cargo build --release --features c-api)
gzip -dc "$ROOT/models/en-ru-uk.tzf.gz" > "$WORK/model.tzf"
gzip -dc "$ROOT/models/silero_vad.onnx.gz" > "$WORK/vad.onnx"
if ! say -v Samantha -o "$WORK/speech.aiff" "Good morning. This is a test of audio transcription."; then
  say -o "$WORK/speech.aiff" "Good morning. This is a test of audio transcription."
fi
afconvert "$WORK/speech.aiff" "$WORK/stereo.wav" -f WAVE -d LEI16@44100 -c 2
mkdir -p "$WORK/Models"
for extra in tinylid.bin tinypar.tpar; do
  gzip -dc "$ROOT/models/$extra.gz" > "$WORK/Models/$extra"
done
xcrun clang -arch "$(uname -m)" -fobjc-arc -fblocks -I"$ROOT/include" \
  "$HERE/tests/file-transcription.m" "$HERE/src/file-transcription.m" \
  "$ROOT/target/release/libtinyasr.a" -framework Foundation -framework AVFoundation \
  -framework AudioToolbox -framework Security -framework CoreFoundation -lresolv -o "$WORK/test"
"$WORK/test" "$WORK/model.tzf" "$WORK/vad.onnx" "$WORK/stereo.wav"
