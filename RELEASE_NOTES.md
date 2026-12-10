# Local Monitor v0.5.0 Beta

A native macOS menu bar instrument for system, memory, power and battery monitoring, redesigned to be minimal and monospaced, with more ways to read the data.

## New in 0.5.0

- New panel with four tabs: System, Memory, Power and Devices (⌘1–⌘4), each showing its live value in the tab bar. One accent colour, monospaced numbers, no cards or animation. ⌘P pins the panel open; click a value to copy it; hover a chart to read its values.
- Memory: see what is using memory. The current user's apps with their helpers grouped under the app, as a sortable list or a treemap (both show the top eight apps and the same remainder), with memory composition (app, wired, compressed, cached files, free), compression ratio, swap and paging activity. Right-click a row to copy its name or PIDs, or open Activity Monitor.
- System: per-core CPU with performance and efficiency cores, as bars or a heat strip; 2-minute charts for CPU, network and disk; GPU cores and memory; every local volume; disk read/write; per-interface network with Wi-Fi signal, transmit rate and channel; processor and SSD temperature (experimental); the top apps by CPU and memory.
- Power: a power-flow view from adapter to battery and system, with the whole Mac's power where the battery driver reports it, and a battery power chart.
- Devices: updates when an iPhone or iPad is plugged in or out instead of re-scanning every 10 seconds; shows charging power; battery levels of Bluetooth accessories (experimental).
- Menu bar: four new styles (CPU graph, per-core bars, CPU and memory, network rates). The item's width no longer changes with the number of digits, and it is redrawn only when what it shows changes.
- CLI: `--processes [N]`, `--host`, `--wifi`, `--sensors` and `--accessories` sections that combine into one object, and `--watch [seconds]` for one JSON line per interval.

## Faster and lighter

Measured on an M2 MacBook Air, CPU time of the app over 30 seconds (median of three runs, same session):

| | 0.4.0 | 0.5.0 |
| --- | --- | --- |
| Menu bar showing memory, panel closed | 304 ms | 31 ms |
| Menu bar showing CPU, panel closed | 317 ms | 203 ms |
| Panel open on Power (0.4.0: Battery) | 244 ms | 154 ms |
| Panel open on Devices | 86 ms | 34 ms |
| Panel open on System | 369 ms | 473 ms (draws far more: per-core bars, three charts, temperatures, Wi-Fi, top apps) |

These were measured just before the last review fixes. After them the figures stay within run-to-run noise (about ±30 ms on this Mac), except the Power tab, which now also keeps its tab-bar values current: about 25–35 ms more per 30 seconds.

- Opening the panel no longer waits for battery or login-item reads, and CPU and network values no longer disappear for a second when the panel opens or a tab changes.
- No Metal device is created; the GPU name comes from the registry.
- A system reading reuses its buffers and driver handles instead of matching drivers and allocating on every sample, and builds no unused data; formatters are shared, and the panel re-renders only the parts whose data changed.
- Sampling pauses while the display sleeps, the screen is locked or the panel is fully covered.

## Behaviour changes from 0.4.x

- `--all` in the CLI now means battery, system, host and Wi-Fi; the process list, sensors, accessories and devices are read only when named.
- Network totals use 64-bit interface counters and no longer wrap at 4 GiB.
- Volume sizes are shown in decimal GB, like Finder.

## Unchanged

- Unavailable metrics stay hidden. Everything in the panel stops when it closes.
- Local, read-only operation without telemetry, a history database or a background daemon. The app stores one preference (the menu bar choice).

Extract the download and place `LocalMonitor.app` in Applications. The app is ad-hoc signed and not Apple-notarized. The Intel build is tested under Rosetta 2 but has not been run on Intel hardware. Mobile-device support, temperatures and accessory batteries are experimental.
