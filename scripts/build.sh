#!/bin/bash
# Сборка и безопасное обновление локальной версии TinyASR Dictation.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${TINYASR_ROOT:-$HOME/AI/tinyasr}"
MODELS="${TINYASR_MODELS:-$HOME/AI/tinyasr-cli}"
DEST="${TINYASR_DEST:-$HOME/AI/tinyasr-dictation}"
APP="$DEST/TinyASR Dictation.app"

if [[ "$(uname -m)" != x86_64 ]]; then
  echo "Эта сборка пока проверяется на Intel Mac." >&2; exit 1
fi
if pgrep -f '/TinyASR Dictation.app/Contents/MacOS/TinyASRDictation' >/dev/null 2>&1; then
  echo "Выйдите из приложения через меню ASR, затем повторите сборку." >&2; exit 1
fi
for f in "$ROOT/include/tinyasr.h" "$ROOT/target/release/libtinyasr.a" "$MODELS/en-ru-uk.tzf" "$MODELS/silero_vad.onnx"; do
  [[ -s "$f" ]] || { echo "Не найден файл: $f" >&2; exit 1; }
done
mkdir -p "$DEST"
BUILD="$(mktemp -d "$DEST/.build.XXXXXX")"
trap 'rm -rf "$BUILD"' EXIT
BUNDLE="$BUILD/TinyASR Dictation.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources" "$BUILD/TinyASR.iconset"
mkdir -p "$BUNDLE/Contents/Resources/Models"
cp "$MODELS/en-ru-uk.tzf" "$MODELS/silero_vad.onnx" "$BUNDLE/Contents/Resources/Models/"
for extra in tinylid.bin tinypar.tpar; do
  gzip -dc "$ROOT/models/$extra.gz" > "$BUNDLE/Contents/Resources/Models/$extra"
done
cp "$HERE/resources/Info.plist" "$BUNDLE/Contents/Info.plist"
for size in 16 32 128 256 512; do
  /usr/bin/sips -z "$size" "$size" "$HERE/resources/icon.png" --out "$BUILD/TinyASR.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size*2))
  /usr/bin/sips -z "$double" "$double" "$HERE/resources/icon.png" --out "$BUILD/TinyASR.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$BUILD/TinyASR.iconset" -o "$BUNDLE/Contents/Resources/TinyASR.icns"

echo "Сборка TinyASR Dictation..."
xcrun clang -arch x86_64 -O2 -fobjc-arc -fblocks \
  -I"$ROOT/include" "$HERE/src/main.m" "$HERE/src/file-transcription.m" "$HERE/src/replacements.m" "$HERE/src/history-store.m" "$ROOT/target/release/libtinyasr.a" \
  -framework Cocoa -framework UniformTypeIdentifiers -framework AVFoundation -framework AudioToolbox -framework AudioUnit \
  -framework CoreAudio -framework ServiceManagement -framework Carbon -framework ApplicationServices \
  -framework QuartzCore -framework Security -framework CoreFoundation -lresolv \
  -o "$BUNDLE/Contents/MacOS/TinyASRDictation"
plutil -lint "$BUNDLE/Contents/Info.plist"
SIGN_ID="${TINYASR_SIGN_ID:-}"
if [[ -z "$SIGN_ID" && -r "$DEST/signing-identity.txt" ]]; then
  SIGN_ID="$(tr -d '[:space:]' < "$DEST/signing-identity.txt")"
fi
if [[ -n "$SIGN_ID" ]]; then
  if ! security find-identity -v -p codesigning | grep -Fq "$SIGN_ID"; then
    echo "Настроенный сертификат подписи недоступен. Старая версия не изменена." >&2; exit 1
  fi
  echo "Подписание постоянным локальным сертификатом..."
  codesign --force --sign "$SIGN_ID" --timestamp=none "$BUNDLE"
else
  echo "Локальный сертификат не настроен: временная подпись ad-hoc."
  codesign --force --sign - "$BUNDLE"
fi
codesign --verify --strict --verbose=2 "$BUNDLE"
if [[ -e "$APP" ]]; then
  if [[ -n "$SIGN_ID" ]]; then
    OLD_DR="$(codesign -d -r- "$APP" 2>&1 | sed -n '/designated =>/p')"
    NEW_DR="$(codesign -d -r- "$BUNDLE" 2>&1 | sed -n '/designated =>/p')"
    if [[ -z "$OLD_DR" || -z "$NEW_DR" || "$OLD_DR" != "$NEW_DR" ]]; then
      echo "Идентичность подписи изменилась. Установка остановлена; старая версия сохранена." >&2
      echo "Старая подпись: $OLD_DR"
      echo "Новая подпись: $NEW_DR"
      exit 1
    fi
    echo "Идентичность подписи совпадает с текущей версией."
  fi
  BACKUP="$DEST/TinyASR Dictation.app.backup-$(date +%Y%m%d-%H%M%S)"
  mv "$APP" "$BACKUP"
  if ! mv "$BUNDLE" "$APP"; then mv "$BACKUP" "$APP"; exit 1; fi
  echo "Резервная копия: $BACKUP"
else
  mv "$BUNDLE" "$APP"
fi
cp "$HERE/src/main.m" "$DEST/main.m"
echo "Установлено: $APP"
open "$APP"
