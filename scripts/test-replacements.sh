#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-replacements.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
xcrun clang -arch "$(uname -m)" -fobjc-arc -I"$HERE/src" "$HERE/src/replacements.m" "$HERE/tests/replacements.m" -framework Foundation -o "$WORK/test"
"$WORK/test"
