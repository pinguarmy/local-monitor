# Local Monitor

A lightweight macOS menu bar instrument: CPU per core, memory and what is using it, GPU, disks, network, the Mac's power flow and battery health, and every device the Mac can find: iPhones and iPads over USB or Wi-Fi, Bluetooth accessories, USB devices, displays, audio devices and game controllers. Charts keep up to a day of history in memory. Minimal, monospaced and read-only.

[Download 0.6.0](https://github.com/pinguarmy/local-monitor/releases/tag/v0.6.0-beta) · [MIT License](LICENSE)

## Features

| Tab | What it shows |
| --- | --- |
| System | Total and per-core CPU (performance and efficiency cores, or super cores on M5 chips, as bars or a heat strip) with a chart of the last 2 minutes, 10 minutes, hour or day; GPU model, cores, utilization and memory; memory composition, pressure and swap; volumes and disk read/write; network down/up per interface with Wi-Fi signal, transmit rate and channel; thermal state, processor and SSD temperature (experimental), uptime (its tooltip says since when the Mac has been awake); the top apps by CPU and memory. |
| Memory | What is using memory: the current user's apps with their helpers grouped under the app, as a sortable list (memory, CPU, process count) or a treemap; right-click a row to copy its name or PIDs; memory composition (app, wired, compressed, cached files, free, and the part macOS reserves), compression ratio, swap and paging activity, with the same history ranges; a note counts processes and threads. |
| Power | Power flow from adapter to battery and system, charge and time estimates (a Mac that draws on its battery while plugged in says so), adapter wattage, battery power with a chart over the same ranges, max capacity as macOS shows it with the capacity ratio beside it, cycles, temperature, voltage and current. |
| Devices | iPhones and iPads over USB or Wi-Fi (name, model, OS version, battery charge, charging state and power, temperature, cycles and capacity); Bluetooth accessories with their battery levels (experimental), and, if you turn it on, every connected Bluetooth device; USB devices with link speed and bus power; displays with resolution and refresh rate; audio devices with transport, sample rate, the defaults and whether an app is using them; game controllers with battery. Updated when something is plugged in or out. Device names can be hidden from the panel and anything copied (⋯ menu). |

Unavailable metrics are hidden, never estimated. A light recorder keeps the charts going while the panel is closed: every 2 seconds (5 in Low Power Mode) it reads CPU ticks (total and per core), GPU utilization, memory statistics, the network and disk byte counters and, on a Mac with a battery, the battery's power, and keeps them in memory at three resolutions: 2-second samples for 10 minutes, 10-second averages for an hour and 1-minute averages for a day. It keeps going while the display is off or the screen is locked, and pauses only while the Mac itself sleeps, when no app can run; the line charts lead across that time with a faint segment, and pointing at one still reads only measured values. It can be turned off with Record in Background in the ⋯ menu; it then records only while the panel is open. The same timer drives the System and Memory tabs, so the app has one system reader. Everything else is read only while it is shown: the process list every 6 seconds on System and every 4 seconds on Memory, Wi-Fi and temperatures every 10 seconds, the counters behind the Memory tab's thread count every 2 seconds, the battery every 5 seconds and on power events, and devices when one connects or disconnects, on ⌘R and every 30 seconds. Intervals lengthen in Low Power Mode. Power and Devices also refresh their tab-bar values when the panel opens. Those reads stop when the panel closes or is fully covered, the display sleeps or the screen locks.

The menu bar can show battery charge, CPU usage, a CPU graph, per-core bars, memory usage, CPU and memory together, network rates, or just an icon (choose in the panel's ⋯ menu). Its width does not change with the numbers, except that a percentage gains a digit at 100%. With Record in Background on, the CPU, memory, core and network styles show the recorder's readings, updated every 4 seconds and averaged over that time; with it off, the recorder reads only what the style shows (CPU ticks, memory statistics or interface counters) every 3 seconds while the panel is closed; battery and icon-only modes sample nothing while the panel is closed.

The interface is available in English and Simplified Chinese and follows the system language. Shortcuts in the panel: ⌘1–⌘4 switch tabs, ⌘R refreshes, ⌘P pins the panel open, ⌘Q quits. Click a value to copy it; hover a chart to read its values. Launch at Login is an opt-in toggle in the panel's menu.

## Developer Mode

Developer Mode, off by default and turned on in the ⋯ menu, makes the panel a layout of blocks you arrange. ⌘E edits it: drag a block to move it, drag its corner to resize it, add blocks from the library with + or by dragging, and add, rename or delete tabs; arrow keys move the selected block, + and − resize it, Delete removes it, and ⌘Z undoes. Every section of the four tabs is a block, and so is each instrument at smaller sizes. Developer Mode adds blocks for sleep and wake (with a 24-hour band of when the Mac was awake, from the recorder's pauses), thermal pressure, input idle, processes and threads, GPU time by app, microphone and camera in use, and purgeable disk space. Each block's data is read only while it is shown, and the footer says what the visible blocks read. Open in Window (or dragging the panel away from the menu bar) shows the layout in a window 4 to 12 columns wide, with sections side by side. Copy Layout and Paste Layout move a layout as JSON; Reset Layout returns to the four standard tabs. The ⋯ menu's Menu Bar submenu composes the menu bar from several styles in the order you choose, a GPU number among them, and the ⌖ key on a block in edit mode puts its value in the menu bar. With Developer Mode off, the panel and the menu bar are as described above.

## Install

1. Download `LocalMonitor-v0.6.0-beta-macos-universal.zip` from the [0.6.0 release](https://github.com/pinguarmy/local-monitor/releases/tag/v0.6.0-beta). It runs natively on Apple Silicon and Intel Macs.
2. Extract it and drag `LocalMonitor.app` into Applications or `~/Applications`.
3. Open the app and use its menu bar item.

Quit the previous version before replacing it. To connect a phone, use a data cable, unlock the device, and confirm trust yourself if macOS asks. A phone or iPad that Finder already shows over Wi-Fi is read over Wi-Fi too; the app never pairs a device itself.

The minimum deployment target is macOS 13. The Intel build is compiled and tested under Rosetta 2 but has not been run on Intel hardware. This is a Beta release with an ad-hoc signature, not Apple notarization. Use the normal macOS open process if prompted; do not disable system security protections.

## Local and read-only

No network requests, uploads, history database or root access. Chart history lives in memory and is gone when the app quits. The only things stored are your choices (menu bar style, Record in Background, Hide Device Names, “Show all Bluetooth devices”, and Developer Mode with its layout and menu bar composition) and, if you turn it on, the Launch at Login registration. macOS asks for Bluetooth permission only when you turn on “Show all Bluetooth devices”. The app does not control charging, fans or system sleep. The process list is read with public libproc calls, for the current user's processes only (others are only counted) and only while it is shown; it shows app and program names, never paths or arguments. Wi-Fi link quality comes from public CoreWLAN without the network name or any address, so no Location permission is needed.

Mobile-device support, the temperature sensors and accessory batteries use non-public system interfaces and are experimental; availability varies by OS and device, and each is simply hidden when it does not work. The app does not use the SMC.

Max capacity is the figure macOS shows; the capacity ratio beside it is an estimate, not an official battery health rating. Battery-side power is not whole-system power consumption. See [metric definitions](docs/DATA_SOURCES.md), [privacy](PRIVACY.md) and [security](SECURITY.md).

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

GitHub Actions builds and tests every push and pull request on macOS: the standalone tests (natively and as x86_64 under Rosetta 2), `swift test`, the universal app, its launch, sampling and menu bar runs, Developer Mode's layout and composed menu bar, and preview renders of every tab, uploaded as an artifact. `scripts/ci-local.sh` runs the same checks on your own machine: `static` runs anywhere, Linux included (privacy guard, script syntax, test registration), `full` runs the Mac checks and writes previews to `.build/previews`, and `package` runs `swift test` where Xcode is installed.

## Command line

```bash
.build/direct/local-monitor-cli --system
.build/direct/local-monitor-cli --battery
.build/direct/local-monitor-cli --processes 20
.build/direct/local-monitor-cli --all --sensors
.build/direct/local-monitor-cli --system --watch 1
```

Sections: `--battery` (default), `--system`, `--host`, `--wifi`, `--processes [N]`, `--sensors`, `--accessories`, `--devices`, `--peripherals` (USB devices, displays, audio devices and game controllers), `--activity` (last sleep and wake, seconds since the last keyboard or pointer input, thermal pressure, process and thread counts, whether a microphone or camera is in use) and `--gpu-apps` (the current user's apps by GPU time); they combine into one JSON object. `--all` is battery, system, host and Wi-Fi; the other sections are read only when named. `--hide-names` replaces device names with their kind. Without `--watch` the tool prints one snapshot (system and process sections take two readings a second apart so that rates are present); `--watch [seconds]` prints one JSON object per line until interrupted. Missing fields are omitted, timestamps use ISO 8601, and explanatory text in the output is English regardless of the system language. The process list and `--gpu-apps` name the apps you run and device sections name your devices: check them before sharing; `--hide-names` hides the device names only.
