#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${TINYASR_ROOT:-$HOME/AI/tinyasr}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
xcrun clang -arch "$(uname -m)" -fobjc-arc -fblocks -I"$ROOT/include" \
  "$HERE/tests/permission-guide.m" "$HERE/src/file-transcription.m" "$HERE/src/replacements.m" "$HERE/src/history-store.m" "$ROOT/target/release/libtinyasr.a" \
  -framework Cocoa -framework UniformTypeIdentifiers -framework AVFoundation -framework AudioToolbox -framework AudioUnit \
  -framework CoreAudio -framework ServiceManagement -framework Carbon -framework ApplicationServices \
  -framework QuartzCore -framework Security -framework CoreFoundation -lresolv -o "$WORK/test"
"$WORK/test"
