import RigDomain
import SwiftUI

struct SeatSettings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var settings = store.settings
        let rule = settings.compactionRule
        let day = rule.window == .day
        Form {
            Section {
                Picker("Count", selection: $settings.compactionWindow) {
                    Text("Since the conversation started").tag(CompactionWindow.total)
                    Text("In the last 24 hours").tag(CompactionWindow.day)
                }
                // Each window keeps its own pair, so switching restores the pair last set for it.
                ThresholdRow(
                    title: "Warning threshold", caption: "Below this, a seat has no mark.",
                    value: day ? $settings.compactionsDayWarn : $settings.compactionsWarn,
                    range: rule.thresholds.warnRange, rule: rule)
                ThresholdRow(
                    title: "Overcompacted threshold",
                    caption: day ? "At this pace the seat may need a fresh start." : "The seat may need a fresh start.",
                    value: day ? $settings.compactionsDayHigh : $settings.compactionsHigh,
                    range: rule.thresholds.highRange, rule: rule)
            } header: {
                Text("Compaction mark")
            } footer: {
                Text(
                    "Claude Code compacts a long conversation to make room, and loses detail each time. The mark shows "
                        + "the count on the seat's card, terminal tile and inspector. A new conversation starts from zero. "
                        + "A count over the last 24 hours drops as a seat goes quiet; the inspector always shows the total too."
                )
                .foregroundStyle(.secondary)
            }
        }
        .settingsForm()
    }
}

/// One threshold: the mark as it looks there, then the count with its stepper.
private struct ThresholdRow: View {
    let title: String
    let caption: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let rule: CompactionRule

    private var valueText: String {
        rule.window == .total ? CompactionMark.count(value) : "\(CompactionMark.count(value)) in 24 hours"
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                Text(valueText).monospacedDigit()
                Stepper(title, value: $value, in: range)
                    .labelsHidden()
                    .accessibilityValue(CompactionMark.counted(value, rule.window))
            }
        } label: {
            Label {
                RowLabel(title, caption)
            } icon: {
                CompactionMark(
                    tally: CompactionTally(auto: value, times: Array(repeating: .now, count: value)), contextUsed: nil,
                    rule: rule
                )
                // Room for two digits and "/d", so the titles line up and don't move between 9 and 10.
                .frame(minWidth: rule.window == .total ? 36 : 48, alignment: .leading)
                // A sample: no tooltip about a seat, nothing for VoiceOver.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}
