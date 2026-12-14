import RigDomain
import SwiftUI

/// A seat's compactions where the person watches it: a squeeze symbol and the count, orange at the first threshold and
/// red at the second (Settings › Seats). Below orange there's no mark; the inspector always has the count.
/// A rounded rectangle, not a capsule: the red capsule is the count of things that need the person (`CountBadge`).
struct CompactionMark: View {
    let tally: CompactionTally
    let contextUsed: Int?
    let warn: Int
    let high: Int

    private var level: CompactionLevel { .of(tally.total, warn: warn, high: high) }

    var body: some View {
        if let paint = Color.compaction(level) {
            let shape = RoundedRectangle(cornerRadius: 4)
            HStack(spacing: 3) {
                Image(systemName: "arrow.down.right.and.arrow.up.left").imageScale(.small)
                Text("\(tally.total)").monospacedDigit()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(paint.text)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(paint.fill, in: shape)
            .overlay { shape.strokeBorder(paint.edge, lineWidth: 1) }
            .fixedSize()
            .help(Self.describe(tally, contextUsed: contextUsed))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Self.spoken(tally, warn: warn, high: high) ?? "")
            .accessibilityValue(Self.describe(tally, contextUsed: contextUsed))
        }
    }

    /// "6 compactions, overcompacted", in the words of Settings › Seats; nil where there's no mark.
    static func spoken(_ tally: CompactionTally, warn: Int, high: Int) -> String? {
        switch CompactionLevel.of(tally.total, warn: warn, high: high) {
        case .fine: nil
        case .warn: "\(count(tally.total)), warning"
        case .high: "\(count(tally.total)), overcompacted"
        }
    }

    /// "4 compactions (3 auto, 1 manual) · context 53% used".
    static func describe(_ tally: CompactionTally, contextUsed: Int?) -> String {
        var text = "\(count(tally.total)) (\(tally.auto) auto, \(tally.manual) manual)"
        if let contextUsed { text += " · context \(contextUsed)% used" }
        return text
    }

    /// "1 compaction", "4 compactions".
    static func count(_ n: Int) -> String { "\(n) compaction\(n == 1 ? "" : "s")" }
}
