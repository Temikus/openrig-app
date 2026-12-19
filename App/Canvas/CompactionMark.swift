import RigDomain
import SwiftUI

/// A seat's compactions where the person watches it: a squeeze symbol and the count, from the warning threshold, with
/// a second look from the overcompacted one (Settings › Seats). The count is the total, or "3/d" for the last 24 hours.
/// Below warning there's no mark; the inspector always has the count.
/// A rounded rectangle, not a capsule: the red capsule is the count of things that need the person (`CountBadge`).
struct CompactionMark: View {
    let tally: CompactionTally
    let contextUsed: Int?
    let rule: CompactionRule

    var body: some View {
        CompactionClock(active: rule.window == .day) { mark(now: $0) }
    }

    @ViewBuilder private func mark(now: Date) -> some View {
        if let paint = Color.compaction(rule.level(tally, now: now)) {
            let shape = RoundedRectangle(cornerRadius: 4)
            HStack(spacing: 3) {
                Image(systemName: "arrow.down.right.and.arrow.up.left").imageScale(.small)
                Text(Self.short(rule.count(tally, now: now), rule.window)).monospacedDigit()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(paint.text)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(paint.fill, in: shape)
            .overlay { shape.strokeBorder(paint.edge, lineWidth: 1) }
            .fixedSize()
            .help(Self.describe(tally, contextUsed: contextUsed, rule: rule, now: now))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Self.spoken(tally, rule: rule, now: now) ?? "")
            .accessibilityValue(Self.describe(tally, contextUsed: contextUsed, rule: rule, now: now))
        }
    }

    /// "6", or "6/d" for the last 24 hours.
    static func short(_ n: Int, _ window: CompactionWindow) -> String {
        window == .total ? "\(n)" : "\(n)/d"
    }

    /// "6 compactions, overcompacted", in the words of Settings › Seats; nil where there's no mark.
    static func spoken(_ tally: CompactionTally, rule: CompactionRule, now: Date) -> String? {
        let counted = counted(rule.count(tally, now: now), rule.window)
        return switch rule.level(tally, now: now) {
        case .fine: nil
        case .warn: "\(counted), warning"
        case .high: "\(counted), overcompacted"
        }
    }

    /// "4 compactions (3 auto, 1 manual) · context 53% used"; for the last 24 hours,
    /// "3 compactions in the last 24 hours · 12 since 24 Nov 14:06 (11 auto, 1 manual) · context 53% used".
    static func describe(_ tally: CompactionTally, contextUsed: Int?, rule: CompactionRule, now: Date) -> String {
        let split = "(\(tally.auto) auto, \(tally.manual) manual)"
        var text: String
        switch rule.window {
        case .total:
            text = "\(count(tally.total)) \(split)"
        case .day:
            text = "\(counted(rule.count(tally, now: now), .day)) · \(tally.total) "
            text += tally.since.map { "since \(day($0))" } ?? "in total"
            text += " \(split)"
        }
        if let contextUsed { text += " · context \(contextUsed)% used" }
        return text
    }

    /// The inspector's row: "12 (11 auto, 1 manual) since 24 Nov 14:06 · 3 in the last 24 hours".
    static func overview(_ tally: CompactionTally, now: Date) -> String {
        var text = "\(tally.total) (\(tally.auto) auto, \(tally.manual) manual)"
        if let since = tally.since { text += " since \(day(since))" }
        return text + " · \(tally.lastDay(now: now)) in the last 24 hours"
    }

    /// "1 compaction", "4 compactions".
    static func count(_ n: Int) -> String { "\(n) compaction\(n == 1 ? "" : "s")" }

    /// "4 compactions", or "4 compactions in the last 24 hours".
    static func counted(_ n: Int, _ window: CompactionWindow) -> String {
        window == .total ? count(n) : "\(count(n)) in the last 24 hours"
    }

    /// "24 Nov 14:06" in the person's format.
    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// Redraws `content` once a minute while `active`: a 24-hour count drops with no new transcript line to redraw it.
struct CompactionClock<Content: View>: View {
    let active: Bool
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if active {
            TimelineView(.periodic(from: .now, by: 60)) { content($0.date) }
        } else {
            content(.now)
        }
    }
}
