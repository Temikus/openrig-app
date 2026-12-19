import RigDomain
import SwiftUI

struct SeatSettings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var settings = store.settings
        let thresholds = settings.compactionThresholds
        Form {
            Section {
                ThresholdRow(
                    title: "Warning threshold", caption: "Below this, a seat has no mark.",
                    value: $settings.compactionsWarn, range: thresholds.warnRange, thresholds: thresholds)
                ThresholdRow(
                    title: "Overcompacted threshold", caption: "The seat may need a fresh start.",
                    value: $settings.compactionsHigh, range: thresholds.highRange, thresholds: thresholds)
            } header: {
                Text("Compaction mark")
            } footer: {
                Text(
                    "Claude Code compacts a long conversation to make room, and loses detail each time. The mark shows "
                        + "the count on the seat's card, terminal tile and inspector. A new conversation starts from zero."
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
    let thresholds: CompactionThresholds

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                Text(CompactionMark.count(value)).monospacedDigit()
                Stepper(title, value: $value, in: range)
                    .labelsHidden()
                    .accessibilityValue(CompactionMark.count(value))
            }
        } label: {
            Label {
                RowLabel(title, caption)
            } icon: {
                CompactionMark(
                    tally: CompactionTally(auto: value), contextUsed: nil, warn: thresholds.warn, high: thresholds.high
                )
                // Room for two digits, so the titles line up and don't move between 9 and 10.
                .frame(minWidth: 36, alignment: .leading)
                // A sample: no tooltip about a seat, nothing for VoiceOver.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}
