#!/bin/bash
# Создание переносимого образа для Intel или обеих архитектур macOS.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="${TINYASR_ROOT:-$HOME/AI/tinyasr}"
OUT="${TINYASR_OUTPUT:-$HERE/dist}"
REV=39021c5372df3d311c9968583c60331e03ab097b
SIGN_ID="${TINYASR_DEVELOPER_ID:-}"
ARCH="${TINYASR_ARCH:-intel}"

case "$ARCH" in
  intel)
    [[ "$(uname -m)" == x86_64 ]] || { echo "Для сборки Intel запустите скрипт на Intel Mac или выберите universal." >&2; exit 1; }
    LABEL=Intel ;;
  universal)
    [[ "$(uname -m)" == x86_64 || "$(uname -m)" == arm64 ]] || { echo "Нужен Mac." >&2; exit 1; }
    LABEL=Universal ;;
  *) echo "TINYASR_ARCH должен быть intel или universal." >&2; exit 1 ;;
esac
[[ "$(git -C "$ROOT" rev-parse HEAD)" == "$REV" ]] || { echo "Нужна проверенная ревизия TinyASR: $REV" >&2; exit 1; }
git -C "$ROOT" diff --quiet && git -C "$ROOT" diff --cached --quiet || { echo "Исходники TinyASR изменены." >&2; exit 1; }
git -C "$HERE" diff --quiet && git -C "$HERE" diff --cached --quiet || { echo "Сначала сохраните изменения приложения в Git." >&2; exit 1; }
for f in include/tinyasr.h models/en-ru-uk.tzf.gz models/silero_vad.onnx.gz; do
  [[ -s "$ROOT/$f" ]] || { echo "Нет файла $ROOT/$f" >&2; exit 1; }
done
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$HERE/resources/Info.plist")"
COMMIT="$(git -C "$HERE" rev-parse --short HEAD)"
mkdir -p "$OUT"
IMAGE="$OUT/TinyASR-Dictation-$VERSION-$LABEL-$COMMIT.dmg"
[[ ! -e "$IMAGE" ]] || { echo "Образ уже существует: $IMAGE" >&2; exit 1; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tinyasr-dmg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/volume"
APP="$STAGE/TinyASR Dictation.app"
RES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$RES/Models" "$RES/Licenses" "$WORK/icon/TinyASR.iconset" "$STAGE/Sources"

cp "$HERE/resources/Info.plist" "$APP/Contents/Info.plist"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$HERE/resources/icon.png" --out "$WORK/icon/TinyASR.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size*2))
  sips -z "$double" "$double" "$HERE/resources/icon.png" --out "$WORK/icon/TinyASR.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/icon/TinyASR.iconset" -o "$RES/TinyASR.icns"
gzip -dc "$ROOT/models/en-ru-uk.tzf.gz" > "$RES/Models/en-ru-uk.tzf"
for extra in tinylid.bin tinypar.tpar; do
  gzip -dc "$ROOT/models/$extra.gz" > "$RES/Models/$extra"
done
gzip -dc "$ROOT/models/silero_vad.onnx.gz" > "$RES/Models/silero_vad.onnx"
cp "$HERE/LICENSE" "$RES/Licenses/Application-GPL.txt"
cp "$ROOT/LICENSE" "$RES/Licenses/TinyASR-GPL.txt"
cp "$HERE/licenses/Silero-VAD-MIT.txt" "$RES/Licenses/"
cp "$HERE/THIRD_PARTY_NOTICES.md" "$RES/Licenses/"

compile_app() {
  local cpu="$1" library="$2" output="$3"
  xcrun clang -arch "$cpu" -mmacosx-version-min=14.0 -O2 -fobjc-arc -fblocks \
    -I"$ROOT/include" "$HERE/src/main.m" "$HERE/src/file-transcription.m" "$HERE/src/replacements.m" "$HERE/src/history-store.m" "$library" \
    -framework Cocoa -framework UniformTypeIdentifiers -framework AVFoundation -framework AudioToolbox -framework AudioUnit \
    -framework CoreAudio -framework ServiceManagement -framework Carbon -framework ApplicationServices \
    -framework QuartzCore -framework Security -framework CoreFoundation -lresolv -o "$output"
}
EXEC="$APP/Contents/MacOS/TinyASRDictation"
if [[ "$ARCH" == intel ]]; then
  (cd "$ROOT" && MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --release --features c-api)
  compile_app x86_64 "$ROOT/target/release/libtinyasr.a" "$EXEC"
else
  for target in x86_64-apple-darwin aarch64-apple-darwin; do
    (cd "$ROOT" && MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --release --features c-api --target "$target")
  done
  compile_app x86_64 "$ROOT/target/x86_64-apple-darwin/release/libtinyasr.a" "$WORK/app-x86_64"
  compile_app arm64 "$ROOT/target/aarch64-apple-darwin/release/libtinyasr.a" "$WORK/app-arm64"
  lipo -create "$WORK/app-x86_64" "$WORK/app-arm64" -output "$EXEC"
  lipo "$EXEC" -verify_arch x86_64 arm64
fi
# Удаляем отладочную карту с локальными путями перед подписью.
xcrun strip -S -x "$EXEC"
if LC_ALL=C grep -aFq "$HOME/" "$EXEC"; then
  echo "В исполняемом файле остался локальный путь." >&2; exit 1
fi
plutil -lint "$APP/Contents/Info.plist"
if [[ -n "$SIGN_ID" ]]; then
  codesign --force --options runtime --entitlements "$HERE/resources/Entitlements.plist" --timestamp --sign "$SIGN_ID" "$APP"
else
  codesign --force --options runtime --entitlements "$HERE/resources/Entitlements.plist" --sign - "$APP"
  echo "Временная подпись ad-hoc. Для первого запуска может потребоваться разрешение в настройках macOS."
fi
codesign --verify --strict --verbose=2 "$APP"

# Исходники соответствуют ревизиям, из которых собрана программа.
git -C "$HERE" archive --format=tar.gz --prefix=tinyasr-dictation/ HEAD > "$STAGE/Sources/tinyasr-dictation-source.tar.gz"
git -C "$ROOT" archive --format=tar.gz --prefix=tinyasr/ "$REV" \
  Cargo.toml LICENSE README.md src include models/en-ru-uk.tzf.gz models/silero_vad.onnx.gz models/tinylid.bin.gz models/tinypar.tpar.gz \
  > "$STAGE/Sources/tinyasr-source.tar.gz"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Установка.txt" <<'EOF'
Перетащите TinyASR Dictation в папку Applications (Программы).
Запустите приложение и разрешите доступ к микрофону.
Для автовставки разрешите универсальный доступ в системных настройках macOS.
Для начала и окончания диктовки нажимайте ⌥ Space. В настройках можно выбрать режим удержания и другое сочетание, например ⌥D.
Исходники и лицензии находятся в папке Sources и в ресурсах приложения.
EOF
hdiutil create -quiet -volname "TinyASR Dictation" -srcfolder "$STAGE" -format UDZO "$WORK/image.dmg"
hdiutil verify -quiet "$WORK/image.dmg"
mv "$WORK/image.dmg" "$IMAGE"
echo "Готово: $IMAGE"
