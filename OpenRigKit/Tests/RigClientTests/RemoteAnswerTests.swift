import Foundation
import RigModel
import Synchronization
import Testing

@testable import RigClient

/// Answering from the phone, against a scripted daemon. Nothing here reaches a real one.
@MainActor @Suite struct RemoteAnswerTests {
    let link =
        "openrig-remote://pair?v=1&reach=loopback:7433:127.0.0.1&actor=human-example@external&credential=c&token=orapp_t1"

    /// The needs-me fixture with its first decision fresh: nothing answered, read at revision "dr1-read".
    func needsMe(answers: [String: Any] = [:], revision: String = "dr1-read") throws -> Data {
        var json = try JSONSerialization.jsonObject(with: appFixture("app-needs-me")) as! [String: Any]
        var requests = json["requests"] as! [[String: Any]]
        requests[0]["humanAnswers"] = answers
        requests[0]["decisionRevision"] = revision
        json["requests"] = requests
        return try JSONSerialization.data(withJSONObject: json)
    }

    /// The same decision once its first answer is in, at a new revision.
    func needsMeAfterReach() throws -> Data { try needsMe(answers: ["reach": "wifi"], revision: "dr1-after") }

    func emptyNeedsMe() throws -> Data { try appFixture("app-needs-me-empty") }

    /// A paired session whose Mac is `script`, with the list already read once.
    func session(
        _ replies: [ScriptedProtocol.Reply], outbox: any AnswerOutbox = MemoryAnswerOutbox()
    ) async throws -> (RemoteSession, Script) {
        let script = Script(try [.status(200, needsMe())] + replies)
        let endpoint = RemoteEndpoint(kind: .loopback, host: "127.0.0.1", port: 7433)
        let client = script.client()
        // Paired already: `pair(link:)` starts a check of its own, which would read the script out of turn.
        let remote = RemoteSession(
            store: MemoryPairingStore(RemotePairing(code: try PairingCode(parsing: link), pairedAt: .now)),
            outbox: outbox, answerRetryDelay: .zero,
            connect: { _ in RemoteConnector.Outcome(status: .connected(endpoint), client: client) })
        await remote.refresh()
        return (remote, script)
    }

    func posts(_ script: Script) -> [ScriptedProtocol.Seen] { script.requests.filter { $0.method == "POST" } }

    func bodies(_ script: Script) throws -> [[String: Any]] {
        try posts(script).map { try JSONSerialization.jsonObject(with: $0.body ?? Data()) as! [String: Any] }
    }

    @Test func sendsEachOpenQuestionInOrderAtTheRevisionTheLastReceiptGave() async throws {
        let (remote, script) = try await session([
            .status(200, try appFixture("app-receipt-recorded")), .status(200, try appFixture("app-receipt-returned")),
            .status(200, try emptyNeedsMe()),
        ])
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(picks: ["notify": "push", "reach": "wifi"]), for: decision)
        await remote.send(decision)

        let sent = try bodies(script)
        #expect(sent.map { $0["questionId"] as? String } == ["reach", "notify"])
        // The second goes at the revision the first receipt returned, not the one first read.
        #expect(sent.map { $0["expectedRevision"] as? String } == ["dr1-read", "dr1-0a1b2c3d4e5f60718293a4b5"])
        let record = try #require(remote.sent[decision.id])
        #expect(record.outcome == .returned)
        #expect(record.answers.map(\.answer) == ["Option B", "Option B"])
        #expect(record.answers.map(\.state) == [.sent, .sent])
        #expect(remote.draft(for: decision) == AppAnswerDraft())
        #expect(remote.shownRequests?.isEmpty == true)
    }

    /// The first of two answers is never confirmed. Only it is sent, the record says the second wasn't, and the
    /// second pick waits.
    @Test func anUnconfirmedFirstAnswerHoldsBackTheRest() async throws {
        let unsaved = try appFixture("app-error-503-unsaved")
        let (remote, script) = try await session([
            .status(503, unsaved), .status(503, unsaved), .status(503, unsaved), .status(200, try needsMe()),
            .status(503, unsaved),
        ])
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(picks: ["reach": "wifi", "notify": "push"]), for: decision)
        await remote.send(decision)

        #expect(try bodies(script).map { $0["questionId"] as? String } == ["reach", "reach", "reach", "reach"])
        let record = try #require(remote.sent[decision.id])
        #expect(record.outcome == .notFinished)
        #expect(record.answers.map(\.state) == [.unconfirmed, .notSent])
        #expect(remote.draft(for: decision).picks == ["reach": "wifi", "notify": "push"])
    }

    /// Once the unconfirmed answer lands, the rest goes too, at the revision of a fresh read.
    @Test func aResentFirstAnswerCarriesTheChainOn() async throws {
        let unsaved = try appFixture("app-error-503-unsaved")
        let (remote, script) = try await session([
            .status(503, unsaved), .status(503, unsaved), .status(503, unsaved), .status(200, try needsMe()),
            .status(200, try appFixture("app-receipt-recorded")), .status(200, try needsMeAfterReach()),
            .status(200, try appFixture("app-receipt-returned")), .status(200, try emptyNeedsMe()),
        ])
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(picks: ["reach": "wifi", "notify": "push"]), for: decision)
        await remote.send(decision)

        let sent = try bodies(script)
        #expect(sent.map { $0["questionId"] as? String } == ["reach", "reach", "reach", "reach", "notify"])
        #expect(sent.last?["expectedRevision"] as? String == "dr1-after")
        let record = try #require(remote.sent[decision.id])
        #expect(record.outcome == .returned)
        #expect(record.answers.map(\.question) == ["Question one?", "Question two?"])
        #expect(record.answers.map(\.state) == [.sent, .sent])
        #expect(remote.draft(for: decision) == AppAnswerDraft())
    }

    /// Unpairing stops the phone: nothing it held back goes to a Mac later, this one or another.
    @Test func unpairEmptiesTheOutbox() async throws {
        let outbox = MemoryAnswerOutbox()
        let unsaved = try appFixture("app-error-503-unsaved")
        let (remote, _) = try await session(
            [
                .status(503, unsaved), .status(503, unsaved), .status(503, unsaved), .status(200, try needsMe()),
                .status(503, unsaved),
            ], outbox: outbox)
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(reply: "Private words."), for: decision)
        await remote.send(decision)
        #expect(try outbox.load().count == 1)
        // What Pair Again's confirmation says it will drop.
        #expect(remote.unsentAnswers == 1)
        remote.unpair()
        #expect(try outbox.load().isEmpty)
        #expect(remote.unsentAnswers == 0)
    }

    /// Unpair in the middle of a send of two answers: the second is neither saved nor sent under the old credential.
    @Test func unpairDuringASendStopsTheRest() async throws {
        let outbox = HookedOutbox()
        let (remote, script) = try await session(
            [
                .status(200, try appFixture("app-receipt-recorded")),
                .status(200, try appFixture("app-receipt-returned")),
            ], outbox: outbox)
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(picks: ["notify": "push", "reach": "wifi"]), for: decision)
        // The first receipt clears its entry; the person unpairs right then.
        outbox.onRemove = { MainActor.assumeIsolated { remote.unpair() } }
        await remote.send(decision)

        #expect(try bodies(script).map { $0["questionId"] as? String } == ["reach"])
        #expect(try outbox.load().isEmpty)
        #expect(remote.sent.isEmpty)
    }

    /// The count Unpair's confirmation shows is kept, not read from the outbox each time a view asks.
    @Test func theUnsentCountDoesNotReadTheOutboxEachTime() async throws {
        let outbox = HookedOutbox()
        let unsaved = try appFixture("app-error-503-unsaved")
        let (remote, _) = try await session(
            [
                .status(503, unsaved), .status(503, unsaved), .status(503, unsaved), .status(200, try needsMe()),
                .status(503, unsaved),
            ], outbox: outbox)
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(reply: "Held."), for: decision)
        await remote.send(decision)
        #expect(remote.unsentAnswers == 1)
        let loads = outbox.loads
        for _ in 0..<5 { _ = remote.unsentAnswers }
        #expect(outbox.loads == loads)
    }

    /// An entry saved under another pairing's credential is never sent to this Mac, and stays for that Mac's session.
    @Test func anotherPairingsAnswerStaysUnsent() async throws {
        let outbox = MemoryAnswerOutbox()
        try outbox.add(
            PendingAnswer(
                id: "answerother1", credentialID: "another-credential", requestID: "qitem-x", body: Data("{}".utf8)))
        let (_, script) = try await session([], outbox: outbox)
        #expect(posts(script).isEmpty)
        #expect(try outbox.load().map(\.id) == ["answerother1"])
    }

    @Test func aReplyIsOneSubmissionUnderTheFirstOpenQuestion() async throws {
        let (remote, script) = try await session([
            .status(200, try appFixture("app-receipt-returned")), .status(200, try emptyNeedsMe()),
        ])
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(reply: "Wi-Fi for now."), for: decision)
        await remote.send(decision)

        let sent = try bodies(script)
        #expect(sent.count == 1)
        #expect(sent.first?["questionId"] as? String == "reach")
        #expect((sent.first?["answer"] as? [String: String])?["text"] == "Wi-Fi for now.")
        #expect(remote.sent[decision.id]?.answers.map(\.answer) == ["Wi-Fi for now."])
    }

    @Test func aKeptAnswerSaysSo() async throws {
        let (remote, _) = try await session([
            .status(200, try appFixture("app-receipt-recorded")), .status(200, try appFixture("app-receipt-kept")),
            .status(200, try emptyNeedsMe()),
        ])
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(picks: ["reach": "wifi", "notify": "push"]), for: decision)
        await remote.send(decision)
        #expect(remote.sent[decision.id]?.outcome == .kept(message: "Message text."))
    }

    @Test func someoneAnsweringFirstIsAlreadyAnswered() async throws {
        let outbox = MemoryAnswerOutbox()
        let (remote, _) = try await session(
            [.status(409, try appFixture("app-error-409-returned")), .status(200, try emptyNeedsMe())], outbox: outbox)
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(reply: "Fine."), for: decision)
        await remote.send(decision)
        #expect(remote.sent[decision.id]?.outcome == .alreadyAnswered)
        #expect(try outbox.load().isEmpty)
    }

    @Test func aDecisionThatChangedNeedsALookAgain() async throws {
        let conflict = Data(#"{"error":"decision_revision_changed","currentRevision":"dr1-new"}"#.utf8)
        let (remote, _) = try await session([.status(409, conflict), .status(200, try emptyNeedsMe())])
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(reply: "Fine."), for: decision)
        await remote.send(decision)
        #expect(remote.sent[decision.id]?.outcome == .changed)
        // The picks wait for the fresh look.
        #expect(remote.draft(for: decision).reply == "Fine.")
        remote.forgetSent(decision.id)
        #expect(remote.sent[decision.id] == nil)
    }

    /// The contract: save the id and body before sending, and after an uncertain end resend exactly those. Three
    /// attempts answer 503, then the check after Send resends once more, and that answers 503 too.
    @Test func anUnfinishedSendStaysQueuedUnderItsID() async throws {
        let outbox = MemoryAnswerOutbox()
        let unsaved = try appFixture("app-error-503-unsaved")
        let (remote, script) = try await session(
            [
                .status(503, unsaved), .status(503, unsaved), .status(503, unsaved), .status(200, try needsMe()),
                .status(503, unsaved),
            ], outbox: outbox)
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(reply: "Fine."), for: decision)
        await remote.send(decision)

        #expect(remote.sent[decision.id]?.outcome == .notFinished)
        let pending = try outbox.load()
        #expect(pending.count == 1)
        let paths = posts(script).map(\.path)
        #expect(paths.count == 4)
        #expect(Set(paths) == ["/api/apps/v1/answers/\(pending[0].id)"])
    }

    @Test func aResendThatFinishesUpdatesTheRecord() async throws {
        let outbox = MemoryAnswerOutbox()
        let unsaved = try appFixture("app-error-503-unsaved")
        let (remote, script) = try await session(
            [
                .status(503, unsaved), .status(503, unsaved), .status(503, unsaved), .status(200, try needsMe()),
                .status(200, try appFixture("app-receipt-returned")),
            ], outbox: outbox)
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(reply: "Fine."), for: decision)
        await remote.send(decision)

        #expect(remote.sent[decision.id]?.outcome == .returned)
        #expect(try outbox.load().isEmpty)
        #expect(Set(posts(script).map(\.path)).count == 1)
    }

    @Test func nothingIsSentBeforeEveryQuestionIsPicked() async throws {
        let (remote, script) = try await session([])
        let decision = try #require(remote.shownRequests?.first)
        remote.setDraft(AppAnswerDraft(picks: ["reach": "wifi"]), for: decision)
        await remote.send(decision)
        #expect(posts(script).isEmpty)
        #expect(remote.sent[decision.id] == nil)
    }

    @Test func picksAreKeptPerDecisionUntilSent() async throws {
        let (remote, _) = try await session([])
        let decisions = try #require(remote.shownRequests)
        remote.setDraft(AppAnswerDraft(picks: ["reach": "wifi"]), for: decisions[0])
        remote.setDraft(AppAnswerDraft(reply: "Later."), for: decisions[1])
        #expect(remote.draft(for: decisions[0]).picks == ["reach": "wifi"])
        #expect(remote.draft(for: decisions[1]).reply == "Later.")
    }

    @Test func keepFreshChecksAgainWhileItRuns() async throws {
        let checks = Mutex(0)
        let remote = RemoteSession(
            store: MemoryPairingStore(),
            connect: { _ in
                checks.withLock { $0 += 1 }
                return RemoteConnector.Outcome(status: .unreachable(detail: nil), client: nil)
            })
        remote.pair(link: link)
        let running = Task { await remote.keepFresh(every: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        running.cancel()
        await running.value
        #expect(checks.withLock { $0 } >= 3)
    }
}

/// A memory outbox that counts reads and runs `onRemove` once, after the first removal.
final class HookedOutbox: AnswerOutbox, @unchecked Sendable {
    private let inner = MemoryAnswerOutbox()
    private let reads = Mutex(0)
    var onRemove: (@Sendable () -> Void)?

    var loads: Int { reads.withLock { $0 } }

    func load() throws -> [PendingAnswer] {
        reads.withLock { $0 += 1 }
        return try inner.load()
    }
    func add(_ answer: PendingAnswer) throws { try inner.add(answer) }
    func remove(id: String) throws {
        try inner.remove(id: id)
        let hook = onRemove
        onRemove = nil
        hook?()
    }
    func removeAll() throws { try inner.removeAll() }
}

@Suite struct AnswerOutboxTests {
    let entry = PendingAnswer(id: "answer1234", credentialID: "c", requestID: "qitem-1", body: Data(#"{"a":1}"#.utf8))

    /// With a space, as in the phone's "Application Support".
    func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appending(
            path: "outbox support \(UUID().uuidString)/pending-answers.json")
    }

    /// Two entries in a folder whose name has a space both stay, and Unpair's `removeAll` empties them.
    @Test func aFolderWithASpaceKeepsEveryEntry() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let outbox = FileAnswerOutbox(url: url)
        try outbox.add(entry)
        var second = entry
        second.id = "answer5678"
        try outbox.add(second)
        #expect(try outbox.load().map(\.id) == ["answer1234", "answer5678"])
        try outbox.removeAll()
        #expect(try outbox.load().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func aFileOutboxSurvivesBeingOpenedAgain() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileAnswerOutbox(url: url).add(entry)
        let reopened = FileAnswerOutbox(url: url)
        #expect(try reopened.load() == [entry])
        try reopened.remove(id: "answer1234")
        #expect(try FileAnswerOutbox(url: url).load().isEmpty)
    }

    /// A file that won't decode would block every Send. It moves aside, and the outbox starts empty.
    @Test func aDamagedFileMovesAside() throws {
        let url = temporaryURL()
        let folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let outbox = FileAnswerOutbox(url: url)
        #expect(try outbox.load().isEmpty)
        try outbox.add(entry)
        #expect(try outbox.load() == [entry])
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(names.contains { $0.hasPrefix("pending-answers.damaged-") })
    }

    /// Saving the same id again replaces the entry, in memory as on file.
    @Test(arguments: [true, false]) func addingTheSameIDReplacesIt(onFile: Bool) throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let outbox: any AnswerOutbox = onFile ? FileAnswerOutbox(url: url) : MemoryAnswerOutbox()
        try outbox.add(entry)
        var again = entry
        again.body = Data(#"{"a":2}"#.utf8)
        try outbox.add(again)
        #expect(try outbox.load() == [again])
    }

    @Test func removingAllEmptiesIt() throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let outbox = FileAnswerOutbox(url: url)
        try outbox.add(entry)
        try outbox.removeAll()
        #expect(try outbox.load().isEmpty)
    }
}
