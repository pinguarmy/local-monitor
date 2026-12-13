#!/bin/bash
# Installs dist/LocalMonitor.app into ~/Applications. The copy it replaces is kept in
# .build/previous-installed-app until the next install replaces that too.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
source_app="$ROOT/dist/LocalMonitor.app"
target="$HOME/Applications/LocalMonitor.app"
backup="$ROOT/.build/previous-installed-app/LocalMonitor.app"
bundle_id() { /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist"; }

codesign --verify --strict "$source_app"
if pgrep -x LocalMonitor >/dev/null; then
  echo 'LocalMonitor is running. Quit it before installing; no process was stopped.' >&2
  exit 1
fi
if [ -L "$target" ] || { [ -e "$target" ] && [ "$(bundle_id "$target")" != "$(bundle_id "$source_app")" ]; }; then
  echo "Refusing to replace $target: it is a symlink or a different app." >&2
  exit 1
fi
mkdir -p "$HOME/Applications" "$(dirname "$backup")"
stage="$(mktemp -d "$HOME/Applications/.stage-XXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto "$source_app" "$stage/LocalMonitor.app"
codesign --verify --strict "$stage/LocalMonitor.app"
if [ -e "$target" ]; then
  rm -rf "$backup"
  mv "$target" "$backup"
fi
mv "$stage/LocalMonitor.app" "$target"
echo "Installed: $target"
