import Foundation

/// Time on the charts, taken from the samples' own timestamps. The histories are not evenly
/// spaced: they are kept across panel closes with one gap sample however long the panel was
/// closed, each session adds early reads at 0.25 s and 1 s, and Low Power Mode changes the
/// interval in the middle of a history. So a sample's age is never `samplesAgo × interval`.
enum ChartTime {
    /// Seconds between the sample `samplesAgo` before the newest of `times` and the newest
    /// one; nil when there is no such sample. `times` is aligned with the chart's samples,
    /// oldest first; a chart window is a suffix of them, so counting from the newest end is
    /// the same in both.
    static func age(samplesAgo: Int, times: [Date]) -> TimeInterval? {
        guard samplesAgo >= 0, samplesAgo < times.count, let newest = times.last else { return nil }
        let age = newest.timeIntervalSince(times[times.count - 1 - samplesAgo])
        return age.isFinite && age >= 0 ? age : nil
    }

    /// The section header's read-out of a hovered sample in the DS grammar: "−0:42" from the
    /// timestamps, then the values (`DSChartHover.readoutItems` without its own time). On a
    /// range drawn from buckets the time is the bucket's start as a time of day ("14:32:10"
    /// for the 10-second buckets of the hour, "14:32" for the minutes of the day).
    static func readoutItems(_ reading: DSChartReading, times: [Date], unit: DSSeriesUnit,
                             prefixes: [String] = [], range: ChartRange = .twoMinutes) -> [DSMetaItem] {
        var items = DSChartHover.readoutItems(reading, interval: .nan, unit: unit, prefixes: prefixes)
        if let text = timeText(samplesAgo: reading.samplesAgo, times: times, range: range) {
            items.insert(.note(text), at: 0)
        }
        return items
    }

    /// The time of the hovered sample or bucket: its age ("−0:42") on the 2- and 10-minute
    /// ranges, the bucket's time of day on the others. Nil without such a sample.
    static func timeText(samplesAgo: Int, times: [Date], range: ChartRange) -> String? {
        switch range {
        case .twoMinutes, .tenMinutes:
            return age(samplesAgo: samplesAgo, times: times).map { DSChartHover.timeText(samplesAgo: 1, interval: $0) }
        case .oneHour, .oneDay:
            guard samplesAgo >= 0, samplesAgo < times.count else { return nil }
            let time = times[times.count - 1 - samplesAgo]
            return range == .oneHour ? MonitorFormat.clock(time) : MonitorFormat.shortClock(time)
        }
    }

    /// What a window of `capacity` samples spans: `capacity × interval` while the samples are
    /// that regular, else the real span from the oldest sample to the newest when it is longer
    /// (the panel was closed in between, or Low Power Mode stretched the interval).
    static func windowSeconds(times: [Date], capacity: Int, interval: TimeInterval) -> TimeInterval {
        let nominal = Double(max(1, capacity)) * max(0, interval)
        guard let first = times.first, let last = times.last else { return nominal }
        let span = last.timeIntervalSince(first)
        return span.isFinite ? max(nominal, span) : nominal
    }

    /// Whether the samples are about `interval` apart, so a label in the middle of the window
    /// can say half its span. A quarter of slack and a second for the early reads.
    static func isRegular(times: [Date], interval: TimeInterval) -> Bool {
        guard times.count > 1, let first = times.first, let last = times.last else { return true }
        return last.timeIntervalSince(first) <= Double(times.count - 1) * interval * 1.25 + 1
    }

    /// A trace needs this many readings in its newest run before it is drawn as a line.
    static let minimumRun = 3

    /// The samples a chart draws. The newest run of readings (after the last gap) is drawn as
    /// a line only from `minimumRun` readings on; before that only its newest reading stays,
    /// which the DS charts draw as the last-sample dot. One or two readings at the right edge
    /// would draw a stub, a diamond or a block that reads as a glitch, not as data. Older runs
    /// are untouched, and the array keeps its length so every series stays aligned.
    static func display(_ samples: [Double?]) -> [Double?] {
        let run = trailingRun(samples)
        guard run.count > 0, run.count < minimumRun else { return samples }
        var shown = samples
        for index in run.dropLast() { shown[index] = nil }
        return shown
    }

    /// The mirror chart: each direction as `display`, on its own, because the reader measures
    /// them separately and one of them can miss a sample (an interface reset in that direction)
    /// while the other is measured. While both newest runs are still short, only the download's
    /// dot is drawn, so the upload's ring never sits on it.
    static func displayMirror(download: [Double?], upload: [Double?]) -> (download: [Double?], upload: [Double?]) {
        var up = display(upload)
        let downRun = trailingRun(download).count
        let upRun = trailingRun(upload).count
        if downRun > 0, downRun < minimumRun, upRun > 0, upRun < minimumRun, let last = up.indices.last {
            up[last] = nil
        }
        return (display(download), up)
    }

    /// Indices of the newest readings up to the last gap (or the start).
    private static func trailingRun(_ samples: [Double?]) -> [Int] {
        var indices: [Int] = []
        var index = samples.count - 1
        while index >= 0, let value = samples[index], value.isFinite {
            indices.append(index)
            index -= 1
        }
        return indices.reversed()
    }
}
