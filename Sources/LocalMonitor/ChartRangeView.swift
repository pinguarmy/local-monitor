import SwiftUI

/// The chart range of the System, Memory and Power tabs, one for all and for every chart on
/// them; for the session only, like the list | map toggle. It also says where the history
/// comes from (the recorder on or off), for the note next to the range.
@MainActor
final class ChartRangeState: ObservableObject {
    @Published private(set) var range: ChartRange = .twoMinutes
    @Published private(set) var recording = true

    func select(_ range: ChartRange) {
        if range != self.range { self.range = range }
    }

    func setRecording(_ recording: Bool) {
        if recording != self.recording { self.recording = recording }
    }
}

/// "History  recorded in background  [2m | 10m | 1h | 24h]": the row above the charts of the
/// System, Memory and Power tabs, in the grammar of a section header with its view toggle.
/// While the recorded history does not reach back over the whole range yet, the note says since
/// when ("recorded since 00:58"), so a chart that is empty on its left is not read as idle.
@MainActor
struct ChartRangeRow: View {
    @ObservedObject var state: ChartRangeState
    /// The time of the chart's first reading when it is later than the window's start.
    var since: Date? = nil
    /// Called after a new range was chosen (the pages forget the hovered chart positions).
    var changed: () -> Void = {}

    /// Below the CPU or memory header that follows it, as a second header line.
    static let bottomGap: CGFloat = 8

    var body: some View {
        DSSectionHeader(L10n.historySection, meta: [.note(Self.note(recording: state.recording, since: since))],
                        bottomGap: Self.bottomGap) {
            DSViewToggle(labels: ChartRange.allCases.map { $0.label }, selection: state.range.rawValue,
                         spoken: ChartRange.allCases.map { L10n.chartRangeSpoken($0) }) { index in
                guard let range = ChartRange(rawValue: index), range != state.range else { return }
                state.select(range)
                changed()
            }
        }
    }

    /// "recorded in background", "recorded since 00:58" or "while the panel is open".
    static func note(recording: Bool, since: Date?) -> String {
        guard recording else { return L10n.historyPanelOnly }
        return since.map { L10n.historyRecordedSince(MonitorFormat.shortClock($0)) } ?? L10n.historyRecorded
    }
}
