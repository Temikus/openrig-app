/// Ties an async check's result to what it checked. Only the latest check's result counts, so an older one finishing
/// late can't overwrite it, and a result stands only while the checked input is unchanged.
public struct LatestCheck<Input: Equatable & Sendable>: Sendable {
    public private(set) var revision = 0
    public private(set) var checked: Input?

    public init() {}

    /// Starts a check of `input`. Pass the revision back to `accepts` when its result arrives.
    public mutating func begin(_ input: Input) -> Int {
        revision += 1
        checked = input
        return revision
    }

    /// The check that returned `revision` is still the latest.
    public func accepts(_ revision: Int) -> Bool { revision == self.revision }

    /// The latest check was of `input`, so its result describes it.
    public func covers(_ input: Input?) -> Bool { input != nil && checked == input }
}
