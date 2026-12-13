#!/bin/bash
# The project's CI. GitHub Actions runs "full" and "package" on a macOS runner
# (.github/workflows/ci.yml); the same commands run on any Mac before a merge.
#
#   scripts/ci-local.sh static    Any OS, Linux included; needs only bash and python3.
#                                 Privacy guard, script syntax, test registration.
#   scripts/ci-local.sh full      macOS with Swift: static, then build and every standalone
#                                 test, the universal app, its harness runs and previews.
#                                 x86_64 tests run too when Rosetta 2 is installed.
#   scripts/ci-local.sh package   macOS with Xcode (XCTest): swift test from Package.swift.
#
# Nothing here installs software or needs root.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$ROOT"
mode="${1:-static}"

step() { printf '\n== %s\n' "$*"; }

static_checks() {
  step "privacy guard"
  python3 scripts/check-release-privacy.py

  step "script syntax"
  for script in scripts/*.sh; do bash -n "$script"; done
  python3 - scripts/*.py <<'PY'
import sys
for path in sys.argv[1:]:
    compile(open(path, encoding='utf-8').read(), path, 'exec')
print(f'{len(sys.argv) - 1} Python scripts parse')
PY

  step "test registration"
  python3 scripts/check-test-registration.py
}

full_checks() {
  [ "$(uname -s)" = Darwin ] || { echo "full needs macOS" >&2; exit 2; }
  step "build and standalone tests ($(uname -m))"
  bash scripts/test-direct.sh
  if /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
    step "build and standalone tests (x86_64 under Rosetta 2)"
    LOCAL_MONITOR_ARCH=x86_64 bash scripts/test-direct.sh
  else
    step "x86_64 skipped: Rosetta 2 is not installed"
  fi

  step "universal app"
  LOCAL_MONITOR_ICON_PREVIEW=1 bash scripts/build-app.sh --universal
  python3 scripts/check-release-privacy.py

  local app=dist/LocalMonitor.app/Contents/MacOS/LocalMonitor
  local previews=.build/previews
  mkdir -p "$previews"
  step "launch, open and close the panel"
  "$app" --smoke-test --interaction-test --language en
  if /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
    /usr/bin/arch -x86_64 "$app" --smoke-test --interaction-test --language en
  fi

  step "sampling lifecycle and previews"
  for language in en zh-Hans; do
    "$app" --sampling-test --language "$language" --preview-page system --render-preview "$previews/system-$language.png"
    for page in system memory power devices; do
      for appearance in light dark; do
        "$app" --smoke-test --language "$language" --appearance "$appearance" --preview-page "$page" \
          --preview-fixture --render-preview "$previews/$page-sample-$language-$appearance.png"
      done
    done
    "$app" --smoke-test --language "$language" --preview-page memory --preview-fixture --memory-view map \
      --render-preview "$previews/memory-map-sample-$language.png"
    # The whole Devices page (every section of the fixture), and with names hidden.
    "$app" --smoke-test --language "$language" --preview-page devices --preview-fixture --preview-full-height \
      --render-preview "$previews/devices-full-sample-$language.png"
    "$app" --smoke-test --language "$language" --preview-page devices --preview-fixture --preview-full-height --hide-names \
      --render-preview "$previews/devices-full-hidden-names-$language.png"
  done
  # Live renders: the panel samples first, and visits Power or Devices for their own reads.
  for page in memory power devices; do
    "$app" --sampling-test --language en --preview-page "$page" --render-preview "$previews/$page-live-en.png"
  done

  step "every menu bar style"
  for metric in battery cpu cpuGraph cores memory cpuMemory network iconOnly; do
    "$app" --smoke-test --language en --menu-bar-metric "$metric"
  done

  step "developer mode: the default layout, edit mode and a composed menu bar"
  local composed=cpuGraph,gpu,memory,network,battery
  "$app" --smoke-test --language en --developer-mode on --preview-fixture --render-preview "$previews/developer-en.png"
  "$app" --smoke-test --language zh-Hans --developer-mode on --edit-mode --library --preview-fixture \
    --render-preview "$previews/developer-edit-zh-Hans.png"
  "$app" --sampling-test --language en --developer-mode on --menu-bar-items "$composed"
  mkdir -p "$previews/menu-bar"
  "$app" --language en --developer-mode on --menu-bar-items "$composed" --render-menu-bar "$previews/menu-bar"
  printf '\nPreviews: %s\n' "$ROOT/$previews"
}

package_checks() {
  [ "$(uname -s)" = Darwin ] || { echo "package needs macOS" >&2; exit 2; }
  step "swift test (Package.swift, XCTest)"
  swift test
}

case "$mode" in
  static) static_checks ;;
  full) static_checks; full_checks ;;
  package) package_checks ;;
  *) echo "usage: scripts/ci-local.sh static|full|package" >&2; exit 2 ;;
esac
printf '\nci-local %s: passed\n' "$mode"
