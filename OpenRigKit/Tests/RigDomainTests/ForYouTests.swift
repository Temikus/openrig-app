import Foundation
import RigFixtures
import RigModel
import Testing

@testable import RigDomain

@Suite struct ForYouTests {
    /// Recorded on a test rig after its agent replied to the app twice: an update to human@host, a reply to the
    /// registered person (since approved), and the stuck-sweep row the agent then parked on human@host.
    @Test func recordedRepliesNeedYou() throws {
        let rows = try RigFixtures.decode("queue-for-you", as: [QItem].self)
        let update = try #require(rows.first { $0.destination == "human@host" })
        #expect(update.humanIntent == "update")
        #expect(update.evidenceRef == "/tmp/x/hello-reply.md")
        #expect(forYou(update, me: "sam@external") == .update, "human@host is you whoever is registered")
        #expect(
            needsYou(rows, me: "sam@external").map(\.id) == [
                "qitem-recovery-5e376758bad6b703", "qitem-20261118233320-298730cd764780d6",
            ])
    }

    @Test func decisionsBeforeUpdates() {
        let me = "sam@external"
        var fyi = item("fyi", .pending, to: me, updated: 1)
        fyi.humanIntent = "update"
        let decision = item("decision", .pending, to: me, updated: 2)
        let held = item("held", .blocked, updated: 3, blockedOn: "external:pr")
        let others = [item("theirs", .pending, to: "kim@external"), item("done", .done, to: me)]
        #expect(needsYou([fyi, decision, held] + others, me: me).map(\.id) == ["decision", "held", "fyi"])
        #expect(forYou(decision, me: me) == .decision, "a row with no intent is a decision, the daemon's default")
        #expect(forYou(others[0], me: me) == nil, "another person's row")
    }

    @Test func anUpdateWithQuestionsIsADecision() {
        var row = item("q", .pending, to: "human@host")
        row.humanIntent = "update"
        row.asksHuman = true
        #expect(forYou(row, me: "sam@external") == .decision)
    }

    /// The daemon takes answers only on a pending or parked ask. One in progress waits on its asker, not the person.
    @Test func anAskInProgressWaitsOnItsAsker() {
        let me = "sam@external"
        func ask(_ id: String, _ state: QItemState, updated: TimeInterval, blockedOn: String? = nil) -> QItem {
            var row = item(id, state, from: "lead@kernel", to: me, updated: updated, blockedOn: blockedOn)
            row.asksHuman = true
            return row
        }
        let claimed = ask("claimed", .inProgress, updated: 1)
        let rows = [
            claimed, ask("pending", .pending, updated: 2),
            ask("parked", .blocked, updated: 3, blockedOn: "lead@kernel"),
            item("plain", .inProgress, from: "lead@kernel", to: me, updated: 4),
        ]
        #expect(forYou(claimed, me: me) == nil)
        #expect(waitsOnAsker(claimed, me: me) && !rows.dropFirst().contains { waitsOnAsker($0, me: me) })
        #expect(needsYou(rows, me: me).map(\.id) == ["pending", "parked", "plain"])
        #expect(forYou(rows[3], me: me) == .decision, "a decision without questions can still be closed")
        #expect(waiting(rows: rows, me: me, attention: 0) == Waiting(decisions: 3, prompts: 0, fyis: 0))
    }

    @Test func aSweepFindingIsNotADecision() {
        var row = item("finding", .pending, from: "orch-lead@denkeeper", to: "sam@external")
        row.tags = ["stuck-sweep-finding", "recovery-for:qitem-1"]
        #expect(forYou(row, me: "sam@external") == .update)
    }

    @Test func waitingCountsAsksPromptsAndFYIs() {
        let me = "sam@external"
        var fyi = item("fyi", .pending, from: "lead@kernel", to: me)
        fyi.humanIntent = "update"
        let decision = item("decision", .pending, from: "lead@kernel", to: me)
        let other = waiting(
            rows: [fyi, decision, item("theirs", .pending, from: "lead@kernel", to: "kim@external")], me: me,
            attention: 2)
        #expect(other == Waiting(decisions: 1, prompts: 2, fyis: 1))
        #expect(other.urgent == 3)
        #expect(other.summary(rigStopped: false) == "1 decision · 2 prompts · 1 FYI")
        // Held rows count as Needs you counts them for the selected rig, so the window's count and the sidebar's agree.
        let held = item("held", .blocked, from: "lead@kernel", to: "dev@kernel", blockedOn: "external:pr")
        let onASeat = item("on-a-seat", .blocked, to: "dev@kernel", blockedOn: "dev-qa@kernel")
        #expect(waiting(rows: [held, onASeat, decision], me: me, attention: 0) == Waiting(decisions: 2))
        // Sent from denkeeper, held on kernel's seat: denkeeper's queue lists it too, but only kernel counts it.
        let sentHere = item("sent-here", .blocked, from: "lead@denkeeper", to: "dev@kernel", blockedOn: "external:pr")
        let mine = item("mine", .pending, from: "lead@denkeeper", to: me)
        #expect(waiting([.qitem(sentHere), .qitem(mine)], me: me, rig: "denkeeper") == Waiting(decisions: 1))
        #expect(waiting([.qitem(sentHere), .qitem(mine)], me: me) == Waiting(decisions: 2), "without a rig, every row")
        #expect(waiting([.qitem(decision), .qitem(fyi)], me: me) == Waiting(decisions: 1, fyis: 1))
        #expect(Waiting().isEmpty && Waiting().summary(rigStopped: false).isEmpty)
    }

    /// The menu bar item draws only the count; VoiceOver hears what it means. FYIs alone stay quiet.
    @Test func menuBarLabelSaysHowManyNeedYou() {
        #expect(Waiting().menuBarLabel(appName: "OpenRig") == "OpenRig")
        #expect(Waiting(fyis: 3).menuBarLabel(appName: "OpenRig") == "OpenRig")
        #expect(Waiting(prompts: 1, fyis: 1).menuBarLabel(appName: "OpenRig") == "OpenRig, 1 needs you")
        #expect(
            Waiting(decisions: 1, prompts: 1).menuBarLabel(appName: "OpenRig Canary") == "OpenRig Canary, 2 need you")
    }

    @Test func rowsFromOtherRigs() {
        let me = "sam@external"
        var fyi = item("fyi", .pending, from: "lead@kernel", to: me, updated: 1)
        fyi.humanIntent = "update"
        let decision = item("decision", .pending, from: "orch-lead@denkeeper", to: me, updated: 2)
        let here = item("here", .pending, from: "dev@apptest", to: me)
        let legacy = item("legacy", .pending, from: "dev@kernel", to: "human@host", updated: 3)
        let notMine = item("theirs", .pending, from: "dev@kernel", to: "kim@external")
        let closed = item("closed", .done, from: "dev@kernel", to: me)
        let rows = [fyi, decision, here, legacy, notMine, closed]
        #expect(forYouElsewhere(rows, me: me, excluding: "apptest").map(\.id) == ["decision", "legacy", "fyi"])
        #expect(forYouElsewhere(rows, me: me, excluding: nil).map(\.id) == ["here", "decision", "legacy", "fyi"])
        #expect(rigName(ofSession: "orch-lead@denkeeper") == "denkeeper")
        #expect(rigName(ofSession: "human@host") == "host")
        #expect(rigName(ofSession: "nobody") == nil)
    }

    /// Every rig's asks in one list: the oldest asked first, however often a row was touched since; FYIs last.
    @Test func theQueueListsEveryRigsAsksOldestFirst() {
        let me = "sam@external"
        var fyi = item("fyi", .pending, from: "lead@kernel", to: me, created: 1)
        fyi.humanIntent = "update"
        let newer = item("newer", .inProgress, from: "orch-lead@denkeeper", to: me, created: 30, updated: 31)
        // Claimed and nudged since, so it was updated last, but it was asked first.
        let older = item("older", .pending, from: "dev@apptest", to: "human@host", created: 10, updated: 99)
        let held = item("held", .blocked, from: "lead@kernel", to: "dev@kernel", created: 20, blockedOn: "external:pr")
        let waits = item("waits", .blocked, to: "dev@kernel", blockedOn: "qitem-1")
        let onASeat = item("on-a-seat", .blocked, to: "dev@kernel", created: 5, blockedOn: "dev-qa@openrig-app")
        let theirs = item("theirs", .pending, from: "dev@kernel", to: "kim@external")
        let closed = item("closed", .done, from: "dev@kernel", to: me)
        // The same row can come from two fetches: rows to the person, and rows held on someone.
        let rows = [fyi, newer, older, held, held, waits, onASeat, theirs, closed]
        #expect(humanQueue(rows, me: me).map(\.id) == ["older", "held", "newer", "fyi"])
    }

    @Test func theAskerOfAHeldRowIsItsOwner() {
        let me = "sam@external"
        #expect(askedBy(item("ask", .pending, from: "orch-lead@denkeeper", to: me), me: me) == "orch-lead@denkeeper")
        #expect(askedBy(item("old", .pending, from: "dev@apptest", to: "human@kernel"), me: me) == "dev@apptest")
        let held = item("held", .blocked, from: "lead@kernel", to: "dev@kernel", blockedOn: "external:pr")
        #expect(askedBy(held, me: me) == "dev@kernel")
    }

    @Test func outcomesInPlainWords() {
        func closed(_ reason: String?, _ resolution: String? = nil, state: QItemState = .done, target: String? = nil)
            -> Outcome?
        {
            var row = item("q", state, closureReason: reason, closureTarget: target)
            row.resolution = resolution
            return outcome(row)
        }
        #expect(closed("no-follow-on", "Approved · told orch-lead: go") == .approved)
        #expect(closed("no-follow-on", "approved") == .approved, "the TUI's approve")
        #expect(closed("denied", "Denied · told orch-lead") == .denied)
        #expect(closed("no-follow-on", "LGTM, two nits") == .done)
        var answered = item("a", .done, closureReason: "no-follow-on")
        answered.humanAnswers = ["builds": "both"]
        #expect(outcome(answered) == .answered)
        answered.humanAnswers = ["builds": .typedReply("Both, but b1 first.")]
        #expect(outcome(answered) == .answered, "a typed reply answers the decision too")
        #expect(closed(nil) == .done)
        #expect(closed(nil, state: .canceled) == .canceled)
        #expect(closed(nil, state: .denied) == .denied)
        #expect(closed("no-follow-on", state: .failed) == .failed)
        #expect(Outcome.failed.label == "Failed")
        #expect(closed("superseded", target: "qitem-2") == .replaced(by: "qitem-2"))
        #expect(closed("escalation", target: "lead@r") == .escalated(to: "lead@r"))
        #expect(closed("handed_off_to", target: "b@r") == .handedOff(to: "b@r"))
        #expect(outcome(item("open", .pending)) == nil)
        #expect(Outcome.done.label == "Done" && Outcome.replaced(by: nil).label == "Replaced")
    }
}
