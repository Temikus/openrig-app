import RigDomain
import SwiftUI

/// A seat's compactions where the person watches it: "4×", orange at the first threshold and red at the second
/// (Settings › General). Below orange there's no mark; the inspector always has the count.
struct CompactionMark: View {
    let tally: CompactionTally
    let contextUsed: Int?
    let warn: Int
    let high: Int

    var level: CompactionLevel { .of(tally.total, warn: warn, high: high) }

    static func color(_ rgb: CompactionColors.RGB?) -> Color {
        rgb.map { Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue) } ?? .clear
    }

    var body: some View {
        if level != .fine {
            Text("\(tally.total)×")
                .font(.caption2.weight(.semibold).monospacedDigit())
                // Small text needs 4.5:1 in both appearances; `CompactionColors` holds the pairs and a test checks them
                // (review of 54f5103: white on system orange was 2.2:1).
                .foregroundStyle(Self.color(CompactionColors.text(level)))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Self.color(CompactionColors.fill(level)), in: .capsule)
                .help(Self.describe(tally, contextUsed: contextUsed))
                .accessibilityLabel(
                    "\(tally.total) compactions, \(level == .high ? "high" : "rising")"
                )
                .accessibilityValue(Self.describe(tally, contextUsed: contextUsed))
        }
    }

    /// "4 compactions (3 auto, 1 manual) · context 53% used".
    static func describe(_ tally: CompactionTally, contextUsed: Int?) -> String {
        var text =
            "\(tally.total) compaction\(tally.total == 1 ? "" : "s") (\(tally.auto) auto, \(tally.manual) manual)"
        if let contextUsed { text += " · context \(contextUsed)% used" }
        return text
    }
}
