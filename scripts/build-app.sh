#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
usage() {
  printf 'Usage: bash scripts/build-app.sh [--universal]\n'
  printf '  (default)    app for the host architecture (or LOCAL_MONITOR_ARCH), from .build/direct[-<arch>]\n'
  printf '  --universal  arm64 + x86_64 app; also writes .build/universal/local-monitor-cli\n'
  printf 'LOCAL_MONITOR_ICON_PREVIEW=1 (or an existing .build/previews) also writes .build/previews/app-icon.png\n'
}
UNIVERSAL=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --universal) UNIVERSAL=1 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in arm64|x86_64) ;; *) printf 'Unsupported host architecture: %s\n' "$HOST_ARCH" >&2; exit 1 ;; esac
SDK="$(xcrun --show-sdk-path)"

# Fail unless FILE contains exactly the given architectures (order-insensitive).
require_archs() {
  local file="$1" actual expected
  shift
  actual="$(lipo -archs "$file" | tr ' ' '\n' | sed '/^$/d' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  expected="$(printf '%s\n' "$@" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
  if [ "$actual" != "$expected" ]; then
    printf '%s: expected architectures [%s], found [%s]\n' "$file" "$expected" "$actual" >&2
    exit 1
  fi
}

# App icon: draw the iconset with a small AppKit program (compiled into .build, never the
# source tree) and convert it with iconutil. Any failure stops the build.
ICON_WORK="$ROOT/.build/app-icon"
ICONSET="$ICON_WORK/AppIcon.iconset"
ICNS="$ICON_WORK/AppIcon.icns"
mkdir -p "$ICON_WORK/module-cache"
xcrun swiftc -swift-version 5 -O -parse-as-library -sdk "$SDK" -target "$HOST_ARCH-apple-macosx13.0" \
  -module-cache-path "$ICON_WORK/module-cache" -framework AppKit \
  "$ROOT/scripts/make-app-icon.swift" -o "$ICON_WORK/make-app-icon"
rm -rf "$ICONSET"
rm -f "$ICNS"
mkdir "$ICONSET"
"$ICON_WORK/make-app-icon" "$ICONSET"
iconutil -c icns "$ICONSET" -o "$ICNS"
PREVIEWS="$ROOT/.build/previews"
if [ "${LOCAL_MONITOR_ICON_PREVIEW:-}" = 1 ] || [ -d "$PREVIEWS" ]; then
  mkdir -p "$PREVIEWS"
  cp -f "$ICONSET/icon_256x256.png" "$PREVIEWS/app-icon.png"
  printf 'App icon preview: %s\n' "$PREVIEWS/app-icon.png"
fi

if [ "$UNIVERSAL" = 1 ]; then
  # Explicit architectures build into .build/direct-arm64 and .build/direct-x86_64.
  LOCAL_MONITOR_ARCH=arm64 bash "$ROOT/scripts/build-direct.sh"
  LOCAL_MONITOR_ARCH=x86_64 bash "$ROOT/scripts/build-direct.sh"
  UNIVERSAL_OUT="$ROOT/.build/universal"
  mkdir -p "$UNIVERSAL_OUT"
  for name in LocalMonitor local-monitor-cli; do
    require_archs "$ROOT/.build/direct-arm64/$name" arm64
    require_archs "$ROOT/.build/direct-x86_64/$name" x86_64
    rm -f "$UNIVERSAL_OUT/$name.partial"
    lipo -create "$ROOT/.build/direct-arm64/$name" "$ROOT/.build/direct-x86_64/$name" \
      -output "$UNIVERSAL_OUT/$name.partial"
    require_archs "$UNIVERSAL_OUT/$name.partial" arm64 x86_64
    mv -f "$UNIVERSAL_OUT/$name.partial" "$UNIVERSAL_OUT/$name"
  done
  printf 'Universal command line tool: %s\n' "$UNIVERSAL_OUT/local-monitor-cli"
  APP_EXECUTABLE="$UNIVERSAL_OUT/LocalMonitor"
  EXPECTED_ARCHS="arm64 x86_64"
else
  bash "$ROOT/scripts/build-direct.sh"
  # Same selection build-direct.sh just used (host architecture unless LOCAL_MONITOR_ARCH is set).
  source "$ROOT/scripts/direct-arch.sh"
  require_archs "$OUT/LocalMonitor" "$ARCH"
  APP_EXECUTABLE="$OUT/LocalMonitor"
  EXPECTED_ARCHS="$ARCH"
fi

# Assemble, strip, sign and verify the bundle in a staging directory, then replace
# dist/LocalMonitor.app. The UI strings are compiled into the executable; the bundle carries
# only the localized bundle names (Resources/*.lproj/InfoPlist.strings) and the icon.
if [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIconFile' "$ROOT/Resources/Info.plist")" != AppIcon ]; then
  printf 'Resources/Info.plist must set CFBundleIconFile to AppIcon\n' >&2
  exit 1
fi
mkdir -p "$ROOT/dist"
STAGE="$(mktemp -d "$ROOT/dist/.stage-XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
NEW="$STAGE/LocalMonitor.app"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources"
cp "$APP_EXECUTABLE" "$NEW/Contents/MacOS/LocalMonitor"
cp "$ROOT/Resources/Info.plist" "$NEW/Contents/Info.plist"
plutil -lint "$NEW/Contents/Info.plist"
for lproj in "$ROOT"/Resources/*.lproj; do
  plutil -lint "$lproj/InfoPlist.strings"
  mkdir "$NEW/Contents/Resources/$(basename "$lproj")"
  cp "$lproj/InfoPlist.strings" "$NEW/Contents/Resources/$(basename "$lproj")/InfoPlist.strings"
done
cp "$ICNS" "$NEW/Contents/Resources/AppIcon.icns"
strip -x "$NEW/Contents/MacOS/LocalMonitor"
# shellcheck disable=SC2086
require_archs "$NEW/Contents/MacOS/LocalMonitor" $EXPECTED_ARCHS
codesign --force --sign - "$NEW"
codesign --verify --strict --verbose=2 "$NEW"
rm -rf "$ROOT/dist/LocalMonitor.app"
mv "$NEW" "$ROOT/dist/LocalMonitor.app"
printf 'Built local ad-hoc signed app (%s): %s\n' "${EXPECTED_ARCHS// / + }" "$ROOT/dist/LocalMonitor.app"
