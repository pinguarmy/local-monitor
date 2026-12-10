import SwiftUI

/// The chart range of the System and Memory tabs, one for both and for every chart on them;
/// for the session only, like the list | map toggle. It also says where the history comes
/// from (the recorder on or off), for the note next to the range.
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
/// System and Memory tabs, in the grammar of a section header with its view toggle.
@MainActor
struct ChartRangeRow: View {
    @ObservedObject var state: ChartRangeState
    /// Called after a new range was chosen (the pages forget the hovered chart positions).
    var changed: () -> Void = {}

    /// Below the CPU or memory header that follows it, as a second header line.
    static let bottomGap: CGFloat = 8

    var body: some View {
        DSSectionHeader(L10n.historySection,
                        meta: [.note(state.recording ? L10n.historyRecorded : L10n.historyPanelOnly)],
                        bottomGap: Self.bottomGap) {
            DSViewToggle(labels: ChartRange.allCases.map { $0.label }, selection: state.range.rawValue,
                         spoken: ChartRange.allCases.map { L10n.chartRangeSpoken($0) }) { index in
                guard let range = ChartRange(rawValue: index), range != state.range else { return }
                state.select(range)
                changed()
            }
        }
    }
}
