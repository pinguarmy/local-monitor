#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
# Same selection as build-direct.sh: host architecture in .build/direct by default, or
# LOCAL_MONITOR_ARCH=arm64|x86_64 in .build/direct-<arch> (x86_64 runs through Rosetta 2).
source "$ROOT/scripts/direct-arch.sh"
shopt -s nullglob
# Always rebuild: a pre-existing archive can be older than the sources being tested.
# build-direct.sh reads the same LOCAL_MONITOR_ARCH from the environment.
bash "$ROOT/scripts/build-direct.sh"
# The shipped libraries have no -enable-testing, so `@testable import` cannot see into them.
# The tests link a second copy, compiled from the same sources with the same flags plus
# -enable-testing, in $OUT/testing. Nothing from that directory is ever packaged.
source "$ROOT/scripts/direct-core.sh"
TESTING="$OUT/testing"
build_core_libraries "$TESTING" -enable-testing
COMMON=(-swift-version 5 -sdk "$SDK" -target "$ARCH-apple-macosx13.0" -module-cache-path "$OUT/module-cache" -parse-as-library
  -I "$TESTING" -L "$TESTING" -lBatteryCore -lSystemCore -lDeviceCore "${FRAMEWORKS[@]}")
# Run a test binary only after checking it is exactly the selected architecture, so an
# x86_64 pass cannot silently test a native build. A foreign slice runs via `arch`, which
# fails loudly (instead of falling back) when Rosetta 2 is not installed.
run_test_binary() {
  local bin="$1" actual
  actual="$(lipo -archs "$bin")"
  if [ "$actual" != "$ARCH" ]; then
    printf '%s: expected architecture %s, found %s\n' "$bin" "$ARCH" "$actual" >&2
    exit 1
  fi
  if [ "$ARCH" = "$(uname -m)" ]; then
    "$bin"
  else
    /usr/bin/arch "-$ARCH" "$bin"
  fi
}
# A test that is defined but not registered would silently never run.
python3 "$ROOT/scripts/check-test-registration.py" "$ROOT"
printf 'Standalone tests: architecture %s, output %s\n' "$ARCH" "$OUT"
# Standalone module tests: compile every Tests/<dir>/*.swift as one binary with its own @main.
# A missing or empty test directory is a hard failure, never a silent skip.
# Each module passes its explicit -D flag (documented at the top of its StandaloneRunner.swift);
# the libraries in $OUT/testing are built with -enable-testing so @testable import works.
run_standalone_tests() {
  local dir="$1" bin="$2"
  shift 2
  local files=("$ROOT"/Tests/"$dir"/*.swift)
  if ((${#files[@]} == 0)); then
    printf 'Missing standalone tests: Tests/%s/*.swift\n' "$dir" >&2
    exit 1
  fi
  xcrun swiftc "${COMMON[@]}" "$@" "${files[@]}" -o "$OUT/$bin"
  run_test_binary "$OUT/$bin"
}
run_standalone_tests BatteryCoreTests battery-core-tests -D BATTERY_STANDALONE
run_standalone_tests SystemCoreTests system-core-tests -D SYSTEM_STANDALONE
run_standalone_tests DeviceCoreTests device-core-tests -D DEVICE_STANDALONE
# UI tests: link all three modules and compile every UI source plus every UI test file.
ui_sources=("$ROOT"/Sources/LocalMonitor/*.swift)
ui_tests=("$ROOT"/Tests/LocalMonitorTests/*.swift)
if ((${#ui_sources[@]} == 0)); then
  printf 'No UI sources found under Sources/LocalMonitor\n' >&2
  exit 1
fi
if ((${#ui_tests[@]} == 0)); then
  printf 'Missing UI tests: Tests/LocalMonitorTests/*.swift\n' >&2
  exit 1
fi
xcrun swiftc "${COMMON[@]}" -D BATTERY_UI_TESTS -framework AppKit -framework SwiftUI \
  "${ui_sources[@]}" "${ui_tests[@]}" -o "$OUT/battery-ui-tests"
run_test_binary "$OUT/battery-ui-tests"
