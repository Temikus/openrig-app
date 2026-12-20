import Foundation
import RigModel
import Testing

@testable import RigDomain

@Suite struct PromptTests {
    let seen = Date(timeIntervalSince1970: 1_800_000_000)
    let seat = Seat(
        id: "s1", logicalId: "review.design", sessionName: "review-design@r",
        currentQItems: [QItemRef(id: "q-work")])

    var stop: PermissionStop {
        PermissionStop(state: .requestObserved, command: "npx playwright test --ui", observedAt: seen, actor: "main")
    }

    @Test func instanceOnlyForAnOpenPrompt() throws {
        let instance = try #require(PromptInstance(seat: seat, stop: stop))
        #expect(instance.command == "npx playwright test --ui")
        #expect(instance.session == "review-design@r")
        #expect(PromptInstance(seat: seat, stop: .unavailable) == nil)
        #expect(
            PromptInstance(seat: seat, stop: PermissionStop(state: .completed, command: "x", observedAt: seen)) == nil)
        #expect(
            PromptInstance(seat: Seat(id: "s2", logicalId: "x"), stop: stop) == nil, "no session, nothing to answer")
    }

    @Test func staleness() throws {
        let instance = try #require(PromptInstance(seat: seat, stop: stop))
        #expect(instance.check(against: stop) == .same)

        var other = stop
        other.command = "rm -rf build"
        #expect(instance.check(against: other) == .changed, "different command: never answer it blind")

        var later = stop
        later.observedAt = seen + 30
        #expect(instance.check(against: later) == .changed, "same command, new prompt: still a different prompt")

        #expect(instance.check(against: .unavailable) == .gone)
        #expect(
            instance.check(against: PermissionStop(state: .completed, command: stop.command, observedAt: seen)) == .gone
        )
    }

    @Test func promptLinksToTheSeatsCurrentWork() throws {
        let instance = try #require(PromptInstance(seat: seat, stop: stop))
        let rows = [
            item("q-work", .inProgress, from: "lead@r", to: "review-design@r"),
            item("q-other", .inProgress, from: "lead@r", to: "dev@r"),
        ]
        #expect(instance.linkedQItem(in: rows)?.id == "q-work")
        #expect(instance.linkedQItem(in: []) == nil)
    }

    @Test func needsYouListsPromptsFirstThenHeldRows() throws {
        let instance = try #require(PromptInstance(seat: seat, stop: stop))
        let rows = [
            item("q-work", .inProgress, from: "lead@r", to: "review-design@r"),
            item("q-held", .blocked, from: "lead@r", to: "dev@r", blockedOn: "external:decision"),
        ]
        let entries = needsYouEntries(prompts: [instance], seats: [], items: rows)
        #expect(entries.map(\.id) == ["prompt:s1", "qitem:q-held"])
        if case .prompt(_, let linked) = entries[0] {
            #expect(linked?.id == "q-work")
        } else {
            Issue.record("first entry should be the prompt")
        }
    }

    @Test func heldRowOwnedByAPromptingSeatIsNotListedTwice() throws {
        let held = item("q-held", .blocked, from: "lead@r", to: "review-design@r", blockedOn: "external:prompt")
        let s = Seat(id: "s1", logicalId: "review.design", sessionName: "review-design@r", currentQItems: [])
        let entries = needsYouEntries(
            prompts: [try #require(PromptInstance(seat: s, stop: stop))], seats: [], items: [held])
        #expect(entries.count == 1)
        if case .prompt(_, let linked) = entries[0] { #expect(linked?.id == "q-held") }
    }

    // MARK: Stopped rigs

    let me = "sam@external"

    @Test func aStoppedRigsItemsLeaveTheUrgentCount() {
        var fyi = item("fyi", .pending, from: "lead@off", to: me)
        fyi.humanIntent = "update"
        let entries: [NeedsYouEntry] = [
            .seat(Seat(id: "s1", logicalId: "dev.one", sessionName: "dev@off", status: .detached), .lost),
            .qitem(item("decision", .pending, from: "lead@off", to: me)),
            .qitem(item("held", .blocked, from: "lead@off", to: "dev@off", blockedOn: "external:pr")),
            .qitem(fyi),
        ]
        let stopped = waiting(entries, me: me, rig: "off", stopped: ["off"])
        #expect(stopped.urgent == 0)
        #expect(stopped.inStoppedRigs == 3)
        #expect(stopped.quiet == 4, "everything that waited, FYIs included")
        #expect(!stopped.isEmpty)
        #expect(stopped.summary(rigStopped: true) == "2 decisions · 1 prompt · 1 FYI · rig stopped")
        #expect(stopped.menuBarLabel(appName: "OpenRig") == "OpenRig")

        let running = waiting(entries, me: me, rig: "off", stopped: ["another"])
        #expect(running == waiting(entries, me: me, rig: "off"), "a running rig counts as before")
        #expect(running == Waiting(decisions: 2, prompts: 1, fyis: 1))
        #expect(running.summary(rigStopped: false) == "2 decisions · 1 prompt · 1 FYI")
        #expect(running.menuBarLabel(appName: "OpenRig") == "OpenRig, 3 need you")
    }

    /// A running rig can list a row whose asker is in a stopped one: the rig itself isn't stopped.
    @Test func onlyAStoppedRigsSummarySaysTheRigIsStopped() {
        let fromStopped = NeedsYouEntry.qitem(item("idle", .pending, from: "lead@off", to: "sam@on"))
        let running = waiting([fromStopped], me: me, rig: "on", stopped: ["off"])
        #expect(running.urgent == 0)
        #expect(running.summary(rigStopped: false) == "1 in a stopped rig")

        #expect(Waiting(fyis: 2).summary(rigStopped: true) == "2 FYIs · rig stopped", "a grey count says why")
        #expect(Waiting(fyis: 2).summary(rigStopped: false) == "2 FYIs")
        #expect(Waiting().summary(rigStopped: true).isEmpty)
        // The count is coral for the urgent one, so only the others are named as stopped.
        #expect(Waiting(prompts: 1, stoppedDecisions: 2).summary(rigStopped: true) == "1 prompt · 2 in a stopped rig")
    }

    /// A prompt means its seat is running and the rig list is behind. Its banner posts too.
    @Test func aPromptStaysUrgentWhenItsRigReadsAsStopped() throws {
        let seat = Seat(id: "s1", logicalId: "dev.one", sessionName: "dev@off", currentQItems: [])
        let prompt = NeedsYouEntry.prompt(try #require(PromptInstance(seat: seat, stop: stop)), linked: nil)
        let lost = NeedsYouEntry.seat(
            Seat(id: "s2", logicalId: "dev.two", sessionName: "dev2@off", status: .detached), .lost)
        let total = waiting([prompt, lost], me: me, rig: "off", stopped: ["off"])
        #expect(total == Waiting(prompts: 1, stoppedPrompts: 1))
    }

    @Test func aRunningRigStaysUrgentBesideAStoppedOne() {
        let rows = [
            item("a", .pending, from: "lead@off", to: me), item("b", .pending, from: "dev@off", to: me),
            item("c", .pending, from: "lead@on", to: me),
        ]
        let total = ["off", "on"].map {
            waiting(inRig: $0, rowsForMe: rows, me: me, selected: nil, attention: 1, stopped: ["off"])
        }.reduce(Waiting(), +)
        #expect(total.urgent == 2, "the running rig's decision and its seat needing attention")
        #expect(total.inStoppedRigs == 3)
        #expect(total.quiet == 3)
        #expect(total.summary(rigStopped: false) == "1 decision · 1 prompt · 3 in a stopped rig")
        #expect(total.menuBarLabel(appName: "OpenRig") == "OpenRig, 2 need you")
    }

    /// Selecting a rig lists rows sent to the person at that rig's address, whoever sent them. What counts is
    /// whether the seat waiting for the answer is in a stopped rig.
    @Test func theAskersRigDecidesNotTheOneListingTheRow() {
        let fromRunning = item("live", .pending, from: "lead@on", to: "sam@off")
        let fromStopped = item("idle", .pending, from: "lead@off", to: "sam@on")
        #expect(!asksFromStoppedRig(fromRunning, me: me, stopped: ["off"]))
        #expect(asksFromStoppedRig(fromStopped, me: me, stopped: ["off"]))
        #expect(waiting([.qitem(fromRunning)], me: me, rig: "off", stopped: ["off"]).urgent == 1)
        #expect(waiting([.qitem(fromStopped)], me: me, rig: "on", stopped: ["off"]).urgent == 0)
        // A held row waits in its owner's rig.
        let held = item("held", .blocked, from: "lead@on", to: "dev@off", blockedOn: "external:pr")
        #expect(asksFromStoppedRig(held, me: me, stopped: ["off"]))
        #expect(!asksFromStoppedRig(held, me: me, stopped: ["on"]))
    }

    /// A parked question is blocked, so `forYou` is nil for it, but its sender still waits for the answer.
    @Test func aParkedQuestionWaitsInItsSendersRig() {
        func parked(from: String, to: String) -> QItem {
            var row = item("parked", .blocked, from: from, to: to, blockedOn: from)
            row.asksHuman = true
            return row
        }
        let fromStopped = parked(from: "lead@off", to: me)
        #expect(needsYou([fromStopped], me: me).count == 1)
        #expect(asksFromStoppedRig(fromStopped, me: me, stopped: ["off"]))
        #expect(stoppedRig(of: fromStopped, me: me, stopped: ["off"]) == "off")
        let fromRunning = parked(from: "lead@on", to: "sam@off")
        #expect(!asksFromStoppedRig(fromRunning, me: me, stopped: ["off"]))
        #expect(stoppedRig(of: fromRunning, me: me, stopped: ["off"]) == nil)
        #expect(waiting([.qitem(fromRunning)], me: me, rig: "off", stopped: ["off"]).urgent == 1)
    }

    @Test func stoppedRigNamesAreThoseWithNoSeatRunning() {
        func rig(_ name: String, _ status: RigStatus, running: Int) -> RigSummary {
            RigSummary(id: "\(name)-\(running)", name: name, status: status, nodeCount: 3, runningCount: running)
        }
        let rigs = [
            rig("on", .running, running: 3), rig("partly", .partial, running: 1), rig("off", .stopped, running: 0),
            // Sessions name a rig, not its id, so a running rig wins over a stopped one of the same name.
            rig("twice", .stopped, running: 0), rig("twice", .running, running: 3),
        ]
        #expect(stoppedRigNames(rigs) == ["off"])
    }
}
