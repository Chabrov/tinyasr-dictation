#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-history.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
xcrun clang -arch "$(uname -m)" -fobjc-arc -I"$HERE/src" "$HERE/src/history-store.m" "$HERE/tests/history-store.m" -framework Foundation -o "$WORK/test"
"$WORK/test"
