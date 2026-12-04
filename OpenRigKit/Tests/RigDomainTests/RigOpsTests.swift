import RigModel
import Testing

@testable import RigDomain

private func rig(
    _ id: String = "r", name: String? = nil, lifecycle: RigLifecycle = .stopped, running: Int = 0,
    archived: Bool = false
) -> RigSummary {
    RigSummary(
        id: id, name: name ?? id, status: running > 0 ? .running : .stopped, lifecycle: lifecycle, nodeCount: 3,
        runningCount: running, isArchived: archived)
}

@Suite struct RemovalCheckTests {
    @Test func aStoppedRigProceedsUnderItsNewName() {
        let renamed = rig(name: "new-name")
        #expect(removalCheck(of: "r", fresh: [rig("other"), renamed], daemonUp: true) == .proceed(renamed))
    }

    @Test func aRigStartedSinceTheConfirmationIsRefused() {
        let started = rig(lifecycle: .running, running: 3)
        #expect(removalCheck(of: "r", fresh: [started], daemonUp: true) == .running(started))
        let partly = rig(lifecycle: .degraded, running: 1)
        #expect(removalCheck(of: "r", fresh: [partly], daemonUp: true) == .running(partly), "one seat up is running")
    }

    @Test func aFailedReadIsUnreadableNotGone() {
        #expect(removalCheck(of: "r", fresh: nil, daemonUp: true) == .unreadable)
        #expect(removalCheck(of: "r", fresh: nil, daemonUp: false) == .unreadable)
    }

    @Test func aRigMissingOrArchivedIsGone() {
        #expect(removalCheck(of: "r", fresh: [rig("other")], daemonUp: true) == .gone)
        #expect(removalCheck(of: "r", fresh: [], daemonUp: true) == .gone)
        #expect(
            removalCheck(of: "r", fresh: [rig(archived: true)], daemonUp: true) == .gone,
            "archived from the CLI meanwhile: archiving again would fail")
    }

    @Test func theDaemonDownStopsEvenAStoppedRig() {
        #expect(removalCheck(of: "r", fresh: [rig()], daemonUp: false) == .daemonDown)
    }
}

@Suite struct OutdatedResultsTests {
    private let stopped = rig()
    private let running = rig(lifecycle: .running, running: 3)

    @Test func aRigThatLeftTheListLosesItsResult() {
        let results: [RigSummary.ID: RigResult] = ["r": .succeeded, "f": .failed(.starting)]
        #expect(
            outdatedResults(old: [stopped, rig("f")], new: [], inFlight: [], results: results) == ["r", "f"],
            "an unarchived rig would come back showing \"archived\"")
    }

    @Test func aResultForARigInNeitherListGoes() {
        // Removed while its op was in flight, so the refresh that dropped it skipped it.
        #expect(outdatedResults(old: [], new: [], inFlight: [], results: ["r": .succeeded]) == ["r"])
    }

    @Test func anOpInFlightKeepsItsResult() {
        #expect(outdatedResults(old: [stopped], new: [], inFlight: ["r"], results: ["r": .succeeded]).isEmpty)
        #expect(outdatedResults(old: [stopped], new: [running], inFlight: ["r"], results: ["r": .succeeded]).isEmpty)
    }

    @Test func aLifecycleChangeClearsSuccessesAndRefusedRemovals() {
        for result: RigResult in [.succeeded, .failed(.archiving), .failed(.deleting)] {
            #expect(
                outdatedResults(old: [running], new: [stopped], inFlight: [], results: ["r": result]) == ["r"],
                "\(result)")
        }
    }

    @Test func aLifecycleChangeKeepsAFailedStartOrStop() {
        for result: RigResult in [.failed(.starting), .failed(.stopping), .failed(nil)] {
            #expect(
                outdatedResults(old: [stopped], new: [running], inFlight: [], results: ["r": result]).isEmpty,
                "\(result) stays until dismissed")
        }
    }

    @Test func noChangeKeepsEveryResult() {
        let results: [RigSummary.ID: RigResult] = ["r": .succeeded, "s": .failed(.archiving)]
        let rigs = [stopped, rig("s")]
        #expect(outdatedResults(old: rigs, new: rigs, inFlight: [], results: results).isEmpty)
    }

    @Test func aRigNewToTheListKeepsItsResult() {
        // Nothing to compare its lifecycle with.
        #expect(outdatedResults(old: [], new: [running], inFlight: [], results: ["r": .failed(.archiving)]).isEmpty)
    }
}
