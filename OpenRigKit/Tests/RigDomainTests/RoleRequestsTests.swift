import Testing

@testable import RigDomain

/// New role's requests across Cancel and Draft Again, in the orders that raced on #34.
@Suite struct RoleRequestsTests {
    /// A request followed as `row`, made by the first Draft Role.
    private func following(_ row: String) -> (RoleRequests, Int) {
        var requests = RoleRequests()
        let generation = requests.draft()
        #expect(requests.next(for: generation) == .send)
        let followed = requests.created(row, for: generation)
        #expect(followed)
        return (requests, generation)
    }

    @Test func cancelDuringCreateClosesTheRowItReturns() {
        var requests = RoleRequests()
        let generation = requests.draft()
        requests.withdraw()
        var sent = requests.closesToSend()
        #expect(sent.isEmpty, "Cancel found no row yet")
        let followed = requests.created("q1", for: generation)
        #expect(!followed, "a canceled request is never followed")
        #expect(requests.row == nil)
        sent = requests.closesToSend()
        #expect(sent == ["q1"])
        requests.closed("q1", ok: true)
        #expect(requests.toClose.isEmpty)
    }

    @Test func draftAgainWaitsForTheOldClose() {
        var (requests, _) = following("q1")
        let again = requests.draft()
        #expect(requests.row == nil)
        var sent = requests.closesToSend()
        #expect(sent == ["q1"])
        sent = requests.closesToSend()
        #expect(sent.isEmpty, "a close under way isn't sent twice")
        #expect(requests.next(for: again) == .wait)
        requests.closed("q1", ok: true)
        #expect(requests.next(for: again) == .send)
        let followed = requests.created("q2", for: again)
        #expect(followed)
        #expect(requests.row == "q2")
    }

    @Test func cancelDuringTheWaitLeavesTheOldRowOutOfTheRequest() {
        var (requests, _) = following("q1")
        let again = requests.draft()
        _ = requests.closesToSend()
        requests.withdraw()
        requests.closed("q1", ok: false)
        #expect(requests.next(for: again) == .stale, "the canceled wait changes nothing")
        #expect(requests.row == nil, "the old row isn't followed again")
        #expect(requests.toClose == ["q1"])

        // The next Draft Again sends q1's close again and follows only its own row.
        let third = requests.draft()
        var sent = requests.closesToSend()
        #expect(sent == ["q1"])
        requests.closed("q1", ok: true)
        #expect(requests.next(for: third) == .send)
        let followed = requests.created("q2", for: third)
        #expect(followed)
        requests.withdraw()
        sent = requests.closesToSend()
        #expect(sent == ["q2"], "Cancel withdraws the new row, not the old one")
    }

    @Test func aFailedCloseStopsTheNewRequestUntilItCloses() {
        var (requests, _) = following("q1")
        let again = requests.draft()
        _ = requests.closesToSend()
        requests.closed("q1", ok: false)
        #expect(requests.next(for: again) == .notClosed)
        let third = requests.draft()
        let sent = requests.closesToSend()
        #expect(sent == ["q1"], "retried from the rows to close")
        #expect(requests.next(for: third) == .wait)
        requests.closed("q1", ok: true)
        #expect(requests.next(for: third) == .send)
    }

    @Test func workForAnOlderRequestChangesNothing() {
        var (requests, first) = following("q1")
        let again = requests.draft()
        requests.answered(for: first)
        let late = requests.created("late", for: first)
        #expect(!late)
        #expect(requests.toClose == ["q1", "late"])
        requests.closed("q1", ok: true)
        requests.closed("late", ok: true)
        let followed = requests.created("q2", for: again)
        #expect(followed)
        requests.answered(for: first)
        #expect(requests.row == "q2", "only the current request is answered")
        requests.answered(for: again)
        #expect(requests.row == nil)
    }
}
