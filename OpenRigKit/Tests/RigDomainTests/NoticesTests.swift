import Foundation
import RigModel
import Testing

@testable import RigDomain

@Suite struct NoticesTests {
    let me = "human@host"
    let all = Set(NoticeKind.allCases)

    func prompt(_ session: String, _ command: String, at seconds: TimeInterval = 0) -> PromptInstance {
        let seat = Seat(id: "seat-\(session)", logicalId: "x", sessionName: session)
        let stop = PermissionStop(
            state: .requestObserved, command: command, observedAt: Date(timeIntervalSince1970: seconds), actor: "main")
        return PromptInstance(seat: seat, stop: stop)!
    }

    @Test func firstUpdateOnlyPrimes() {
        var tracker = NoticeTracker()
        let current = notices(entries: [.prompt(prompt("dev@r", "ls"), linked: nil)], rig: "r", me: me)
        #expect(tracker.update(current, enabled: all).isEmpty, "launching the app mustn't replay what's waiting")
    }

    @Test func eachPromptPostsOnce() {
        var tracker = NoticeTracker()
        _ = tracker.update([], enabled: all)
        let current = notices(entries: [.prompt(prompt("dev@r", "npx playwright test"), linked: nil)], rig: "r", me: me)
        let posted = tracker.update(current, enabled: all)
        #expect(posted.map(\.kind) == [.permission])
        #expect(posted.first?.title == "dev needs permission")
        #expect(posted.first?.body == "Wants to run \"npx playwright test\" in r.")
        #expect(posted.first?.target == .seat(rig: "r", session: "dev@r"))
        #expect(tracker.update(current, enabled: all).isEmpty, "a refresh doesn't repost")
    }

    @Test func aNewPromptOnTheSameSeatPostsAgain() {
        var tracker = NoticeTracker()
        _ = tracker.update([], enabled: all)
        _ = tracker.update(
            notices(entries: [.prompt(prompt("dev@r", "ls", at: 1), linked: nil)], rig: "r", me: me), enabled: all)
        let next = notices(entries: [.prompt(prompt("dev@r", "rm -rf build", at: 2), linked: nil)], rig: "r", me: me)
        #expect(tracker.update(next, enabled: all).count == 1)
    }

    @Test func somethingThatLeavesAndComesBackPostsAgain() {
        var tracker = NoticeTracker()
        _ = tracker.update([], enabled: all)
        let decision = notices(entries: [.qitem(item("q1", .pending, to: me))], rig: "r", me: me)
        #expect(tracker.update(decision, enabled: all).count == 1)
        #expect(tracker.update([], enabled: all).isEmpty)
        #expect(tracker.update(decision, enabled: all).count == 1)
    }

    @Test func disabledKindsArentPosted() {
        var tracker = NoticeTracker()
        _ = tracker.update([], enabled: all)
        let current = notices(
            entries: [.prompt(prompt("dev@r", "ls"), linked: nil), .qitem(item("q1", .pending, to: me))], rig: "r",
            me: me)
        #expect(tracker.update(current, enabled: [.decision]).map(\.kind) == [.decision])
    }

    @Test func asksAndRepliesAreToldApart() {
        var reply = item("q2", .pending, from: "orch@r", to: me)
        reply.humanIntent = "update"
        let decision = item("q1", .pending, from: "orch@r", to: me)
        let found = notices(entries: [.qitem(decision), .qitem(reply)], rig: "r", me: me)
        #expect(found.map(\.kind) == [.decision, .reply])
        #expect(found[0].title == "orch asks you")
        #expect(found[0].body == "summary q1")
        #expect(found[1].title == "orch replied")
        #expect(found[0].target == .qitem("q1"))
    }

    @Test func aSeatThatWentDownIsNoticed() {
        let seat = Seat(id: "s1", logicalId: "dev.one", sessionName: "dev@r", status: .detached)
        let found = notices(entries: [.seat(seat, .lost)], rig: "r", me: me)
        #expect(found.map(\.kind) == [.seatDown])
        #expect(found.first?.title == "dev went down")
    }

    @Test func anotherRigsCountPostsWhenItRises() {
        var tracker = NoticeTracker()
        _ = tracker.update(attentionNotices(["kernel": 1]), enabled: all)
        #expect(tracker.update(attentionNotices(["kernel": 1]), enabled: all).isEmpty)
        let risen = tracker.update(attentionNotices(["kernel": 2]), enabled: all)
        #expect(risen.map(\.title) == ["kernel: 2 seats need you"])
        #expect(risen.first?.target == .rig("kernel"))
        #expect(risen.first?.body.contains("npx") == false, "other rigs' prompts aren't read, so no command")
    }

    @Test func daemonDownWaitsOutAGracePeriod() {
        let since = Date(timeIntervalSince1970: 1000)
        #expect(daemonDownNotice(since: nil, now: since) == nil)
        #expect(daemonDownNotice(since: since, now: since.addingTimeInterval(20)) == nil, "a restart doesn't ping")
        let notice = daemonDownNotice(since: since, now: since.addingTimeInterval(31))
        #expect(notice?.kind == .daemonDown)
        #expect(notice?.key == daemonDownNotice(since: since, now: since.addingTimeInterval(90))?.key, "one per outage")
    }

    @Test func aRowFromAStoppedRigNeverPosts() {
        var tracker = NoticeTracker()
        _ = tracker.update([], enabled: all)
        var reply = item("q2", .pending, from: "orch@off", to: me)
        reply.humanIntent = "update"
        let entries: [NeedsYouEntry] = [.qitem(item("q1", .pending, from: "orch@off", to: me)), .qitem(reply)]
        let whileStopped = notices(entries: entries, rig: "off", me: me, stopped: ["off"])
        #expect(whileStopped.count == 2, "still tracked, so it counts as seen")
        #expect(tracker.update(whileStopped, enabled: all).isEmpty)
        let afterStart = notices(entries: entries, rig: "off", me: me)
        #expect(tracker.update(afterStart, enabled: all).isEmpty, "starting the rig replays nothing")

        let new = notices(
            entries: entries + [.qitem(item("q3", .pending, from: "orch@off", to: me))], rig: "off", me: me)
        #expect(tracker.update(new, enabled: all).map(\.key) == ["qitem:q3"], "a running rig posts as before")
    }

    @Test func anotherRigsRowPostsOnlyWhileItRuns() {
        var tracker = NoticeTracker()
        _ = tracker.update([], enabled: all)
        let current = ["orch@off", "orch@on"].compactMap {
            notice(for: item("from-\($0)", .pending, from: $0, to: me), me: me, stopped: ["off"])
        }
        #expect(tracker.update(current, enabled: all).map(\.key) == ["qitem:from-orch@on"])
    }

    @Test func aSeatGoingDownInAStoppedRigStillPosts() {
        var tracker = NoticeTracker()
        _ = tracker.update([], enabled: all)
        let seat = Seat(id: "s1", logicalId: "dev.one", sessionName: "dev@off", status: .detached)
        let current = notices(entries: [.seat(seat, .lost)], rig: "off", me: me, stopped: ["off"])
        #expect(tracker.update(current, enabled: all).map(\.kind) == [.seatDown], "an unexpected stop is announced")
    }
}
