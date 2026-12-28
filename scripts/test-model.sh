#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${TINYASR_ROOT:-$HOME/AI/tinyasr}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-model-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
(cd "$ROOT" && cargo build --release --features c-api)
gzip -dc "$ROOT/models/en-ru-uk.tzf.gz" > "$WORK/en-ru-uk.tzf"
gzip -dc "$ROOT/models/silero_vad.onnx.gz" > "$WORK/silero_vad.onnx"
xcrun clang -arch "$(uname -m)" -I"$ROOT/include" "$HERE/tests/model-smoke.c" \
  "$ROOT/target/release/libtinyasr.a" -framework Security -framework CoreFoundation -lresolv -o "$WORK/test"
"$WORK/test" "$WORK/en-ru-uk.tzf" "$WORK/silero_vad.onnx"
