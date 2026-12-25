# Privacy

Local Monitor reads system counters and battery information locally. It does not make network requests, upload data or save a history. Readings are taken while you look at a tab. Unless you turn off Record in Background, a light recorder also reads CPU, GPU, memory, network and disk counters and the battery's power every 2 seconds while the panel is closed, so the charts have no gaps; it goes on while the display is off, the screen is locked or another user's session is in front, and pauses while the Mac sleeps. Chart history is kept in memory for up to 24 hours and is gone when the app quits. Nothing read is written to disk.

## Data access

- Mac power, battery, power adapter wattage and, where the battery driver publishes it, the whole Mac's power.
- CPU (total and per core), GPU, memory composition and paging, disk capacity and read/write counters, network counters per interface.
- Volume names of the startup disk and mounted local volumes. These are names you or a disk image chose.
- The chip name, core counts, memory size, macOS version and build, and the model identifier (for example Mac14,2), shown in the panel's header and included in its copy action. The CLI's `--host` section adds the kernel release and boot time.
- Wi-Fi link quality: signal and noise, transmit rate, channel, band, width and mode. The network name (SSID), BSSID and all addresses are never read, so the app needs no Location permission.
- The current user's running processes: their names, the app each belongs to, memory footprint, CPU time, energy and disk counters, read with public libproc calls only while the Memory tab or the System tab's top lines are visible. Executable paths are reduced to names inside the reader; paths, arguments and environment are never read or shown. Processes of other users are only counted.
- Temperatures of the processor, SSD and battery from the system's temperature sensors (experimental). Only temperature sensors are matched; no keyboard, pointer or other input events are read.
- Battery charge and charging state of Bluetooth accessories, with their kind and name (experimental).
- iPhones and iPads connected by USB or visible over Wi-Fi through an existing pairing: their name, model code, OS version and battery status.
- USB devices (product and vendor name, kind, link speed, bus power), displays (name, resolution, refresh rate), audio devices (name, direction, transport, sample rate, which is the default, and whether some app is using the device, without naming the app) and game controllers (name, battery).
- Only if you turn on “Show all Bluetooth devices”, and only after you allow it in the macOS prompt: the names and kinds of connected Bluetooth devices.
- Activity: the times of the last sleep and wake, the seconds since the last keyboard or pointer input (one number, no events), the thermal pressure level, process and thread counts, whether any app uses a microphone or camera (no device is opened and no app is named), and the current user's apps by GPU time (other users' processes are only counted). The panel reads the process and thread counts for the Memory tab's note and the wake time for the Uptime tooltip; the rest only for a Developer Mode block that shows it, while it is visible, or in the command-line tool's `--activity` and `--gpu-apps` sections, when you name them.

Device names are the ones you or the manufacturer gave the device, and often include a person's first name. Hide Device Names in the ⋯ menu replaces them with the device's kind in the panel and in everything copied; the CLI has `--hide-names`.

The app does not scan user directories or read network traffic contents, destination addresses, photos, messages, computer or user names, serial numbers, UDIDs, ECIDs, MAC or Bluetooth addresses, audio device UIDs, display IDs, USB serial, vendor or product numbers, or pairing records. Diagnostic replies are processed in memory; only allowlisted numeric fields are retained, and other properties are neither output nor saved.

The app stores its settings in its own macOS preferences: the menu bar choice, Record in Background, Hide Device Names, “Show all Bluetooth devices”, and Developer Mode with its layout (block names, sizes and tab names you typed) and menu bar composition. Launch at Login is off by default. Turning it on registers the app itself with macOS as a login item; it stores no data of its own and can be turned off in the app or in System Settings.

The CLI writes snapshots to the terminal. Preview commands render the app's own view to a specified file. Copy Layout puts the layout's JSON on the clipboard: block names, sizes and your tab names, never a reading. Check model, timestamp and status information, volume names, process names and device names before sharing these outputs or a copied machine summary.

Report privacy issues through the repository's private vulnerability reporting feature. Do not publish raw device trees or pairing records.
