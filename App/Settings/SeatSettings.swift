import SwiftUI

struct SeatSettings: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var settings = store.settings
        let thresholds = settings.compactionThresholds
        Form {
            Section("Seat health") {
                Stepper(value: $settings.compactionsWarn, in: thresholds.warnRange) {
                    RowLabel(
                        "Orange at \(CompactionMark.count(settings.compactionsWarn))",
                        "A Claude Code seat's mark on the canvas and its terminal tile.")
                }
                Stepper(value: $settings.compactionsHigh, in: thresholds.highRange) {
                    RowLabel(
                        "Red at \(CompactionMark.count(settings.compactionsHigh))",
                        "Counted since its occupant started."
                    )
                }
            }
        }
        .settingsForm()
    }
}
