# Local Monitor

A lightweight macOS menu bar instrument: CPU per core, memory and what is using it, GPU, disks, network, the Mac's power flow and battery health, and battery information from USB-connected iPhones and iPads. Minimal, monospaced and read-only.

[Download 0.5.0](https://github.com/pinguarmy/local-monitor/releases/tag/v0.5.0-beta) · [MIT License](LICENSE)

## Features

| Tab | What it shows |
| --- | --- |
| System | Total and per-core CPU (performance and efficiency cores, as bars or a heat strip) with a 2-minute chart; GPU model, cores, utilization and memory; memory composition, pressure and swap; volumes and disk read/write; network down/up per interface with Wi-Fi signal, transmit rate and channel; thermal state, processor and SSD temperature (experimental), uptime; the top apps by CPU and memory. |
| Memory | What is using memory: the current user's apps with their helpers grouped under the app, as a sortable list (memory, CPU, process count) or a treemap; right-click a row to copy its name or PIDs; memory composition (app, wired, compressed, cached files, free), compression ratio, swap and paging activity. |
| Power | Power flow from adapter to battery and system, charge and time estimates, adapter wattage, battery power with a chart, capacity, cycles, temperature, voltage and current. |
| Devices | USB-connected iPhone/iPad model, OS version, battery charge, charging state and power, temperature, cycles and capacity, updated when a device is plugged in or out; battery levels of Bluetooth accessories (experimental). |

Unavailable metrics are hidden, never estimated. Each tab reads only while it is visible: System every 2 seconds (with the process list every 6 seconds, Wi-Fi and temperatures every 10 seconds), Memory every 2 seconds with the process list at most every 3 seconds, Power every 5 seconds and on power events, Devices when a device connects or disconnects, on ⌘R and every 30 seconds. Intervals lengthen in Low Power Mode. Power and Devices also refresh their tab-bar values when the panel opens. Everything stops when the panel closes or is fully covered, the display sleeps or the screen locks. Charts keep the last two minutes in memory only.

The menu bar can show battery charge, CPU usage, a CPU graph, per-core bars, memory usage, CPU and memory together, network rates, or just an icon (choose in the panel's ⋯ menu). Its width never changes with the numbers. CPU and memory styles take one light reading every 3 seconds in the background; the core and network styles read only per-core ticks or interface counters; battery and icon-only modes sample nothing while the panel is closed.

The interface is available in English and Simplified Chinese and follows the system language. Shortcuts in the panel: ⌘1–⌘4 switch tabs, ⌘R refreshes, ⌘P pins the panel open, ⌘Q quits. Click a value to copy it; hover a chart to read its values. Launch at Login is an opt-in toggle in the panel's menu.

## Install

1. Download `LocalMonitor-v0.5.0-beta-macos-universal.zip` from the [0.5.0 release](https://github.com/pinguarmy/local-monitor/releases/tag/v0.5.0-beta). It runs natively on Apple Silicon and Intel Macs.
2. Extract it and drag `LocalMonitor.app` into Applications or `~/Applications`.
3. Open the app and use its menu bar item.

Quit the previous version before replacing it. To connect a phone, use a data cable, unlock the device, and confirm trust yourself if macOS asks. Devices that are only visible over Wi-Fi are skipped.

The minimum deployment target is macOS 13. The Intel build is compiled and tested under Rosetta 2 but has not been run on Intel hardware. This is a Beta release with an ad-hoc signature, not Apple notarization. Use the normal macOS open process if prompted; do not disable system security protections.

## Local and read-only

No network requests, uploads, history database or root access. The only things stored are your menu bar choice and, if you turn it on, the Launch at Login registration. The app does not control charging, fans or system sleep. The process list is read with public libproc calls, for the current user's processes only (others are only counted) and only while it is shown; it shows app and program names, never paths or arguments. Wi-Fi link quality comes from public CoreWLAN without the network name or any address, so no Location permission is needed.

Mobile-device support, the temperature sensors and accessory batteries use non-public system interfaces and are experimental; availability varies by OS and device, and each is simply hidden when it does not work. The app does not use the SMC.

The capacity ratio is not an official battery health rating. Battery-side power is not whole-system power consumption. See [metric definitions](docs/DATA_SOURCES.md), [privacy](PRIVACY.md) and [security](SECURITY.md).

## Build

Requires macOS, Swift 5.9+ and Xcode Command Line Tools. No third-party package dependencies.

```bash
bash scripts/build-app.sh      # dist/LocalMonitor.app for this Mac's architecture
bash scripts/build-app.sh --universal   # arm64 + x86_64 app and .build/universal/local-monitor-cli
bash scripts/test-direct.sh    # Standalone tests
bash scripts/install-app.sh    # Quit the app before installing
```

A full Xcode environment also supports `swift build` and `swift test`. `LOCAL_MONITOR_ARCH=x86_64 bash scripts/test-direct.sh` builds and runs the tests as x86_64 (through Rosetta 2 on Apple Silicon). The app icon is drawn at build time by `scripts/make-app-icon.swift`; the repository contains no image files.

## Checks

GitHub Actions builds and tests every push and pull request on macOS: the standalone tests (natively and as x86_64 under Rosetta 2), `swift test`, the universal app, its launch, sampling and menu bar runs, and preview renders of every tab, uploaded as an artifact. `scripts/ci-local.sh` runs the same checks on your own machine: `static` runs anywhere, Linux included (privacy guard, script syntax, test registration), `full` runs the Mac checks and writes previews to `.build/previews`, and `package` runs `swift test` where Xcode is installed.

## Command line

```bash
.build/direct/local-monitor-cli --system
.build/direct/local-monitor-cli --battery
.build/direct/local-monitor-cli --processes 20
.build/direct/local-monitor-cli --all --sensors
.build/direct/local-monitor-cli --system --watch 1
```

Sections: `--battery` (default), `--system`, `--host`, `--wifi`, `--processes [N]`, `--sensors`, `--accessories` and `--devices`; they combine into one JSON object. `--all` is battery, system, host and Wi-Fi; the process list, sensors, accessories and devices are read only when named. Without `--watch` the tool prints one snapshot (system and process sections take two readings a second apart so that rates are present); `--watch [seconds]` prints one JSON object per line until interrupted. Missing fields are omitted, timestamps use ISO 8601, and explanatory text in the output is English regardless of the system language. The process list names the apps you run: check it before sharing it.
