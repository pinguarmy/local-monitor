# Security

This is an early Beta release. Report security issues through GitHub's private vulnerability reporting feature. If unavailable, open an issue without sensitive details to request a private contact channel. Do not publish tokens, serial numbers, pairing records or raw diagnostic replies.

## Permissions and operations

The app does not require root, pair or trust devices automatically, install device-side software, or change charging, fans, sleep or system security settings. Device communication sends a fixed battery IORegistry read to iPhones and iPads that are already paired with this Mac, over USB or, when Finder already shows the device over Wi-Fi, over that network connection; the app never creates a pairing. There is no arbitrary request interface and no Restart, Shutdown, Sleep or property-write command.

There is no network service, automatic updater, third-party runtime dependency, account or embedded credential. The optional Launch at Login toggle registers the app itself through the public SMAppService API; no helper, agent or daemon is installed. The software is provided as-is under the MIT License.

## Known risks

MobileDevice is a non-public system interface. Its ABI and behavior may change. Native calls run off the main thread; a timeout lets the UI return, and a single-task gate prevents repeated calls from accumulating. Socket and loop deadlines provide additional limits. These measures cannot forcibly terminate a private-framework hang or isolate a native crash. Restart the app if necessary.

Device diagnostics run only while the Devices tab is open: when you open it, when a device connects or disconnects, when you refresh it, and every 30 seconds while it stays visible (60 seconds in Low Power Mode). A read over Wi-Fi is slower than over USB and has a longer deadline (8 seconds per read); a sleeping phone may miss it, and its card then shows the last reading as stale. The device-notification subscription and the other watchers (IOKit USB notifications, the display reconfiguration callback, a CoreAudio device-list listener and GameController connect notifications) exist only while the tab is visible. You can use the other tabs without using the experimental device feature; closing the panel or leaving the tab stops device reads.

Replies are limited to 256 KiB and only allowlisted numeric fields at a specific nested path are extracted. Values are checked for type, range and source-specific units, but untested systems and firmware may change their meaning. Do not use these readings for medical, safety or repair decisions.

Two other experimental readers use undocumented functions, each resolved at run time with dlsym so that a missing symbol only hides the value:

- Temperatures use four IOKit HID functions (IOHIDEventSystemClientCreate, IOHIDEventSystemClientSetMatching, IOHIDServiceClientCopyEvent, IOHIDEventGetFloatValue). The client is matched to temperature sensors only (vendor usage page 0xff00, usage 5) and never scheduled on a run loop, so no keyboard, pointer or other input event is delivered to the app. The public HID client lists the same sensors but returns no values. The SMC is not used.
- Accessory batteries use IOPSCopyPowerSourcesByType, which IOKit exports without a public header, and keep only kind, name, charge and charging state; identifiers and addresses are never copied.

These readers run only while the tab that shows them is visible (temperatures on System every 10 seconds, accessories on Devices every 30 seconds).

GPU time by app (the command-line `--gpu-apps` section and Developer Mode's GPU-by-app block) reads the GPU driver's per-client time counters, undocumented registry properties that can disappear in any macOS release (the section then says it is unsupported, and the block shows only its name). Whether a camera is in use (`--activity` and Developer Mode's microphone and camera block) comes from asking CoreMediaIO whether a camera is running: the first query in a process loads Apple's camera plug-ins into it, and no camera is opened. Whether an audio device is in use (the Devices tab's audio rows, the microphone and `--activity`) comes from CoreAudio's device state, which makes the audio daemon run a permission preflight that never prompts.

The list of all connected Bluetooth devices uses the public IOBluetooth framework, only after you turn on “Show all Bluetooth devices” and allow the macOS Bluetooth permission. It reads the names and device classes of paired devices that are connected; it does not connect to devices, query their services or read their addresses.

## Signing

Downloads are ad-hoc signed, without Developer ID signing or Apple notarization. Universal packages contain arm64 and x86_64 code in one bundle. Check the source and SHA-256 checksum. Do not disable Gatekeeper or SIP to run the app. Available open options depend on macOS version and policy.
