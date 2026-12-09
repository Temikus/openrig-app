/// New role's requests to the kernel's lead: the one being followed, and the withdrawn ones still to close.
///
/// Each Draft Again or Cancel starts a new generation. Work for an older generation (a create, a check, a wait) may
/// still finish, but only the current generation changes what the panel follows. A new request goes out only once
/// every withdrawn row has closed, so the lead never holds two.
public struct RoleRequests: Sendable, Equatable {
    public private(set) var generation = 0
    /// The current generation's open request, once `rig queue create` returned it.
    public private(set) var row: String?
    /// Withdrawn rows not yet known closed, oldest first.
    public private(set) var toClose: [String] = []
    /// The rows of `toClose` whose close is under way.
    public private(set) var closing: Set<String> = []

    public init() {}

    /// What a draft's request should do next.
    public enum Next: Sendable, Equatable {
        /// A newer Draft Again or Cancel replaced it: change nothing.
        case stale
        /// A withdrawn row is still closing.
        case wait
        /// A withdrawn row didn't close; it stays in `toClose` for the next Draft Again or Cancel.
        case notClosed
        case send
    }

    /// Draft Again: withdraws the open request and returns the new request's generation.
    public mutating func draft() -> Int {
        withdraw()
        return generation
    }

    /// Cancel, or the panel closing: withdraws the open request and ends the current generation.
    public mutating func withdraw() {
        if let row { toClose.append(row) }
        row = nil
        generation += 1
    }

    /// The rows to send a close for now: withdrawn, and not already closing. They count as closing from here.
    public mutating func closesToSend() -> [String] {
        let rows = toClose.filter { !closing.contains($0) }
        closing.formUnion(rows)
        return rows
    }

    /// A close finished. A row that didn't close is kept, to send again with the next `closesToSend`.
    public mutating func closed(_ row: String, ok: Bool) {
        closing.remove(row)
        if ok { toClose.removeAll { $0 == row } }
    }

    public func next(for generation: Int) -> Next {
        guard generation == self.generation else { return .stale }
        if !closing.isEmpty { return .wait }
        return toClose.isEmpty ? .send : .notClosed
    }

    public func isCurrent(_ generation: Int) -> Bool { generation == self.generation }

    /// `rig queue create` returned `row` for `generation`. True when it is followed; a stale one goes to `toClose`.
    public mutating func created(_ row: String?, for generation: Int) -> Bool {
        guard isCurrent(generation) else {
            if let row { toClose.append(row) }
            return false
        }
        self.row = row
        return true
    }

    /// The current request is answered (a draft came back, or the lead closed it): nothing is left to withdraw.
    public mutating func answered(for generation: Int) {
        if isCurrent(generation) { row = nil }
    }
}
