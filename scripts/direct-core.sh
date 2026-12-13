# Sourced (not executed) by build-direct.sh and test-direct.sh; expects ROOT, ARCH and OUT
# (see direct-arch.sh). Sets SWIFTC, SDK and RELEASE_FLAGS and defines build_core_libraries.
SWIFTC="$(xcrun --find swiftc)"
SDK="$(xcrun --show-sdk-path)"
mkdir -p "$OUT/module-cache"
# Flags of everything that ships. Whole-module optimisation lets the compiler specialise and
# inline across the files of a module and drop what nothing reaches.
# -O rather than -Osize. Measured on an M2 (arm64): -Osize made the stripped app executable
# 11 % smaller (844 KB -> 748 KB) and the stripped command-line tool 9 % smaller
# (511 KB -> 464 KB), and warm reads 3-6 % slower (system sample 76 -> 78 us, process sweep
# 343 -> 362 us). Under 100 KB per architecture did not seem worth a slower sampling path
# that runs for as long as the app does; the interface code was not timed either way.
RELEASE_FLAGS=(-swift-version 5 -O -whole-module-optimization -sdk "$SDK" -target "$ARCH-apple-macosx13.0"
  -module-cache-path "$OUT/module-cache"
  -file-prefix-map "$ROOT=/src/LocalMonitor" -debug-prefix-map "$ROOT=/src/LocalMonitor")

# The frameworks the three libraries use, linked by every executable (app, CLI, tests):
# IOKit; CoreWLAN (Wi-Fi link); AppKit and CoreGraphics (displays); CoreAudio and CoreMediaIO
# (audio devices, microphone and camera in use); GameController; IOBluetooth and
# CoreBluetooth (the app's opt-in Bluetooth list; the CLI never calls them).
FRAMEWORKS=(-framework IOKit -framework CoreWLAN -framework AppKit -framework CoreGraphics -framework CoreAudio
  -framework CoreMediaIO -framework GameController -framework IOBluetooth -framework CoreBluetooth)

# build_core_libraries <directory> [extra swiftc flags...]
# Compiles BatteryCore, SystemCore and DeviceCore into <directory> as lib<Module>.a plus
# <Module>.swiftmodule.
build_core_libraries() {
  local directory="$1" module sources
  shift
  mkdir -p "$directory"
  for module in BatteryCore SystemCore DeviceCore; do
    sources=("$ROOT"/Sources/"$module"/*.swift)
    if ((${#sources[@]} == 0)); then
      printf 'No sources found under Sources/%s\n' "$module" >&2
      exit 1
    fi
    "$SWIFTC" "${RELEASE_FLAGS[@]}" "$@" -parse-as-library -emit-library -static -emit-module -module-name "$module" \
      "${sources[@]}" -emit-module-path "$directory/$module.swiftmodule" -o "$directory/lib$module.a"
  done
}
