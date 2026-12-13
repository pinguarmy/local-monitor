import AppKit
import Darwin

/// `--bench <seconds>`: measures what this process itself costs and prints one `BENCH` line.
///
/// Without `--bench-panel` only the menu bar item runs (combine with `--menu-bar-metric`).
/// With `--bench-panel` the panel is opened on `--preview-page` (default: the first tab) and
/// stays open; the popover is transient, so `panel_shown_at_end=false` means something else
/// took focus and the run should be repeated. `--bench-prewarm` runs the panel pre-warm 0.3 s
/// before the panel opens (or would open), as if the pointer had reached the status item
/// first; without it `toggle_ms` is the cost of a click that nothing announced.
///
/// Fields: `launch_ms` process start to harness start; `toggle_ms` the synchronous part of
/// opening the panel; `first_sample_ms` / `first_cpu_ms` until the first system snapshot and the
/// first one carrying a CPU percentage (panel runs only, `-1` when not observed within 4 s);
/// then, over the steady window that starts after a 4 s settle: `cpu_ms` (user + system),
/// `interrupt_wakeups`, `idle_wakeups`, and `footprint_kb` at the end of the window; finally
/// `reopen_ms`, the synchronous part of opening the panel a second time (panel runs only; `-1`
/// when the first close had not completed, which is always the case on a locked screen);
/// then the measured cost of the readers over the whole run: `process_reads`,
/// `process_ms_mean` and `process_ms_max` (the process sweep on its queue), `menu_reads` and
/// `menu_read_ms` (the recorder's reads that fed the menu bar style and the mean time of one on
/// its queue, `-1` without reads); last,
/// `status_updates`, the menu bar item updates in the steady window that touched the button.
/// Each costs about 30 ms of CPU on an M2, which is most of what a number style costs, so
/// compare `cpu_ms` between runs only together with it: a memory run on a Mac whose memory use
/// moves draws more often than one whose memory stays put, whatever else is the same. `items`
/// is what the menu bar showed, left to right (developer mode's `--menu-bar-items`).
extension HarnessOptions {
    var benchSeconds: TimeInterval? {
        value(after: "--bench").flatMap { TimeInterval($0) }.flatMap { $0 > 0 ? min($0, 600) : nil }
    }
    var benchPanel: Bool { arguments.contains("--bench-panel") }
    var benchPrewarm: Bool { arguments.contains("--bench-prewarm") }
}

private enum BenchProbe {
    static func cpuMilliseconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return -1 }
        func ms(_ time: timeval) -> Double { Double(time.tv_sec) * 1000 + Double(time.tv_usec) / 1000 }
        return ms(usage.ru_utime) + ms(usage.ru_stime)
    }

    static func wakeups() -> (interrupt: UInt64, idle: UInt64)? {
        var info = task_power_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return (info.task_interrupt_wakeups, info.task_platform_idle_wakeups)
    }

    static func footprintKilobytes() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1024) : -1
    }

    /// Milliseconds since this process was started, from the kernel's start time.
    static func millisecondsSinceProcessStart() -> Double {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var now = timeval()
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, gettimeofday(&now, nil) == 0 else { return -1 }
        let start = info.kp_proc.p_starttime
        return Double(now.tv_sec - start.tv_sec) * 1000 + Double(now.tv_usec - start.tv_usec) / 1000
    }
}

extension AppDelegate {
    func runBench(seconds: TimeInterval, options: HarnessOptions) {
        let launchMs = BenchProbe.millisecondsSinceProcessStart()
        let settle: TimeInterval = 4
        var toggleMs = -1.0
        var firstSampleMs = -1.0
        var firstCPUMs = -1.0
        var latencyTimer: Timer?
        if options.benchPrewarm {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [self] in prewarmPanel() }
        }
        // One second for the menu bar item to settle before the panel opens.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            if options.benchPanel {
                if let page = options.previewPage { monitor.page = page }
                let opened = ProcessInfo.processInfo.systemUptime
                let openedAt = Date()
                togglePanel()
                toggleMs = (ProcessInfo.processInfo.systemUptime - opened) * 1000
                // Latency polling ends before the steady window starts, so it is not measured.
                let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] timer in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let elapsed = (ProcessInfo.processInfo.systemUptime - opened) * 1000
                        if let snapshot = self.monitor.system, snapshot.timestamp >= openedAt {
                            if firstSampleMs < 0 { firstSampleMs = elapsed }
                            if firstCPUMs < 0, snapshot.cpu?.usagePercent != nil { firstCPUMs = elapsed }
                        }
                        if firstCPUMs >= 0 || elapsed > (settle - 0.5) * 1000 { timer.invalidate() }
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                latencyTimer = timer
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [self] in
                latencyTimer?.invalidate()
                let cpuStart = BenchProbe.cpuMilliseconds()
                let wakeStart = BenchProbe.wakeups()
                let updatesStart = statusUpdateCount
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
                    let cpu = BenchProbe.cpuMilliseconds() - cpuStart
                    let wakeEnd = BenchProbe.wakeups()
                    let interrupt = wakeStart.flatMap { start in wakeEnd.map { Int64($0.interrupt) - Int64(start.interrupt) } } ?? -1
                    let idle = wakeStart.flatMap { start in wakeEnd.map { Int64($0.idle) - Int64(start.idle) } } ?? -1
                    let shown = popover.isShown
                    let updates = statusUpdateCount - updatesStart
                    func f(_ value: Double) -> String { String(format: "%.1f", value) }
                    let line = "BENCH panel=\(options.benchPanel) page=\(monitor.page.rawValue) metric=\(menuBar.metric.rawValue) seconds=\(Int(seconds)) launch_ms=\(f(launchMs)) toggle_ms=\(f(toggleMs)) first_sample_ms=\(f(firstSampleMs)) first_cpu_ms=\(f(firstCPUMs)) cpu_ms=\(f(cpu)) interrupt_wakeups=\(interrupt) idle_wakeups=\(idle) footprint_kb=\(BenchProbe.footprintKilobytes()) panel_shown_at_end=\(shown)"
                    let finish: (Double) -> Void = { [self] reopenMs in
                        let cost = monitor.processStore.cost
                        print(line + " reopen_ms=\(f(reopenMs)) process_reads=\(cost.reads) process_ms_mean=\(f(cost.meanMilliseconds)) process_ms_max=\(f(cost.maximumMilliseconds)) menu_reads=\(monitor.recorder.menuReadCount) menu_read_ms=\(String(format: "%.3f", monitor.recorder.meanMenuReadMilliseconds ?? -1)) status_updates=\(updates) items=\(menuBarItems.map { $0.rawValue }.joined(separator: "+"))")
                        if popover.isShown { popover.performClose(nil) }
                        applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
                        fflush(stdout)
                        exit(options.benchPanel && !shown ? 1 : 0)
                    }
                    guard options.benchPanel, shown else { return finish(-1) }
                    // Second open: close, let the close animation finish, then time reopening.
                    popover.performClose(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
                        // Still shown: a toggle would close the panel, not reopen it.
                        guard !popover.isShown else { return finish(-1) }
                        let reopened = ProcessInfo.processInfo.systemUptime
                        togglePanel()
                        let reopenMs = (ProcessInfo.processInfo.systemUptime - reopened) * 1000
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { finish(reopenMs) }
                    }
                }
            }
        }
    }
}
