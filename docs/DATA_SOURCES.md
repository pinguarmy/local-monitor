# Metric definitions and sources

## Mac battery

IOPowerSources provides charge, charging and power-source status. Time remaining and time until full are the system's own estimates in minutes; a value of -1 means the system is still calculating and is omitted, time remaining is reported only while discharging on battery power, and time until full only while charging. Power adapter wattage is the single `Watts` value from the public external power adapter details; no other adapter property is read. Additional values use read-only IOKit property calls. Temperature prefers the public Celsius field; the selected AppleSmartBatteryPack.BatteryData source uses hundredths of a degree Celsius, while Intel SBS data uses explicitly identified decikelvin units. Units are not guessed from numeric magnitude.

Max capacity, the figure System Settings shows, is the driver's nominal charge capacity (`NominalChargeCapacity`) divided by the design capacity, cut off to a whole percent (86.96 is 86) and at most 100. The capacity ratio is full-charge capacity divided by design capacity in the same units: an estimate that can exceed 100%, not an official health rating. Where the driver does not publish the nominal capacity, the capacity ratio takes max capacity's place, marked as an estimate. Battery-side power is voltage multiplied by current, not charger capacity or whole-system power consumption; a Mac on its adapter that still draws on its battery is shown as plugged in and discharging. Readings with ambiguous units are omitted.

The power flow is one sample of the battery driver's power telemetry, shown with the time the driver took it: the adapter's input against its rating, the system's load and the battery's power, all from that sample, so a cable plugged in or out after it never mixes into the drawing. A sample without adapter input is drawn as the battery feeding the Mac. The battery power chart is recorded with the system history: each recorded read also takes the battery service's `Voltage` and `Amperage` (two properties, about 17 µs of CPU on an M2).

## System

CPU usage uses Mach tick differences, in total and per logical core; core kinds (performance or efficiency) come from the CPU topology. A reading closer than 0.1 seconds to the previous one gives no percentage. Load averages are not percentages. When sampling starts, extra samples are taken 0.25 and 1 second after the first so that the first difference is available early.

One timer takes every system read in the app. While Record in Background is on (the default) or the panel is open, it reads CPU ticks (total and per core), GPU statistics, memory statistics, the network and disk byte counters and the battery's power every 2 seconds (5 seconds in Low Power Mode), records them, and pauses while the Mac or its display sleeps or the screen is locked. Without the volume list, the drive list behind the disk counters is looked up again once a minute. While the panel shows System or Memory, each tick reads what the tab shows, so the panel's samples and the recorder's are one series and a reopened panel continues it. History is kept in memory only: 2-second samples for 10 minutes, 10-second averages for an hour and 1-minute averages for a day. An average uses only measured values; a bucket with nothing measured in it is a gap, never zero, and a pause leaves a gap of its real length. The menu bar's CPU, memory, core and network styles then show the recorder's values every second tick (4 seconds), CPU, per-core and network averaged over those ticks. With Record in Background off and the panel closed, the timer reads only what the menu bar shows (CPU ticks, per-core ticks, memory statistics, GPU statistics or interface counters) every 3 seconds (6 in Low Power Mode) and records nothing, so that time is a gap in the charts. A menu bar composed in Developer Mode reads what all of its styles need; GPU statistics are read for it only while its GPU number is shown.

GPU name and core count come from the accelerator's registry entry; utilization and GPU memory from its published performance statistics (known keys only). With several accelerators, one is chosen deterministically and all values come from it. Metal is not used.

Used memory is app (anonymous pages minus purgeable), wired and compressor pages. The composition adds cached files and free memory, and sums to the usable memory. Compression ratio is the compressed data's logical size over the pages it occupies. Paging and swap rates are differences of the kernel's counters. Available memory is total minus estimated usage, not an allocation guarantee. Pressure is read separately from the kernel.

Per-app memory is each process's physical footprint (the figure Activity Monitor shows as Memory), summed over the app's processes; helpers inside an app bundle are counted with the outermost app. Footprints include compressed and swapped pages, so their sum can exceed used memory; the panel therefore scales the app bar to the readable footprints and says how many processes could not be read, and never shows a "system" remainder. CPU per app is CPU time difference over wall time, where 100% is one core.

Disk figures come from statfs for the startup volume and mounted local volumes. APFS volumes may share space. Used space is total capacity minus the space available to unprivileged processes, so it can differ from Finder, which also counts purgeable space as available; sizes are shown in decimal GB, like Finder. Disk read/write rates come from the block storage drivers' statistics.

Network rates use differences of each interface's 64-bit byte counters (from the interface MIB) for active physical enN interfaces, excluding loopback, VPN, bridge and AWDL overlays. Each interface is compared only with itself; an interface whose counter went backwards gives no rate for that sample rather than a partial sum. Wi-Fi link quality (signal, noise, transmit rate, channel) comes from public CoreWLAN without the network name or any address. Traffic contents are not read. These totals are not an internet billing meter.

Temperatures (experimental) come from the system's HID temperature sensors: the processor value is the hottest sampled die sensor, and values outside 0–130 °C are dropped. The whole Mac's power, where available, is the battery driver's own power telemetry, shown with the time the driver last updated it and hidden when that is more than five minutes old.

## Mobile devices and accessories

The system's non-public MobileDevice interface reuses an existing trusted session. Devices are read over USB and, where Finder already shows them over Wi-Fi, over that network connection; the notification subscription also asks for paired network devices and falls back to the plain subscription where that option is missing. USB devices are read first; a Wi-Fi read gets a longer diagnostics window and is not started with less than 2 seconds left. A device seen over both is shown once, matched on name, model and OS version. A scan ends once the list of connected devices has been stable for a moment, or at its fixed limit when no device is found. Basic values are queried by individual key. Detailed battery readings use a fixed `IORegistry / EntryName=AppleSmartBatteryPack` request and allowlisted fields from `Diagnostics.IORegistry.BatteryData`.

Product names for known iPhone model codes come from a fixed table in the app; unknown codes are shown as reported. Temperature is divided by 100 for Celsius. VirtualTemperature is not substituted for physical temperature. Full-charge capacity prefers AppleRawMaxCapacity, then the same source's NominalChargeCapacity; DesignCapacity is design capacity in mAh. Top-level percentage values never populate mAh fields. Missing values are omitted.

Accessory batteries (experimental) come from the power-source list that includes Bluetooth accessories; only the kind, name, part (left, right, case), charge and charging state are kept.

USB devices come from the IOUSBHostDevice entries of the IORegistry: product and vendor name, device class, link speed and the bus current drawn and available where published. Hubs are listed first with the devices behind them, using the location ID; entries marked Built-In are skipped. Serial, vendor and product numbers are not read. Displays come from CoreGraphics and AppKit (name, size in points and pixels, refresh rate, built-in or external, which is the main display); display IDs are not shown. Audio devices come from CoreAudio (name, input and output, transport, nominal sample rate, default input and output, and whether some app is running the device: an input is shown as in use, an output as playing); device UIDs are not read. Game controllers come from the GameController framework (name, category, battery level and charging state). The list of all connected Bluetooth devices comes from IOBluetooth's paired devices filtered to connected ones, with the kind taken from the class of device, and is read only after you turn it on and macOS grants Bluetooth access.

Device names are shown as the device reports them; Hide Device Names replaces each with its kind in the panel and in copies, and the CLI's `--hide-names` does the same.

## Activity

`--activity` in the command-line tool: the last sleep and wake and the boot time come from the kernel (`kern.sleeptime`, `kern.waketime`, `kern.boottime`); awake since is the last wake, or boot if the Mac has not slept. Input idle is `HIDIdleTime` from the HID system's registry entry, in seconds. Thermal pressure is the system's notification state (nominal, moderate, heavy, trapping, sleeping). Processes are all processes counted; threads are the system-wide count from the processor-set statistics. A microphone is in use when an input device is running somewhere (CoreAudio), a camera when a CoreMediaIO device is; a running headset is reported as in use or playing, since it may only be playing. `--gpu-apps`: the GPU driver's per-client GPU time, summed per app over one second and shown as a share of that second; overlapping work can push the sum above the GPU's utilization.

In the app, the Memory tab's note counts processes and threads from these counters, read every 2 seconds (5 in Low Power Mode) while it is visible. The System tab's Uptime tooltip reads only the three kernel times, as the tile is drawn. Developer Mode's blocks read the rest only while they are visible, on the same cadence: sleep and wake, thermal pressure, input idle, processes and threads, microphone and camera, and GPU time by app (there as a share of the time since the previous read). The 24-hour band of the sleep and wake block is the recorder's history, not a sleep log: it is lit where the recorder ran, so a Mac awake with its display off or its screen locked is shown as asleep. Purgeable space is a volume's capacity for important use (`volumeAvailableCapacityForImportantUsage`) minus the space available now, asked again at most every 5 minutes and only while the block that shows it is visible.

## References

These references document APIs, protocols and units; they are not bundled dependencies.

- [Apple IOPowerSources](https://developer.apple.com/documentation/iokit/iopowersources)
- [Apple IOPSKeys.h power source keys](https://developer.apple.com/documentation/iokit/iopskeys_h)
- [Apple SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
- [Apple Core Audio](https://developer.apple.com/documentation/coreaudio)
- [Apple Game Controller](https://developer.apple.com/documentation/gamecontroller)
- [Apple IOBluetooth](https://developer.apple.com/documentation/iobluetooth)
- [Apple IOUSBHost](https://developer.apple.com/documentation/iousbhost)
- [Stats battery reader](https://github.com/exelban/stats/blob/master/Modules/Battery/readers.swift)
- [libimobiledevice diagnostics_relay protocol](https://github.com/libimobiledevice/libimobiledevice/blob/master/src/diagnostics_relay.c)
- [pymobiledevice3 diagnostic requests](https://github.com/doronz88/pymobiledevice3/blob/master/pymobiledevice3/services/diagnostics.py)
- [pymobiledevice3 iOS temperature discussion](https://github.com/doronz88/pymobiledevice3/discussions/621)
- [ios-deploy MobileDevice declarations](https://github.com/ios-control/ios-deploy/blob/master/src/ios-deploy/MobileDevice.h)
- [mobdevim declarations](https://github.com/DerekSelander/mobdevim/blob/master/mobdevim/misc/ExternalDeclarations.h)
- [iOS raw battery capacity](https://maydur.st/2022-03-30-ios-battery/)
