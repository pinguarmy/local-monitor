# Privacy

Local Monitor reads system counters and battery information locally. It does not make network requests, upload data or save a history. Readings are taken while you look at a tab; if you set the menu bar item to a CPU, memory, core or network style, one light reading is also taken every few seconds in the background. Charts keep the last two minutes in memory and are gone when the app quits. Nothing read is written to disk.

## Data access

- Mac power, battery, power adapter wattage and, where the battery driver publishes it, the whole Mac's power.
- CPU (total and per core), GPU, memory composition and paging, disk capacity and read/write counters, network counters per interface.
- Volume names of the startup disk and mounted local volumes. These are names you or a disk image chose.
- The chip name, core counts, memory size, macOS version and build, and the model identifier (for example Mac14,2), shown in the panel's header and included in its copy action. The CLI's `--host` section adds the kernel release and boot time.
- Wi-Fi link quality: signal and noise, transmit rate, channel, band, width and mode. The network name (SSID), BSSID and all addresses are never read, so the app needs no Location permission.
- The current user's running processes: their names, the app each belongs to, memory footprint, CPU time, energy and disk counters, read with public libproc calls only while the Memory tab or the System tab's top lines are visible. Executable paths are reduced to names inside the reader; paths, arguments and environment are never read or shown. Processes of other users are only counted.
- Temperatures of the processor, SSD and battery from the system's temperature sensors (experimental). Only temperature sensors are matched; no keyboard, pointer or other input events are read.
- Battery charge and charging state of Bluetooth accessories, by kind (earbuds and case, keyboard, mouse, trackpad) (experimental). Their user-assigned names and identifiers are never read.
- Connected mobile-device model codes, OS versions and battery status.

The app does not scan user directories or read network traffic contents, destination addresses, photos, messages, user-assigned device names, computer or user names, serial numbers, UDIDs or pairing records. Diagnostic replies are processed in memory; only allowlisted numeric fields are retained, and other properties are neither output nor saved.

The app stores one preference, the menu bar choice, in its own macOS preferences. Launch at Login is off by default. Turning it on registers the app itself with macOS as a login item; it stores no data of its own and can be turned off in the app or in System Settings.

The CLI writes snapshots to the terminal. Preview commands render the app's own view to a specified file. Check model, timestamp and status information, volume names and process names before sharing these outputs or a copied machine summary.

Report privacy issues through the repository's private vulnerability reporting feature. Do not publish raw device trees or pairing records.
