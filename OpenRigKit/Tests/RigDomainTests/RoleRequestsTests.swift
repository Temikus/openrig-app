import Testing

@testable import RigDomain

/// New role's requests across Cancel and Draft Again, in the orders that raced on #34.
@Suite struct RoleRequestsTests {
    @Test func aSecondCreateWaitsForTheFirst() {
        var requests = RoleRequests()
        #expect(requests.draft() == [])
        #expect(requests.draft() == nil, "Draft Again is off while a create is out")
        #expect(requests.startCreate() == .send)
        #expect(requests.created("q1") == nil)
        #expect(requests.row == "q1")
        #expect(requests.draft() == ["q1"], "the open row closes before the next create")
    }

    @Test func cancelDuringCreateClosesTheRowItMade() {
        var requests = RoleRequests()
        _ = requests.draft()
        #expect(requests.startCreate() == .send)
        #expect(requests.withdraw() == [], "Cancel found no row yet")
        #expect(requests.draft() == nil, "Draft Again waits for the create to return")
        #expect(requests.created("q1") == "q1", "a canceled request is closed, not followed")
        #expect(requests.row == nil)
        #expect(!requests.creating)
    }

    @Test func cancelBeforeTheCreatesTurnSendsNothing() {
        var requests = RoleRequests()
        _ = requests.draft()
        _ = requests.withdraw()
        #expect(requests.startCreate() == .withdrawn)
        #expect(!requests.creating)
    }

    @Test func aFailedCloseStopsTheNextCreateUntilItCloses() {
        var requests = RoleRequests()
        _ = requests.draft()
        _ = requests.startCreate()
        _ = requests.created("q1")
        #expect(requests.draft() == ["q1"])
        requests.closed("q1", ok: false)
        #expect(requests.startCreate() == .notClosed)
        #expect(requests.draft() == ["q1"], "Draft Again sends the close again")
        requests.closed("q1", ok: true)
        #expect(requests.startCreate() == .send)
    }

    @Test func aLateRowThatDidntCloseIsWithdrawnNextTime() {
        var requests = RoleRequests()
        _ = requests.draft()
        _ = requests.startCreate()
        _ = requests.withdraw()
        #expect(requests.created("q1") == "q1")
        requests.closed("q1", ok: false)
        #expect(requests.withdraw() == ["q1"])
    }
}

/// The store's one queue for creates and closes, driven the way the store drives it.
@MainActor @Suite struct OneAtATimeTests {
    /// Holds an operation in `wait` until `open`. `arrived` returns once the operation is held.
    final class Gate: Sendable {
        private let opened = AsyncStream<Void>.makeStream()
        private let held = AsyncStream<Void>.makeStream()
        func wait() async {
            held.continuation.yield()
            for await _ in opened.stream { return }
        }
        func arrived() async { for await _ in held.stream { return } }
        func open() { opened.continuation.yield() }
    }

    /// The store's state, shared by the operations.
    final class Store {
        var log: [String] = []
        var requests = RoleRequests()
    }

    @Test func aCreateIsNotSentWhileACloseIsPending() async {
        let store = Store()
        let queue = OneAtATime()
        let gate = Gate()
        _ = store.requests.draft()
        _ = store.requests.startCreate()
        _ = store.requests.created("q1")

        // Draft Again: q1's close goes first and is slow.
        let closes = store.requests.draft() ?? []
        #expect(closes == ["q1"])
        for row in closes {
            queue.add {
                store.log.append("close \(row)")
                await gate.wait()
                store.requests.closed(row, ok: true)
            }
        }
        let create = queue.add {
            store.log.append("create")
            return store.requests.startCreate()
        }
        await gate.arrived()
        #expect(store.log == ["close q1"], "the create waits while q1's close runs")
        gate.open()
        #expect(await create.value == .send)
        #expect(store.log == ["close q1", "create"])
    }

    @Test func cancelDuringCreateClosesThatRowAfterIt() async {
        let store = Store()
        let queue = OneAtATime()
        let gate = Gate()
        var lateClose: Task<Void, Never>?
        _ = store.requests.draft()
        let create = queue.add {
            #expect(store.requests.startCreate() == .send)
            store.log.append("create")
            await gate.wait()
            if let late = store.requests.created("q1") {
                lateClose = queue.add { store.log.append("close \(late)") }
            }
        }
        await gate.arrived()
        #expect(store.requests.withdraw() == [], "Cancel found no row yet")
        #expect(store.requests.draft() == nil, "no second create while the first is out")
        gate.open()
        await create.value
        await lateClose?.value
        #expect(store.log == ["create", "close q1"])
        #expect(store.requests.row == nil)
        #expect(!store.requests.creating)
    }
}
