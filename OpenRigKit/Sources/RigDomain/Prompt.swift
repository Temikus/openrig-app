import Foundation
import RigModel

/// One permission prompt as the user saw it. Answering binds to this instance: if the seat's prompt
/// has changed by the time the button is pressed, the answer is withheld (PLAN.md, permission control).
public struct PromptInstance: Equatable, Sendable, Identifiable {
    public var seatID: Seat.ID
    public var session: String
    public var command: String
    public var observedAt: Date?

    public var id: String { "prompt:\(seatID)" }

    public init?(seat: Seat, stop: PermissionStop) {
        guard stop.state == .requestObserved, let session = seat.sessionName, let command = stop.command else {
            return nil
        }
        self.seatID = seat.id
        self.session = session
        self.command = command
        self.observedAt = stop.observedAt
    }

    public enum Check: Equatable, Sendable {
        /// Still the prompt on screen: safe to answer.
        case same
        /// A different prompt is up (other command, or the same command asked again).
        case changed
        /// Nothing is waiting any more.
        case gone
    }

    public func check(against current: PermissionStop) -> Check {
        guard current.state == .requestObserved, let command = current.command else { return .gone }
        return command == self.command && current.observedAt == observedAt ? .same : .changed
    }

    /// The daemon doesn't link a prompt to a qitem (PLAN.md gap 4). The seat's own active row is the best guess:
    /// its in-progress work first, else a row it holds.
    public func linkedQItem(in items: [QItem]) -> QItem? {
        let owned = items.filter { $0.destination == session && workStatus($0).isActive }
        return owned.first { workStatus($0) == .inProgress } ?? owned.first {
            if case .blocked = workStatus($0) { true } else { false }
        }
            ?? owned.first
    }
}

/// One row of the Needs-you strip and popover.
public enum NeedsYouEntry: Identifiable, Equatable, Sendable {
    case prompt(PromptInstance, linked: QItem?)
    /// A seat that went down on its own.
    case seat(Seat, SeatPresence)
    case qitem(QItem)

    public var id: String {
        switch self {
        case .prompt(let p, _): p.id
        case .seat(let s, _): "seat:\(s.id)"
        case .qitem(let q): "qitem:\(q.id)"
        }
    }
}

/// Live permission prompts first, oldest first (each stalls a turn), then seats that went down,
/// then rows waiting on the person (see `needsYou`). A held row already shown as a prompt's linked work isn't listed again.
public func needsYouEntries(
    prompts: [PromptInstance], seats: [Seat], items: [QItem], me: String = Human.session
) -> [NeedsYouEntry] {
    let ordered = prompts.enumerated().sorted { a, b in
        switch (a.element.observedAt, b.element.observedAt) {
        case (let x?, let y?) where x != y: x < y
        case (.some, nil): true
        case (nil, .some): false
        default: a.offset < b.offset
        }
    }
    let promptEntries = ordered.map { NeedsYouEntry.prompt($0.element, linked: $0.element.linkedQItem(in: items)) }
    let linked = Set(
        promptEntries.compactMap { entry -> String? in
            if case .prompt(_, let q) = entry { q?.id } else { nil }
        })
    let down = seats.compactMap { seat -> NeedsYouEntry? in
        let p = presence(seat)
        return p.needsYou ? .seat(seat, p) : nil
    }
    return promptEntries + down + needsYou(items, me: me).filter { !linked.contains($0.id) }.map(NeedsYouEntry.qitem)
}

/// What waits on the person in one rig, as its sidebar row and the toolbar count it.
public struct Waiting: Equatable, Sendable {
    /// Rows asking the person to decide, or held on them.
    public var decisions = 0
    /// Seats stopped at a permission prompt or otherwise needing the person.
    public var prompts = 0
    public var fyis = 0
    /// Decisions and down seats in a rig with no seat running: nothing moves until it starts, so they aren't urgent.
    public var stoppedDecisions = 0
    public var stoppedPrompts = 0

    public init(
        decisions: Int = 0, prompts: Int = 0, fyis: Int = 0, stoppedDecisions: Int = 0, stoppedPrompts: Int = 0
    ) {
        self.decisions = decisions
        self.prompts = prompts
        self.fyis = fyis
        self.stoppedDecisions = stoppedDecisions
        self.stoppedPrompts = stoppedPrompts
    }

    /// What waits on an answer: the coral count.
    public var urgent: Int { decisions + prompts }
    public var inStoppedRigs: Int { stoppedDecisions + stoppedPrompts }
    /// The grey count, shown when nothing is urgent.
    public var quiet: Int { inStoppedRigs + fyis }
    public var isEmpty: Bool { urgent + quiet == 0 }

    /// One rig's "1 decision · 1 prompt · 1 FYI", leaving out zeros. With nothing urgent, a stopped rig's ends
    /// "· rig stopped". A running rig can hold rows whose asker is "in a stopped rig".
    public func summary(rigStopped: Bool) -> String {
        guard !isEmpty else { return "" }
        let stopped = rigStopped && urgent == 0
        var parts = [
            (stopped ? stoppedDecisions : decisions, "decision", "decisions"),
            (stopped ? stoppedPrompts : prompts, "prompt", "prompts"), (fyis, "FYI", "FYIs"),
        ].filter { $0.0 > 0 }.map { "\($0.0) \($0.0 == 1 ? $0.1 : $0.2)" }
        if stopped {
            parts.append("rig stopped")
        } else if inStoppedRigs > 0 {
            parts.append("\(inStoppedRigs) in a stopped rig")
        }
        return parts.joined(separator: " · ")
    }

    /// VoiceOver text for the menu bar item, which draws only the mark and the urgent count.
    public func menuBarLabel(appName: String) -> String {
        urgent == 0 ? appName : "\(appName), \(urgent) \(urgent == 1 ? "needs" : "need") you"
    }

    public static func + (a: Waiting, b: Waiting) -> Waiting {
        Waiting(
            decisions: a.decisions + b.decisions, prompts: a.prompts + b.prompts, fyis: a.fyis + b.fyis,
            stoppedDecisions: a.stoppedDecisions + b.stoppedDecisions,
            stoppedPrompts: a.stoppedPrompts + b.stoppedPrompts)
    }

    fileprivate mutating func add(_ item: QItem, me: String, stopped: Set<String>) {
        if forYou(item, me: me) == .update {
            fyis += 1
        } else if asksFromStoppedRig(item, me: me, stopped: stopped) {
            stoppedDecisions += 1
        } else {
            decisions += 1
        }
    }
}

/// Whether the seat waiting on the person's answer is in one of the `stopped` rigs. Not `countedUnder`: a row to
/// `<person>@<rig>` counts in that rig's sidebar while selected, but a running rig's seat may have sent it.
public func asksFromStoppedRig(_ item: QItem, me: String, stopped: Set<String>) -> Bool {
    stoppedRig(of: item, me: me, stopped: stopped) != nil
}

/// That rig's name; nil when it is running. The sender of any row to the person waits, even one `askedBy` doesn't
/// know as theirs (a parked question); else a held row's owner.
public func stoppedRig(of item: QItem, me: String, stopped: Set<String>) -> String? {
    let waits = Human.isYou(item.destination, me: me) ? item.source : item.destination
    return rigName(ofSession: waits).flatMap { stopped.contains($0) ? $0 : nil }
}

/// The selected rig, from its Needs-you list: prompts and down seats are prompts, FYI rows are FYIs, the rest decisions.
/// Given `rig`, a row another rig counts (sent from here, held on a seat there) is left to that rig, so the total
/// counts it once. `stopped` names the rigs with no seat running.
public func waiting(
    _ entries: [NeedsYouEntry], me: String, rig: String? = nil, stopped: Set<String> = []
) -> Waiting {
    let rigStopped = rig.map(stopped.contains) ?? false
    return entries.reduce(into: Waiting()) { w, entry in
        switch entry {
        // A prompt means its seat is running and the rig list is behind.
        case .prompt: w.prompts += 1
        case .seat: if rigStopped { w.stoppedPrompts += 1 } else { w.prompts += 1 }
        case .qitem(let item):
            if let rig, let other = countedUnder(item, me: me, selected: rig), other != rig { return }
            w.add(item, me: me, stopped: stopped)
        }
    }
}

/// Another rig, whose prompts the app doesn't poll: its rows waiting on the person, as Needs you counts them (rows
/// to the person, and rows held on them), plus the daemon's `attentionCount` (seats needing attention, such as a
/// pending permission prompt; a seat that only asks the person a question isn't in it, so a decision isn't counted twice).
public func waiting(
    inRig rig: String, rowsForMe: [QItem], me: String, selected: String?, attention: Int, stopped: Set<String> = []
) -> Waiting {
    let rows = rowsForMe.filter { countedUnder($0, me: me, selected: selected) == rig }
    var total = waiting(rows: rows, me: me, attention: 0, stopped: stopped)
    if stopped.contains(rig) { total.stoppedPrompts += attention } else { total.prompts += attention }
    return total
}

/// The rows already picked for one rig, plus its `attention`.
public func waiting(rows: [QItem], me: String, attention: Int, stopped: Set<String> = []) -> Waiting {
    needsYou(rows, me: me).reduce(into: Waiting(prompts: attention)) { $0.add($1, me: me, stopped: stopped) }
}
