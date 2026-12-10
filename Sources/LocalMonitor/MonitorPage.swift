import Foundation

/// Panel tabs, in tab order (⌘1…⌘4). Raw values double as `--preview-page` arguments.
enum MonitorPage: String, CaseIterable {
    case system
    case memory
    case power
    case devices

    var label: String { L10n.pageLabel(self) }

    /// The tab's position in the strip, 0-based; also the id of its `DSTabItem`.
    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// A `--preview-page` argument: a raw value, or "battery", the name the Power tab had
    /// before, so older scripts keep working.
    init?(argument: String) {
        if argument == "battery" {
            self = .power
        } else if let page = MonitorPage(rawValue: argument) {
            self = page
        } else {
            return nil
        }
    }

    /// The tab at a strip position; nil outside the strip.
    static func at(index: Int) -> MonitorPage? {
        allCases.indices.contains(index) ? allCases[index] : nil
    }
}
