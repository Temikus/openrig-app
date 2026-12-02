import Foundation
import RigClient
import RigFixtures
import Testing

@testable import RigDomain

/// Seat health slice 2: handing a seat over from the app.
@Suite struct HandoverTests {
    @Test func theDryRunPlanReads() throws {
        let plan: HandoverPlan = try RigFixtures.decode("handover-plan-rebuild")
        #expect(plan.ok)
        #expect(plan.reason == "context-wall")
        #expect(plan.currentOccupant == "dev-worker@openrig-apptest-handover")
        #expect(plan.phases.map(\.id) == ["prepare", "commit"])
        #expect(
            plan.phases[0].steps.map(\.id) == [
                "validate-seat", "capture-departing-context", "create-successor", "verify-successor-readiness",
            ])
        #expect(plan.phases[1].steps.count == 4)
        #expect(plan.phases[0].steps[2].description?.contains("artifact rebuild source") == true)
        #expect(plan.refusal == nil, "running and ready")
    }

    @Test func aRefusedPlanSaysWhy() throws {
        let plan: HandoverPlan = try RigFixtures.decode("handover-plan-refused")
        #expect(!plan.ok)
        #expect(plan.phases.isEmpty)
        #expect(plan.refusal == "Seat \"dev-nobody@openrig-apptest-handover\" not found")
    }

    @Test func aSeatThatIsntReadyRefuses() throws {
        let json = #"{"ok":true,"currentStatus":{"sessionStatus":"running","startupStatus":"pending"},"phases":[]}"#
        let plan = try JSONDecoder().decode(HandoverPlan.self, from: Data(json.utf8))
        #expect(plan.refusal == "The seat hasn't finished starting (pending).")
    }

    @Test func thePrimingSetNamesWhatIsMissing() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "priming-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let topology = root.appending(path: "topology")
        let home = root.appending(path: "home")
        let seat = topology.appending(path: "rigs/apptest/seats/dev-worker")
        try FileManager.default.createDirectory(at: seat, withIntermediateDirectories: true)
        try "# recap".write(to: seat.appending(path: "RECAP.md"), atomically: true, encoding: .utf8)
        var chain = RebuildPriming.chain(session: "dev-worker@apptest", topologyRoot: topology, openRigHome: home)
        #expect(chain.map(\.label) == ["Authored recap", "Lineage lessons"])
        #expect(chain.map(\.present) == [true, false], "LEARNED.md is a named gap")
        #expect(chain[0].modified != nil)
        // A restore-pending marker adds the packet it names.
        let pending = home.appending(path: "compaction/restore-pending")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        try #"{"outputDir":"/tmp/no-such-packet"}"#.write(
            to: pending.appending(path: "dev-worker@apptest.json"), atomically: true, encoding: .utf8)
        chain = RebuildPriming.chain(session: "dev-worker@apptest", topologyRoot: topology, openRigHome: home)
        #expect(chain.last?.label == "Latest restore packet")
        #expect(chain.last?.present == false)
        #expect(RebuildPriming.chain(session: "no-rig", topologyRoot: topology, openRigHome: home).isEmpty)
        #expect(RebuildPriming.chain(session: "../x@y", topologyRoot: topology, openRigHome: home).isEmpty)
    }

    @Test func theAskNamesTheSkillAndTheRecap() {
        let body = HandoverAsk.body(seat: "dev-worker@apptest", reason: "context-wall")
        for needle in [
            "dev-worker@apptest", "context-wall", "retiring-and-inheriting-a-seat", "rig context recap-write",
            "no-follow-on",
        ] {
            #expect(body.contains(needle), "\(needle)")
        }
        #expect(HandoverAsk.summary(seat: "dev-worker@apptest").contains("dev-worker@apptest"))
    }

    @Test func theWaitEndsOnAnyClosedState() {
        let asked = Date(timeIntervalSince1970: 1_000)
        #expect(HandoverAsk.state(rowState: "pending", resolution: nil, recap: nil, askedAt: asked) == .waiting)
        #expect(HandoverAsk.state(rowState: "in-progress", resolution: nil, recap: nil, askedAt: asked) == .waiting)
        #expect(HandoverAsk.state(rowState: nil, resolution: nil, recap: nil, askedAt: asked) == .waiting)
        #expect(
            HandoverAsk.state(rowState: "done", resolution: "wrote it", recap: asked + 30, askedAt: asked) == .written)
        // An old recap doesn't count: it was there before the ask.
        #expect(
            HandoverAsk.state(rowState: "done", resolution: "couldn't", recap: asked - 30, askedAt: asked)
                == .closedWithoutPacket(resolution: "couldn't"))
        #expect(
            HandoverAsk.state(rowState: "handed-off", resolution: nil, recap: nil, askedAt: asked)
                == .closedWithoutPacket(resolution: nil))
    }

    @Test func theHandoverCommand() {
        #expect(
            RigAction.handOverSeat(session: "dev-worker@apptest", reason: "context-wall", dryRun: true).arguments == [
                "seat", "handover", "dev-worker@apptest", "--source", "rebuild", "--reason", "context-wall",
                "--dry-run", "--json",
            ])
        #expect(
            RigAction.handOverSeat(session: "dev-worker@apptest", reason: "context-wall", dryRun: false).arguments
                .contains("--dry-run") == false)
    }

    @Test func theOutcomeReads() throws {
        let json = #"{"ok":true,"newOccupant":"dev-worker@apptest","continuityOutcome":"rebuilt"}"#
        let outcome = try JSONDecoder().decode(HandoverOutcome.self, from: Data(json.utf8))
        #expect(outcome.ok && outcome.newOccupant == "dev-worker@apptest" && outcome.continuityOutcome == "rebuilt")
        let refused = try JSONDecoder().decode(HandoverOutcome.self, from: Data(#"{"ok":false,"message":"busy"}"#.utf8))
        #expect(!refused.ok && refused.error == "busy")
    }

    /// A marker that is there but names no packet is listed as INVALID, as the daemon lists it (QA of 844c64d).
    @Test func anInvalidMarkerIsNamed() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "priming-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let pending = root.appending(path: "home/compaction/restore-pending")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        for body in ["not json", #"{"outputDir":"  "}"#] {
            try body.write(to: pending.appending(path: "dev-worker@apptest.json"), atomically: true, encoding: .utf8)
            let chain = RebuildPriming.chain(
                session: "dev-worker@apptest", topologyRoot: root.appending(path: "topology"),
                openRigHome: root.appending(path: "home"))
            let last = try #require(chain.last)
            #expect(last.label.contains("INVALID"), "\(body)")
            #expect(!last.present)
            #expect(last.path.hasSuffix("restore-pending/dev-worker@apptest.json"))
        }
    }

    /// What the sheet says after a failed handover, from the seat's status (review of 844c64d).
    @Test func aFailedHandoverSaysWhereTheSeatIs() {
        // As the throwaway seat read after start_agent failed (rig 0.7.22, 2026-12-02).
        let ended = HandoverFailure.describe(
            seat: "dev-worker@apptest", reason: "context-wall",
            error: "Handover failed at step \"start_agent\": Successor did not become a ready agent",
            sessionStatus: "running", startupStatus: "attention_required", occupantLifecycle: "unknown")
        #expect(ended.message.contains("no successor started"))
        #expect(ended.message.contains("rig seat launch dev-worker@apptest --fresh --reason context-wall"))
        #expect(!ended.message.contains("--stop"), "a pane back at a shell is replaced without it")
        #expect(ended.message.contains("start_agent"), "OpenRig's own words are kept")
        #expect(ended.recover == nil)
        let unchanged = HandoverFailure.describe(
            seat: "s@r", reason: "x", error: nil, sessionStatus: "running", startupStatus: "ready",
            occupantLifecycle: "active")
        #expect(unchanged.message.hasPrefix("Nothing changed"))
        let adoptable = HandoverFailure.describe(
            seat: "s@r", reason: "context-wall", error: "commit failed; adopt it with --recover",
            sessionStatus: "running", startupStatus: "ready", occupantLifecycle: "active")
        #expect(adoptable.recover == "rig seat handover s@r --recover --reason context-wall")
        let quoted = HandoverFailure.describe(
            seat: "s@r", reason: "Bob's \"wall\"", error: "adopt it with --recover", sessionStatus: nil,
            startupStatus: nil, occupantLifecycle: nil)
        #expect(quoted.recover == #"rig seat handover s@r --recover --reason 'Bob'\''s "wall"'"#, "pastes intact")
        let gone = HandoverFailure.describe(
            seat: "s@r", reason: "x", error: nil, sessionStatus: nil, startupStatus: nil, occupantLifecycle: nil)
        #expect(gone.message.contains("isn't running"))
    }

    /// Recorded from the throwaway seat right after the app handed it over (rig 0.7.22, 2026-12-02).
    @Test func theOutcomeIsWhatTheSeatRecorded() throws {
        let outcome = try #require(HandoverOutcome.fromStatus(try RigFixtures.data("seat-status-after-handover")))
        #expect(outcome.ok)
        #expect(outcome.result == "complete")
        #expect(outcome.continuityOutcome == "rebuilt")
        #expect(outcome.newOccupant == "dev-worker@openrig-apptest-handover")
        #expect(outcome.at == "2026-12-02T04:34:53.191Z")
        #expect(HandoverOutcome.fromStatus(Data(#"{"handover_result":null}"#.utf8)) == nil, "never handed over")
    }
}
