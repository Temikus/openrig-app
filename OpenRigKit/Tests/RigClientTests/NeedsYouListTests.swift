import Foundation
import RigModel
import Testing

@testable import RigClient

@Suite struct NeedsYouListTests {
    func decisions() throws -> [AppRequest] {
        try JSONDecoder().decode(AppNeedsMe.self, from: appFixture("app-needs-me")).requests
    }

    func item(_ kind: String, _ id: String, row: String? = nil, session: String? = nil) -> RelayNeedsYouItem {
        RelayNeedsYouItem(kind: kind, id: id, rig: "openrig-app", title: "Title \(id)", session: session, row: row)
    }

    /// The Mac lists every decision, the ones with options too. Those come from the app contract and are answered there,
    /// so the relay's copy is dropped.
    @Test func asksWithOptionsAreNotListedTwice() throws {
        let contract = try decisions()
        let relay = RelayNeedsYou(items: [
            item("ask", "qitem:\(contract[0].id)", row: contract[0].id),
            item("ask", "qitem:qitem-plain", row: "qitem-plain"),
        ])
        let list = NeedsYouList(decisions: contract, relay: relay)
        #expect(list.decisions.map(\.id) == contract.map(\.id))
        #expect(list.rows.map(\.row) == ["qitem-plain"])
    }

    /// The Rigs tab's per-rig badges add up to Needs you's badge, so the two never disagree.
    @Test func perRigCountsAddUpToTheBadge() throws {
        let contract = try decisions()
        let relay = RelayNeedsYou(
            items: [
                item("prompt", "p1", session: "dev-b1@openrig-app"), item("fyi", "f1", row: "qitem-f"),
                item("seat", "s1", session: "dev-b2@openrig-app"),
            ],
            attentionElsewhere: [.init(rig: "kernel", count: 2)])
        let list = NeedsYouList(decisions: contract, relay: relay)
        let rigs = Set(contract.compactMap(\.askerRig) + ["openrig-app", "kernel"])
        #expect(rigs.reduce(0) { $0 + list.count(inRig: $1) } == list.count)
        #expect(list.count(inRig: "kernel") >= 2)
        #expect(list.count(inRig: "no-such-rig") == 0)
    }

    /// A rig row's badge counts what Needs you lists for that rig: a decision the Mac also lists counts once, a contract
    /// ask counts in its asker's rig, and a kind Needs you doesn't list doesn't count.
    @Test func aRigCountsWhatNeedsYouListsForIt() throws {
        let contract = try decisions()
        let rig = try #require(contract[0].askerRig)
        let relay = RelayNeedsYou(
            items: [
                RelayNeedsYouItem(kind: "ask", id: "a", rig: rig, title: "x", row: contract[0].id),
                RelayNeedsYouItem(kind: "prompt", id: "p", rig: rig, title: "y", session: "dev-b1@\(rig)"),
                RelayNeedsYouItem(kind: "something-new", id: "n", rig: rig, title: "z"),
                RelayNeedsYouItem(kind: "something-newer", id: "m", rig: rig, title: "w"),
            ],
            attentionElsewhere: [.init(rig: "kernel", count: 3)])
        let list = NeedsYouList(decisions: contract, relay: relay)
        let contractInRig = contract.count { $0.askerRig == rig }
        #expect(list.count(inRig: rig) == contractInRig + 1)
        #expect(list.count(inRig: "kernel") == 3)
        #expect(list.count(inRig: "other") == 0)
    }

    @Test func eachKindGoesInItsPlace() throws {
        let relay = RelayNeedsYou(
            items: [
                item("prompt", "p1", session: "dev-b1@openrig-app"), item("fyi", "f1", row: "qitem-f"),
                item("held", "h1", row: "qitem-h"), item("seat", "s1", session: "dev-b2@openrig-app"),
                item("something-new", "n1"),
            ],
            attentionElsewhere: [.init(rig: "kernel", count: 2)])
        let list = NeedsYouList(decisions: [], relay: relay)
        #expect(list.prompts.map(\.id) == ["p1"])
        #expect(list.rows.map(\.id) == ["f1", "h1"])
        #expect(list.seatsDown.map(\.id) == ["s1"])
        #expect(list.elsewhere == [.init(rig: "kernel", count: 2)])
    }

    /// Other rigs' prompts and seats down count, so a phone with nothing listed never reads as "nothing is waiting".
    @Test func theCountIncludesOtherRigs() throws {
        let relay = RelayNeedsYou(
            items: [item("fyi", "f1", row: "qitem-f")], attentionElsewhere: [.init(rig: "kernel", count: 2)])
        let list = NeedsYouList(decisions: try decisions(), relay: relay)
        #expect(list.count == 2 + 1 + 2)
        #expect(!list.isEmpty)
        #expect(
            !NeedsYouList(decisions: [], relay: RelayNeedsYou(attentionElsewhere: [.init(rig: "kernel", count: 1)]))
                .isEmpty)
        #expect(NeedsYouList(decisions: [], relay: nil).isEmpty)
    }

    @Test func actionsFollowTheMacsForYouPanel() {
        #expect(NeedsYouList.actions(for: item("fyi", "f")) == [.reply, .gotIt])
        #expect(NeedsYouList.actions(for: item("ask", "a")) == [.reply, .done])
        #expect(NeedsYouList.actions(for: item("held", "h")) == [.reply, .done])
        #expect(NeedsYouList.actions(for: item("seat", "s")).isEmpty)
    }
}

/// The session reads the relay's list beside the contract's, through a real relay on 127.0.0.1.
@MainActor @Suite(.serialized, .relaySockets) struct RelayNeedsYouSessionTests {
    /// A relay on 127.0.0.1 with `desk` in front of `script`, and a session paired to it through a Wi-Fi reach.
    func paired(_ desk: ClientDesk, _ script: Script) async throws -> (RelayServer, RemoteSession) {
        let secret = RelayLink.newSecret()
        let credential = "cred-\(UUID().uuidString)"
        let server = RelayServer(
            keys: [credential: secret], host: "127.0.0.1", port: 0, desk: desk,
            forward: RelayServer.daemonForwarder(script.baseURL, session: script.session))
        let port = try await server.start()
        let link =
            "openrig-remote://pair?v=1&reach=lan:\(port):10.0.0.208&actor=human-example@external&credential=\(credential)"
            + "&token=orapp_t1&secret=\(RelayLink.encode(secret))"
        // The connector and the desk reach 10.0.0.208 through the relay on 127.0.0.1.
        let toLoopback: @Sendable (RemoteEndpoint) -> RemoteEndpoint = { endpoint in
            var endpoint = endpoint
            endpoint.host = "127.0.0.1"
            return endpoint
        }
        let standard = RemoteConnector.standardClient()
        // Paired already: `pair(link:)` starts a check of its own, which would read the script out of turn.
        let remote = RemoteSession(
            store: MemoryPairingStore(RemotePairing(code: try PairingCode(parsing: link), pairedAt: .now)),
            outbox: MemoryAnswerOutbox(),
            connector: RemoteConnector(
                client: { standard(toLoopback($0), $1) }, localNetworkDenied: { _ in false }),
            desk: { RelayTransport.deskClient(toLoopback($0), $1) })
        return (server, remote)
    }

    @Test func aRelayPairingListsTheMacsPromptsAndOtherRigs() async throws {
        let desk = ClientDesk()
        desk.list = RelayNeedsYou(
            items: [
                RelayNeedsYouItem(
                    kind: "prompt", id: "prompt:dev-b1", rig: "openrig-app", title: "dev-b1 asks to run",
                    detail: "npm test", session: "dev-b1@openrig-app"),
                RelayNeedsYouItem(
                    kind: "fyi", id: "qitem:qitem-f", rig: "openrig-app", title: "Merged", row: "qitem-f"),
            ],
            attentionElsewhere: [.init(rig: "kernel", count: 2)])
        // Connect, the list, then the relay's check of the token before the Mac's own list. The last answers the
        // check of a read that may go out before unpair's close lands.
        let script = Script([
            .status(200, try appFixture("app-capabilities")), .status(200, try appFixture("app-needs-me-empty")),
            .status(200, try appFixture("app-capabilities")), .status(200, try appFixture("app-capabilities")),
        ])
        let (server, remote) = try await paired(desk, script)
        defer { server.stop() }
        await remote.refresh()

        let list = try #require(remote.needsYouList)
        #expect(list.prompts.map(\.session) == ["dev-b1@openrig-app"])
        #expect(list.rows.map(\.row) == ["qitem-f"])
        #expect(list.elsewhere == [.init(rig: "kernel", count: 2)])
        let made = try #require(remote.desk)

        // Unpair closes the old desk, so a screen still holding it can't reach the Mac. Unpair is synchronous and the
        // close runs just after it: retry briefly. A call before the close only reaches this test's relay.
        remote.unpair()
        #expect(remote.desk == nil)
        var refused: RelayDeskError?
        for _ in 0..<20 where refused == nil {
            await Task.yield()
            do throws(RelayDeskError) { _ = try await made.needsYou() } catch { refused = error }
        }
        #expect(refused == .unreachable("closed"))
    }

    /// A Mac-side call hears the token was revoked: the session checks again at once, not at its next poll, and shows
    /// Unpaired.
    @Test func aRevokeHeardByTheDeskShowsUnpairedAtOnce() async throws {
        let desk = ClientDesk()
        // Connect, the list, the check before the Mac's list; then the message's check and the session's re-check.
        let script = Script([
            .status(200, try appFixture("app-capabilities")), .status(200, try appFixture("app-needs-me-empty")),
            .status(200, try appFixture("app-capabilities")), .status(401), .status(401),
        ])
        let (server, remote) = try await paired(desk, script)
        defer { server.stop() }
        await remote.refresh()
        guard case .connected = remote.status else {
            Issue.record("not connected: \(String(describing: remote.status))")
            return
        }
        // An open seat screen sends the message; the session's change is what closes that screen.
        #expect(remote.status?.closesOpenScreens == false)
        let made = try #require(remote.desk)
        // A prompt answered just before may have gone through: the Unpaired screen still says so.
        remote.noteUnconfirmedAnswer(seat: "dev-b2", through: made)
        await #expect(throws: RelayDeskError.unpaired) {
            try await made.message(session: "dev-b1@openrig-app", text: "x")
        }
        for _ in 0..<100 where remote.status != .unpaired { try await Task.sleep(for: .milliseconds(20)) }
        #expect(remote.status == .unpaired)
        #expect(remote.status?.closesOpenScreens == true)
        #expect(desk.done.isEmpty)
        #expect(remote.unconfirmedPromptSeat == "dev-b2")
        remote.forgetUnconfirmedAnswer(seat: "dev-b1")
        #expect(remote.unconfirmedPromptSeat == "dev-b2", "another seat's screen closing keeps it")
        remote.unpair()
        #expect(remote.unconfirmedPromptSeat == nil)
        // An answer through the old pairing's desk returns after Unpair: nothing to say on the next pairing.
        remote.noteUnconfirmedAnswer(seat: "dev-b2", through: made)
        #expect(remote.unconfirmedPromptSeat == nil)
    }
}

@Suite struct PromptOutcomeTests {
    @Test(arguments: [
        (PromptOutcome.Action.allowOnce, Result<Void, RelayDeskError>.success(()), PromptOutcome.allowed),
        (.decline(reason: ""), .success(()), .declined(withNote: false)),
        (.decline(reason: "use the other build"), .success(()), .declined(withNote: true)),
        (.allowOnce, .failure(.probablyAnswered), .probablyAnswered),
        (.allowOnce, .failure(.answeredThenNewPrompt), .answeredThenNewPrompt),
        (.allowOnce, .failure(.promptChanged), .changed),
        (.decline(reason: ""), .failure(.promptGone), .gone),
        (.allowOnce, .failure(.cannotAllowOnce), .cannotAllowOnce),
        (.decline(reason: ""), .failure(.cannotDecline), .cannotDecline),
        (.allowOnce, .failure(.lostReply), .lostReply),
        (.allowOnce, .failure(.unreachable("down")), .unreachable),
        (.allowOnce, .failure(.notForYou), .gone),
        (.allowOnce, .failure(.actorMismatch("other@external")), .failed("other@external")),
        (.allowOnce, .failure(.unpaired), .failed("The Mac no longer accepts this phone. Nothing was sent.")),
    ])
    func eachResultHasItsOutcome(
        action: PromptOutcome.Action, result: Result<Void, RelayDeskError>, outcome: PromptOutcome
    ) {
        #expect(PromptOutcome(action, result) == outcome)
    }

    /// Only an answer that never left the phone can be tried again; anything that may have gone through can't.
    @Test func onlyAnUnsentAnswerKeepsItsButtons() {
        #expect(PromptOutcome.unreachable.keepsButtons)
        for sent in [PromptOutcome.allowed, .lostReply, .probablyAnswered, .gone, .changed] {
            #expect(!sent.keepsButtons)
        }
        #expect(PromptOutcome.changed.offersNewPrompt)
        #expect(PromptOutcome.answeredThenNewPrompt.offersNewPrompt)
        #expect(!PromptOutcome.gone.offersNewPrompt)
    }

    @Test func aReReadSaysWhetherThePromptChanged() {
        let shown = RelayPrompt(
            session: "s", seat: "dev-b1", command: "npm test", observedAt: "t1", canAllowOnce: true, canDecline: true)
        var asked = shown
        #expect(PromptCheck(shown: shown, now: .success(asked)) == .same)
        asked.observedAt = "t2"
        #expect(PromptCheck(shown: shown, now: .success(asked)) == .changed(asked))
        #expect(PromptCheck(shown: shown, now: .failure(.promptGone)) == .gone)
        #expect(PromptCheck(shown: shown, now: .failure(.unreachable("x"))) == .unknown)
    }
}
