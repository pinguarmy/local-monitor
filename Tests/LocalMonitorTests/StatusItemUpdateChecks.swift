import Foundation
import AppKit
import BatteryCore
import SystemCore

// Status item rules that keep the menu bar quiet: a title whose width does not depend on the
// number of digits, the "what changed" rule that lets an update skip the button, the cached
// images, and the reading a load sample is reduced to before it may wake the main thread.

private func load(cpu: Double?, memoryPercent: Double? = 50) -> SystemLoadSample {
    SystemLoadSample(timestamp: Date(), cpuUsagePercent: cpu,
                     memoryUsedBytes: memoryPercent.map { UInt64(($0 * 10).rounded()) },
                     memoryTotalBytes: memoryPercent == nil ? nil : 1000)
}

/// The reading the sampler would deliver for a load sample (what the status item is given).
private func reading(cpu: Double?, memoryPercent: Double? = 50) -> MenuBarReading {
    MenuBarReading(cpuPercent: StatusItemPresentation.wholePercentValue(cpu),
                   memoryPercent: StatusItemPresentation.wholePercentValue(memoryPercent))
}

/// Width of a title in the font the status item button uses.
private func titleWidth(_ text: String) -> Double {
    let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    return Double(NSAttributedString(string: text, attributes: [.font: font]).size().width)
}

@MainActor
func runStatusItemUpdateChecks(_ check: (Bool, String) -> Void) {
    let absent = BatterySnapshot(isPresent: false, availability: .absent)
    let figureSpace = "\u{2007}"

    // Padding: one-digit values take the room of two digits; "100%" may be wider.
    check(StatusItemPresentation.figureSpace == figureSpace, "padding uses U+2007 FIGURE SPACE")
    check(StatusItemPresentation.paddedPercent(0) == figureSpace + "0%"
            && StatusItemPresentation.paddedPercent(9) == figureSpace + "9%", "one digit is padded")
    check(StatusItemPresentation.paddedPercent(10) == "10%" && StatusItemPresentation.paddedPercent(99) == "99%",
          "two digits are not padded")
    check(StatusItemPresentation.paddedPercent(100) == "100%", "100% is not padded")
    check(StatusItemPresentation.wholePercentValue(8.6) == 9 && StatusItemPresentation.wholePercentValue(-2) == 0
            && StatusItemPresentation.wholePercentValue(250) == 100 && StatusItemPresentation.wholePercentValue(nil) == nil
            && StatusItemPresentation.wholePercentValue(Double.nan) == nil, "whole percent value: rounded, clamped, nil when invalid")

    L10n.language = .english
    for metric in [MenuBarMetric.cpu, .memory] {
        let tag = metric.rawValue
        func title(_ percent: Double?) -> String {
            StatusItemPresentation.content(metric: metric, battery: absent,
                                           reading: reading(cpu: percent, memoryPercent: percent)).title
        }
        check(title(7) == " " + figureSpace + "7%", "one-digit title is padded (\(tag))")
        check(title(42) == " 42%", "two-digit title is unchanged (\(tag))")
        check(title(100) == " 100%", "100% title (\(tag))")
        check(title(nil) == StatusItemPresentation.placeholderTitle, "placeholder title (\(tag))")
        check(title(7).count == title(42).count && title(nil).count == title(42).count,
              "one digit, two digits and the placeholder have the same number of characters (\(tag))")
        // In the button's font a figure space and a figure dash are exactly one digit wide.
        let reference = titleWidth(title(42))
        for percent in [0.0, 1, 5, 9, 10, 11, 47, 88, 99] {
            check(abs(titleWidth(title(percent)) - reference) < 0.01, "title width is constant at \(Int(percent))% (\(tag))")
        }
        check(abs(titleWidth(title(nil)) - reference) < 0.01, "placeholder is as wide as a two-digit value (\(tag))")
        check(titleWidth(title(100)) > reference, "100% is wider (\(tag))")
        // The padding is for the eye only: tooltip and accessibility text stay unpadded.
        let content = StatusItemPresentation.content(metric: metric, battery: absent, reading: reading(cpu: 7, memoryPercent: 7))
        check(!content.toolTip.contains(figureSpace) && !content.accessibilityValue.contains(figureSpace)
                && content.toolTip.contains("7%") && content.accessibilityValue.contains("7%"),
              "tooltip and accessibility value are not padded (\(tag))")
    }
    // Battery mode pads like the other percentages, so the item keeps its width from 5% to 50%.
    let low = BatterySnapshot(isPresent: true, percentage: 5, powerSource: "Battery Power", isCharging: false)
    check(StatusItemPresentation.content(metric: .battery, battery: low, reading: nil).title == " \u{2007}5%",
          "battery title is padded like the others")
    check(StatusItemPresentation.content(metric: .iconOnly, battery: low, reading: nil).title == "", "icon only has no title")

    // The reading a sample is reduced to: only a change of it needs the main thread.
    var builder = MenuBarReadingBuilder()
    check(builder.reading(metric: .cpu, load: load(cpu: 23.4)) == MenuBarReading(cpuPercent: 23), "cpu reading")
    check(builder.reading(metric: .cpu, load: load(cpu: nil)) == MenuBarReading(), "cpu before the first delta")
    check(builder.reading(metric: .memory, load: load(cpu: nil, memoryPercent: 60.4)) == MenuBarReading(memoryPercent: 60),
          "memory reading")
    check(builder.reading(metric: .memory, load: load(cpu: 5, memoryPercent: nil)) == MenuBarReading(), "memory not read")
    check(builder.reading(metric: .cpu, load: load(cpu: 23.4)) == builder.reading(metric: .cpu, load: load(cpu: 22.6)),
          "samples with the same whole percent give equal readings")
    check(builder.reading(metric: .battery, load: load(cpu: 23)) == MenuBarReading()
            && builder.reading(metric: .iconOnly, load: load(cpu: 23)) == MenuBarReading(),
          "battery and icon only show no load number")
    // Title, tooltip and accessibility value depend on the sample only through that number.
    for metric in [MenuBarMetric.cpu, .memory] {
        let first = StatusItemPresentation.content(metric: metric, battery: absent, reading: reading(cpu: 23.4, memoryPercent: 23.4))
        let same = StatusItemPresentation.content(metric: metric, battery: absent, reading: reading(cpu: 22.6, memoryPercent: 22.6))
        let next = StatusItemPresentation.content(metric: metric, battery: absent, reading: reading(cpu: 23.6, memoryPercent: 23.6))
        check(first == same, "samples with the same displayed percent give equal content (\(metric.rawValue))")
        check(first != next, "a different displayed percent gives different content (\(metric.rawValue))")
    }

    // What an update has to touch.
    let cpu23 = StatusItemPresentation.content(metric: .cpu, battery: absent, reading: reading(cpu: 23))
    let cpu24 = StatusItemPresentation.content(metric: .cpu, battery: absent, reading: reading(cpu: 24))
    let memory = StatusItemPresentation.content(metric: .memory, battery: absent, reading: reading(cpu: 23, memoryPercent: 23))
    check(StatusItemPresentation.changes(from: nil, to: cpu23) == .all, "first update applies everything")
    check(StatusItemPresentation.changes(from: cpu23, to: cpu23).isEmpty, "unchanged content touches nothing")
    check(StatusItemPresentation.changes(from: cpu23, to: cpu24) == [.title, .toolTip, .accessibilityValue],
          "a new number never replaces the image")
    check(StatusItemPresentation.changes(from: cpu23, to: memory) == [.image, .toolTip, .accessibilityValue],
          "another metric with the same number replaces the image and keeps the title")
    let charging = BatterySnapshot(isPresent: true, percentage: 80, powerSource: "AC Power", isCharging: true)
    let notCharging = BatterySnapshot(isPresent: true, percentage: 80, powerSource: "AC Power", isCharging: false)
    let batteryCharging = StatusItemPresentation.content(metric: .battery, battery: charging, reading: nil)
    let batteryIdle = StatusItemPresentation.content(metric: .battery, battery: notCharging, reading: nil)
    check(StatusItemPresentation.changes(from: batteryIdle, to: batteryCharging).contains(.image)
            && !StatusItemPresentation.changes(from: batteryIdle, to: batteryCharging).contains(.title),
          "plugging in changes the image, not the title")
    // A battery re-read with a new timestamp and nothing else new is not a change.
    let later = BatterySnapshot(timestamp: Date().addingTimeInterval(5), isPresent: true, percentage: 80,
                                powerSource: "AC Power", isCharging: false)
    check(StatusItemPresentation.changes(from: batteryIdle,
                                         to: StatusItemPresentation.content(metric: .battery, battery: later, reading: nil)).isEmpty,
          "a battery refresh with the same reading touches nothing")

    // Image cache: one lookup per symbol, the same instance afterwards, unknown names remembered.
    let images = StatusItemImageCache()
    let first = images.firstAvailable(["no.such.symbol.local-monitor", "cpu"])
    check(first?.name == "cpu" && images.lookupCount == 2, "fallback resolves with one lookup per name")
    let again = images.firstAvailable(["no.such.symbol.local-monitor", "cpu"])
    check(again?.image === first?.image && images.lookupCount == 2, "resolved and missing symbols are not looked up again")
    check(images.symbol("no.such.symbol.local-monitor") == nil && images.lookupCount == 2, "a missing symbol stays missing")
    let plain = images.image(for: batteryIdle)
    let bolt = images.image(for: batteryCharging)
    check(plain?.name == BatteryPresentation.pluggedInSymbol && bolt?.name == "battery.75",
          "plugged in but not charging shows the plug; charging the battery glyph with the bolt")
    check(plain != nil && bolt != nil && plain?.image !== bolt?.image, "charging uses a composed image")
    check(bolt?.image.isTemplate == true && bolt?.image.size == NSSize(width: 32, height: 14), "composed image is a 32x14 template")
    check(images.image(for: batteryCharging)?.image === bolt?.image && images.image(for: batteryIdle)?.image === plain?.image,
          "the same content gets the same image instance")
    let lookups = images.lookupCount
    _ = images.image(for: batteryCharging)
    _ = images.image(for: cpu23)
    check(images.lookupCount == lookups, "cached images need no further lookups")
    check(images.image(for: StatusItemContent(symbols: ["no.such.symbol.local-monitor"], title: "", toolTip: "",
                                              accessibilityValue: "", showsChargingIndicator: true)) == nil,
          "no image when no candidate resolves")
}

/// The hover observer reports a pointer that stays, not one that passes.
@MainActor
func runHoverObserverChecks(_ check: (Bool, String) -> Void) {
    var reports = 0
    let observer = StatusItemHoverObserver(dwell: 0.03)
    observer.onDwell = { reports += 1 }

    observer.pointerEntered()
    check(reports == 0, "nothing is reported before the dwell elapses")
    check(pumpMainRunLoop(timeout: 2) { reports == 1 }, "a pointer that stays is reported once")
    pumpMainRunLoop(timeout: 0.1) { false }
    check(reports == 1, "one arrival gives one report")

    observer.pointerEntered()
    observer.pointerExited()
    pumpMainRunLoop(timeout: 0.15) { false }
    check(reports == 1, "a pointer that leaves within the dwell is not reported")

    observer.pointerEntered()
    observer.pointerEntered()
    pumpMainRunLoop(timeout: 0.15) { false }
    check(reports == 2, "entering twice without leaving still gives a single report")
    check(observer.enteredCount == 4 && observer.dwellCount == 2, "arrivals and dwells are counted for --hover-test")

    check(StatusItemHoverObserver.defaultDwell >= 0.05 && StatusItemHoverObserver.defaultDwell <= 0.2,
          "the default dwell filters a pass and still precedes a click")
}
