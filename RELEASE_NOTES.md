# Local Monitor release notes

## Unreleased

Charts without holes for the time the screen was off, and fixes from a review of the whole app.

- Record in Background keeps going while the display is off, the screen is locked or another user is switched in. It pauses only while the Mac itself sleeps, when no app can run. The menu bar and the panel still stop reading while nobody can see them.
- Charts lead across the time the Mac slept with a faint segment instead of a blank. Pointing at one still reads only measured values, and averages leave it out.
- Memory: the compression ratio counts compressed pages that went to swap too, so it no longer reads too high once the Mac swaps.
- System: an M5 Pro's or Max's cores are named as macOS names them, super and performance ("5S+10P"), not performance and efficiency; an M5's are super and efficiency. The command line's JSON calls them `super`.
- System: the network totals since boot are those of the interface the line names, not of all of them. The memory legend fits on Macs with a lot of memory.
- Devices: ⌘R during a read waits for it instead of replacing the cards with an error. A second iPhone or iPad on a cable that can't be read is said so and tried again. A device on Wi-Fi gets the full time to answer with its battery details, and long hints wrap instead of running off the panel.
- Developer Mode: many tabs or long names no longer overflow the strip; a window made by dragging the panel off starts reading at once; the sleep and wake band stays current, and the header no longer says "paused" beside it; a dragged block can go back over the one it passed; renaming a tab follows it when another is deleted; the arrow keys no longer also move a table's selection while editing; the window has no ⌘P, which did nothing there.
- Purgeable space follows the free space between its reads.
- Launch at Login opens Login Items in System Settings when macOS wants the approval there. The Network and CPU and Memory menu bar styles show dashes, not an empty place, before their first reading.
- The Intel build under Rosetta showed each app's CPU about 42 times too low; it now reads right. A pinned panel and Developer Mode's window can be edited side by side.
- Command line: `--watch` skips the times it missed instead of catching up in a burst.

Thanks to @pinguarmy, who found the holes in the charts, asked for the review and confirmed the M5 core names on their own Mac.

## v0.6.0 Beta

One system reader behind everything the app shows, a Power tab that keeps a day of history and fits the panel, more of what the Mac is doing, and Developer Mode: build the panel from blocks and compose the menu bar.

### New in 0.6.0

- One system reader: the background recorder takes every system read. The System and Memory tabs draw from it, and the battery power chart is recorded with it, so Power keeps up to a day of history over the same 2-minute to 24-hour ranges as the other charts. With Record in Background off it records only while the panel is open, and otherwise reads just what the menu bar shows.
- Power: max capacity as macOS shows it, with the capacity ratio beside it as an estimate; the power flow is one telemetry sample with its time ("32.8 of 67 W"); a Mac that draws on its battery while plugged in says so; the tab fits the panel without scrolling.
- System: the Top lines say "per core" and show whole names; the core bars fit the page on every core count; the Uptime tile's tooltip says since when the Mac has been awake.
- Memory: the bar spans the installed RAM, the part macOS reserves included; the note counts processes and threads; the table keeps its order while the pointer is over it.
- Devices: the tab counts the connected external devices, each once; audio devices say when an app is using them.
- Throughout: durations in words ("1 h 25 min"), grouped thousands, a chart's first reading drawn as a dot, a tooltip on every copyable value, and each tab keeps its scroll position.
- Developer Mode, off by default (⋯ menu): build the panel from blocks you drag, resize and group into tabs, with undo; copy and paste a layout as JSON; open it in a window up to 12 columns wide. It adds blocks for sleep and wake with a 24-hour band, thermal pressure, input idle, processes and threads, GPU time by app, microphone and camera in use, and purgeable space, each read only while shown, and lets the menu bar show several styles side by side, a GPU number among them. With it off, nothing changes.
- Command line: `--activity` and `--gpu-apps`.
- `scripts/install-app.sh` replaces an installed copy in one step and keeps the previous one; GitHub Actions runs the same checks as `scripts/ci-local.sh`.

### Behaviour changes from 0.5.0

- Power leads with max capacity as macOS shows it (the driver's nominal capacity over the design capacity). The capacity ratio, an estimate, is the first health tile, and what the footnotes said is in tooltips.
- The background recorder is the only system reader, and it records the battery power chart too. With Record in Background off it records only while the panel is open, so every chart, Power's included, has a gap for the time the panel was closed.
- The "Reported max" tile is gone: nothing ever filled it.

### Unchanged

- Unavailable metrics stay hidden. Everything the panel reads stops when it closes.
- Local, read-only operation without telemetry, a history database or a background daemon. Settings stay in the app's own preferences and carry over from 0.5.0.

Extract the download and place `LocalMonitor.app` in Applications. The app is ad-hoc signed and not Apple-notarized. The Intel build is tested under Rosetta 2 but has not been run on Intel hardware. Mobile-device support, temperatures, accessory batteries and GPU time by app are experimental.

## v0.5.0 Beta

A native macOS menu bar instrument for system, memory, power and battery monitoring, redesigned to be minimal and monospaced, with more ways to read the data.

### New in 0.5.0

- New panel with four tabs: System, Memory, Power and Devices (⌘1–⌘4), each showing its live value in the tab bar. One accent colour, monospaced numbers, no cards or animation. ⌘P pins the panel open; click a value to copy it; hover a chart to read its values.
- Memory: see what is using memory. The current user's apps with their helpers grouped under the app, as a sortable list or a treemap (both show the top eight apps and the same remainder), with memory composition (app, wired, compressed, cached files, free), compression ratio, swap and paging activity. Right-click a row to copy its name or PIDs, or open Activity Monitor.
- System: per-core CPU with performance and efficiency cores, as bars or a heat strip; 2-minute charts for CPU, network and disk; GPU cores and memory; every local volume; disk read/write; per-interface network with Wi-Fi signal, transmit rate and channel; processor and SSD temperature (experimental); the top apps by CPU and memory.
- Power: a power-flow view from adapter to battery and system, with the whole Mac's power where the battery driver reports it, and a battery power chart.
- Devices: updates when an iPhone or iPad is plugged in or out instead of re-scanning every 10 seconds; shows charging power; battery levels of Bluetooth accessories (experimental).
- Menu bar: four new styles (CPU graph, per-core bars, CPU and memory, network rates). The item's width no longer changes with the number of digits, and it is redrawn only when what it shows changes.
- CLI: `--processes [N]`, `--host`, `--wifi`, `--sensors` and `--accessories` sections that combine into one object, and `--watch [seconds]` for one JSON line per interval.

### Faster and lighter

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

### Behaviour changes from 0.4.x

- `--all` in the CLI now means battery, system, host and Wi-Fi; the process list, sensors, accessories and devices are read only when named.
- Network totals use 64-bit interface counters and no longer wrap at 4 GiB.
- Volume sizes are shown in decimal GB, like Finder.

### Unchanged

- Unavailable metrics stay hidden. Everything in the panel stops when it closes.
- Local, read-only operation without telemetry, a history database or a background daemon. The app stores one preference (the menu bar choice).

Extract the download and place `LocalMonitor.app` in Applications. The app is ad-hoc signed and not Apple-notarized. The Intel build is tested under Rosetta 2 but has not been run on Intel hardware. Mobile-device support, temperatures and accessory batteries are experimental.
