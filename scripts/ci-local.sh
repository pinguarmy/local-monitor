#!/bin/bash
# The project's CI, run on our own machines instead of hosted macOS runners.
#
#   scripts/ci-local.sh static    Any OS, Linux included; needs only bash and python3.
#                                 Privacy guard, script syntax, test registration.
#   scripts/ci-local.sh full      macOS with Swift: static, then build and every standalone
#                                 test, the universal app, its harness runs and previews.
#                                 x86_64 tests run too when Rosetta 2 is installed.
#   scripts/ci-local.sh package   macOS with Xcode (XCTest): swift test from Package.swift.
#
# GitHub runs only "static" (.github/workflows/ci.yml). "full" and "package" run on a Mac
# before a change is merged. Nothing here installs software or needs root.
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
  python3 - <<'PY'
import pathlib, re
root = pathlib.Path('.')
# Core modules: every func test... must be listed in that directory's StandaloneRunner.swift.
for module in ('BatteryCoreTests', 'SystemCoreTests', 'DeviceCoreTests'):
    directory = root / 'Tests' / module
    runner = directory / 'StandaloneRunner.swift'
    sources = [p for p in sorted(directory.glob('*.swift')) if p != runner]
    if not runner.is_file() or not sources:
        raise SystemExit(f'{module}: missing StandaloneRunner.swift or test sources')
    defined = set()
    for path in sources:
        defined |= set(re.findall(r'\bfunc (test\w+)\(', path.read_text()))
    registered = set(re.findall(r'\.(test\w+)\b', runner.read_text()))
    if not defined or defined != registered:
        raise SystemExit(f'{module}: unregistered={sorted(defined - registered)}, unknown={sorted(registered - defined)}')
    print(f'{module}: {len(defined)} tests, all registered')
# UI checks: every top-level run...Checks function must be called from PresentationRunner.swift
# (directly or through another check function), or it never runs.
ui = root / 'Tests' / 'LocalMonitorTests'
texts = {p: p.read_text() for p in sorted(ui.glob('*.swift'))}
defined = set()
for text in texts.values():
    defined |= set(re.findall(r'^func (run\w*Checks)\(', text, re.M))
called = set()
for text in texts.values():
    called |= set(re.findall(r'\b(run\w*Checks)\(', text))
# A definition matches itself, so count only names that also appear as a call elsewhere.
uncalled = []
for name in sorted(defined):
    uses = sum(len(re.findall(r'\b' + name + r'\(', t)) for t in texts.values())
    if uses < 2:
        uncalled.append(name)
if uncalled:
    raise SystemExit(f'LocalMonitorTests: check functions never called: {uncalled}')
print(f'LocalMonitorTests: {len(defined)} check functions, all called')
PY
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
