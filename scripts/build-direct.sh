#!/bin/bash
# No SwiftPM manifest subprocess or sandbox settings are changed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
# Host architecture into .build/direct by default; LOCAL_MONITOR_ARCH=arm64|x86_64 builds that
# architecture into .build/direct-<arch> instead (see direct-arch.sh).
source "$ROOT/scripts/direct-arch.sh"
shopt -s nullglob
source "$ROOT/scripts/direct-core.sh"
# This is the build that ships: the three libraries are compiled WITHOUT -enable-testing, so
# internal declarations can be optimised away, and the linker removes unreachable code from
# both executables. The tests use their own copy of the libraries (see test-direct.sh).
build_core_libraries "$OUT"
# CoreWLAN is the public Wi-Fi framework behind SystemCore's WiFiReader. It is named here
# rather than left to the module's autolink entry, like IOKit. DeviceCore's peripheral readers
# use AppKit and CoreGraphics (displays), CoreAudio and CoreMediaIO (whether a microphone or a
# camera is in use), GameController, and IOBluetooth with
# CoreBluetooth (the app's opt-in Bluetooth list; the CLI never calls them).
FRAMEWORKS=(-framework IOKit -framework CoreWLAN -framework AppKit -framework CoreGraphics -framework CoreAudio -framework CoreMediaIO
  -framework GameController -framework IOBluetooth -framework CoreBluetooth)
LINK=(-I "$OUT" -L "$OUT" -lBatteryCore -lSystemCore -lDeviceCore "${FRAMEWORKS[@]}" -Xlinker -dead_strip)
# CLI: main.swift uses `@main ... static func main() async`, so -parse-as-library is required.
"$SWIFTC" "${RELEASE_FLAGS[@]}" -parse-as-library "${LINK[@]}" \
  "$ROOT/Sources/MonitorCLI/main.swift" -o "$OUT/local-monitor-cli"
# UI: glob all Sources/LocalMonitor/*.swift so newly added files are never missed.
ui_sources=("$ROOT"/Sources/LocalMonitor/*.swift)
if ((${#ui_sources[@]} == 0)); then
  printf 'No UI sources found under Sources/LocalMonitor\n' >&2
  exit 1
fi
"$SWIFTC" "${RELEASE_FLAGS[@]}" -parse-as-library "${LINK[@]}" -framework AppKit -framework SwiftUI \
  "${ui_sources[@]}" -o "$OUT/LocalMonitor"
printf 'Direct native build complete (%s): %s\n' "$ARCH" "$OUT"
