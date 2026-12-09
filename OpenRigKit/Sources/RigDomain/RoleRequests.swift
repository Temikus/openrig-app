/// New role's requests to the kernel's lead: the one being followed, and rows still to close.
///
/// One create is out at a time: Draft Again waits for it. Every create and close goes through one `OneAtATime`, so a
/// create runs only after every close before it has finished.
public struct RoleRequests: Sendable, Equatable {
    /// The open request, once `rig queue create` returned it.
    public private(set) var row: String?
    /// A create is queued or running.
    public private(set) var creating = false
    /// Cancel came while creating: the row it makes is closed, not followed.
    public private(set) var withdrawn = false
    /// Rows whose close failed. The next Draft Again or Cancel sends their close again.
    public private(set) var unclosed: [String] = []

    public init() {}

    /// Draft Role or Draft Again: the rows to close before the new create, or nil while a create is out.
    /// `creates` is false when nothing will be sent (a prepared DEBUG draft).
    public mutating func draft(creates: Bool = true) -> [String]? {
        guard !creating else { return nil }
        let rows = takeRows()
        creating = creates
        return rows
    }

    /// Cancel, or the panel closing: the rows to close now. A row a running create makes is closed when it returns.
    public mutating func withdraw() -> [String] {
        if creating { withdrawn = true }
        return takeRows()
    }

    public enum Turn: Sendable, Equatable {
        case send
        /// Cancel came first: send nothing.
        case withdrawn
        /// An earlier row didn't close: send nothing, so the lead never holds two.
        case notClosed
    }

    /// The create's turn came: every close before it has finished.
    public mutating func startCreate() -> Turn {
        let turn: Turn = withdrawn ? .withdrawn : unclosed.isEmpty ? .send : .notClosed
        if turn != .send { finishCreate() }
        return turn
    }

    /// The create returned `row` (nil: no row, or no id). Returns the row to close when Cancel came meanwhile.
    public mutating func created(_ row: String?) -> String? {
        defer { finishCreate() }
        if withdrawn { return row }
        self.row = row
        return nil
    }

    public mutating func closed(_ row: String, ok: Bool) {
        if !ok, !unclosed.contains(row) { unclosed.append(row) }
    }

    /// The request is answered (a draft came back, or the lead closed it): nothing is left to withdraw.
    public mutating func answered() { row = nil }

    private mutating func finishCreate() {
        creating = false
        withdrawn = false
    }

    private mutating func takeRows() -> [String] {
        defer {
            row = nil
            unclosed = []
        }
        return (row.map { [$0] } ?? []) + unclosed
    }
}

/// Runs operations one at a time, in the order they were added. Each starts once the one before it has returned.
@MainActor
public final class OneAtATime {
    private var last: Task<Void, Never>?

    public init() {}

    @discardableResult
    public func add<T: Sendable>(_ operation: @escaping @MainActor () async -> T) -> Task<T, Never> {
        let before = last
        let task = Task { @MainActor in
            await before?.value
            return await operation()
        }
        last = Task { _ = await task.value }
        return task
    }
}
