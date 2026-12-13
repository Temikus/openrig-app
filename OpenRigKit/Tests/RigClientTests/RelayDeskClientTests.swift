import Foundation
import Network
import RigDomain
import RigModel
import Testing

@testable import RigClient

/// The phone's client for the relay's Mac-side calls, against a real `RelayServer` on 127.0.0.1 and a test desk. No
/// daemon, no seat.
@Suite(.serialized, .relaySockets) struct RelayDeskClientTests {
    static let seat = "dev-b1@openrig-app"
    static let asked = "2026-11-24T04:00:00.000Z"
    let secret = RelayLink.newSecret()

    static let token = "orapp_phone"

    /// A started relay with `desk` in front of `daemon`, and its port. The daemon accepts the token unless told not to.
    func serve(_ desk: ClientDesk, daemon: CheckingDaemon = CheckingDaemon()) async throws -> (RelayServer, UInt16) {
        let relay = RelayServer(
            keys: ["cred-a": secret], host: "127.0.0.1", port: 0, desk: desk, forward: daemon.forward)
        return (relay, try await relay.start())
    }

    /// A relay with `desk`, and a client that opens a fresh channel to it whenever it needs one.
    func start(_ desk: ClientDesk) async throws -> (RelayServer, RelayDeskClient) {
        let (relay, port) = try await serve(desk)
        return (relay, client(ports: [port]))
    }

    /// A client whose first channel goes to the first port and every later one to the last.
    func client(ports: [UInt16], keep: ChannelBox? = nil, timeout: Duration = .seconds(15)) -> RelayDeskClient {
        let opened = Counter()
        let secret = self.secret
        return RelayDeskClient(token: Self.token, timeout: timeout) {
            let port = ports[min(opened.next(), ports.count - 1)]
            let channel = RelayChannel(host: "127.0.0.1", port: port, identity: "cred-a", secret: secret)
            try await channel.open()
            keep?.add(channel)
            return channel
        }
    }

    @Test func readsRoundTrip() async throws {
        let desk = ClientDesk()
        desk.list = RelayNeedsYou(
            items: [RelayNeedsYouItem(kind: "ask", id: "qitem:q1", rig: "openrig-app", title: "Pick one", row: "q1")],
            attentionElsewhere: [.init(rig: "denkeeper", count: 2)])
        desk.rigList = [RelayRig(id: "r1", name: "openrig-app", state: "running", seats: 7)]
        desk.seatList = [
            RelaySeat(
                session: Self.seat, name: "dev-b1", state: "running", currentRow: "task 10", active: 1, blocked: 0,
                contextUsed: 0.4, runtime: "claude-code", atPrompt: true)
        ]
        let (relay, client) = try await start(desk)
        defer { relay.stop() }
        #expect(try await client.needsYou() == desk.list)
        #expect(try await client.rigs() == desk.rigList)
        #expect(try await client.seats(rig: "openrig-app") == desk.seatList)
        let prompt = try await client.prompt(session: Self.seat)
        #expect(prompt.command == "npm test")
        #expect(prompt.observedAt == Self.asked)
        #expect(prompt.canAllowOnce && prompt.canDecline)
    }

    @Test func actingCallsRoundTrip() async throws {
        let desk = ClientDesk()
        desk.rowForYou = true
        let (relay, client) = try await start(desk)
        defer { relay.stop() }
        let prompt = try await client.prompt(session: Self.seat)
        try await client.allowOnce(prompt)
        desk.reading = ClientDesk.prompt()
        try await client.decline(try await client.prompt(session: Self.seat), reason: "")
        try await client.reply(row: "qitem-1", text: "on it")
        try await client.gotIt(row: "qitem-1")
        try await client.done(row: "qitem-1", replied: true)
        try await client.message(session: Self.seat, text: "hi")
        try await client.task(session: Self.seat, summary: "S", body: "B")
        #expect(desk.done.count == 7)
        #expect(
            desk.done.first
                == .answerPrompt(session: Self.seat, keys: "1", reason: "OpenRig phone: allow once npm test"))
        #expect(desk.done.last == .create(destination: Self.seat, summary: "S", body: "B", priority: .routine))
    }

    @Test func eachRefusalDecodes() async throws {
        let desk = ClientDesk()
        let (relay, client) = try await start(desk)
        defer { relay.stop() }
        let shown = try await client.prompt(session: Self.seat)

        await #expect(throws: RelayDeskError.notForYou) { try await client.gotIt(row: "qitem-1") }

        desk.reading = ClientDesk.prompt(asked: "2026-11-24T04:09:00.000Z")
        await #expect(throws: RelayDeskError.promptChanged) { try await client.allowOnce(shown) }

        desk.reading = nil
        await #expect(throws: RelayDeskError.promptGone) { try await client.decline(shown, reason: "") }
        await #expect(throws: RelayDeskError.promptGone) { _ = try await client.prompt(session: Self.seat) }

        desk.reading = ClientDesk.prompt(yes: nil)
        await #expect(throws: RelayDeskError.cannotAllowOnce) { try await client.allowOnce(shown) }
        desk.reading = ClientDesk.prompt(no: nil)
        await #expect(throws: RelayDeskError.cannotDecline) { try await client.decline(shown, reason: "") }

        desk.result = .failed("target_needs_input: waiting at a prompt")
        await #expect(throws: RelayDeskError.targetNeedsInput) {
            try await client.message(session: Self.seat, text: "x")
        }
        desk.result = .failed("rig exited with status 1")
        await #expect(throws: RelayDeskError.failed("rig exited with status 1")) {
            try await client.task(session: Self.seat, summary: "S", body: "")
        }

        desk.result = .done
        desk.mismatch = "This Mac now acts as sam@external."
        await #expect(throws: RelayDeskError.actorMismatch("This Mac now acts as sam@external.")) {
            try await client.message(session: Self.seat, text: "x")
        }
        desk.mismatch = nil

        await #expect(throws: RelayDeskError.notFound("No rig nowhere.")) { _ = try await client.seats(rig: "nowhere") }
        #expect(desk.done.count == 2, "only the two whose action ran and failed")
    }

    /// A relay without a desk refuses every Mac-side call: the phone says the Mac can't do it.
    @Test func aRelayWithoutADeskRefuses() async throws {
        let relay = RelayServer(keys: ["cred-a": secret], host: "127.0.0.1", port: 0) { _ in
            AsyncThrowingStream { $0.finish() }
        }
        let port = try await relay.start()
        defer { relay.stop() }
        let secret = self.secret
        let client = RelayDeskClient(token: Self.token) {
            let channel = RelayChannel(host: "127.0.0.1", port: port, identity: "cred-a", secret: secret)
            try await channel.open()
            return channel
        }
        await #expect(throws: RelayDeskError.refused) { _ = try await client.needsYou() }
    }

    /// Every call carries the phone's token, the resend after a lost reply included. The relay's check is where it
    /// shows: one per call, each with only that header.
    @Test func everyCallCarriesTheToken() async throws {
        let desk = ClientDesk()
        let daemon = CheckingDaemon()
        let (first, one) = try await serve(desk, daemon: daemon)
        let (second, two) = try await serve(desk, daemon: daemon)
        defer { second.stop() }
        let client = client(ports: [one, two])
        let shown = try await client.prompt(session: Self.seat)
        desk.onPerform = {
            desk.reading = nil
            first.stop()
        }
        await #expect(throws: RelayDeskError.probablyAnswered) { try await client.allowOnce(shown) }
        _ = try await client.rigs()
        try await client.message(session: Self.seat, text: "hi")
        #expect(daemon.seen.count == 5, "the prompt, allow once and its resend, rigs, the message")
        #expect(daemon.seen.allSatisfy { $0.headers == ["Authorization": "Bearer \(Self.token)"] })
    }

    /// The Mac refuses the token: reads and actions fail as `unpaired`, aren't asked again, and the hook hears it.
    @Test func aRefusedTokenIsUnpaired() async throws {
        let desk = ClientDesk()
        let daemon = CheckingDaemon()
        daemon.status = 401
        let (relay, port) = try await serve(desk, daemon: daemon)
        defer { relay.stop() }
        let client = client(ports: [port])
        let heard = Counter()
        await client.whenUnpaired { _ = heard.next() }
        await #expect(throws: RelayDeskError.unpaired) { _ = try await client.rigs() }
        await #expect(throws: RelayDeskError.unpaired) { try await client.message(session: Self.seat, text: "x") }
        #expect(daemon.seen.count == 2, "a refused read isn't asked again")
        #expect(desk.done.isEmpty)
        for _ in 0..<50 where heard.peek < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(heard.peek == 2)
    }

    /// Allow once lost its reply, and the token was revoked before the resend. The first may have run, so the phone
    /// hears `lostReply`, not "nothing was sent"; the hook still hears the revoke.
    @Test func aResendRefusedAsUnpairedIsStillUncertain() async throws {
        let desk = ClientDesk()
        let revoked = CheckingDaemon()
        revoked.status = 401
        let (first, one) = try await serve(desk)
        let (second, two) = try await serve(desk, daemon: revoked)
        defer { second.stop() }
        let client = client(ports: [one, two])
        let heard = Counter()
        await client.whenUnpaired { _ = heard.next() }
        let shown = try await client.prompt(session: Self.seat)
        desk.onPerform = { first.stop() }
        await #expect(throws: RelayDeskError.lostReply) { try await client.allowOnce(shown) }
        #expect(desk.done.count == 1)
        #expect(revoked.seen.count == 1, "the resend reached the relay")
        for _ in 0..<50 where heard.peek < 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(heard.peek == 1)
    }

    /// As above, with the Mac acting as someone else by the resend: the first may still have run.
    @Test func aResendRefusedAsActorMismatchIsStillUncertain() async throws {
        let desk = ClientDesk()
        let (first, one) = try await serve(desk)
        let (second, two) = try await serve(desk)
        defer { second.stop() }
        let client = client(ports: [one, two])
        let shown = try await client.prompt(session: Self.seat)
        desk.onPerform = {
            desk.mismatch = "This Mac now acts as sam@external."
            first.stop()
        }
        await #expect(throws: RelayDeskError.lostReply) { try await client.allowOnce(shown) }
        #expect(desk.done.count == 1)
    }

    /// A read lost with its connection is asked again on a new one.
    @Test func aReadRetriesOnANewConnection() async throws {
        let desk = ClientDesk()
        let (first, one) = try await serve(desk)
        let (second, two) = try await serve(desk)
        defer { second.stop() }
        let client = client(ports: [one, two])
        desk.onRead = { first.stop() }
        #expect(try await client.rigs() == [])
        #expect(desk.reads == 2, "asked once on each connection")
    }

    /// Allow once whose reply is lost: the client resends once on a new connection. The first went through, so the
    /// Mac's re-read finds the stop gone and refuses; nothing is typed twice, and the phone hears `probablyAnswered`.
    @Test func allowOnceResentAfterALostReplyTypesOnce() async throws {
        let desk = ClientDesk()
        let (first, one) = try await serve(desk)
        let (second, two) = try await serve(desk)
        defer { second.stop() }
        let client = client(ports: [one, two])
        let shown = try await client.prompt(session: Self.seat)
        desk.onPerform = {
            desk.reading = nil  // the answer took: the prompt is gone
            first.stop()  // and the reply is lost with the connection
        }
        await #expect(throws: RelayDeskError.probablyAnswered) { try await client.allowOnce(shown) }
        #expect(desk.done.count == 1)
    }

    /// The same, but the seat asked again meanwhile: the phone hears its answer went through and a new prompt is up.
    @Test func aResendThatFindsANewPromptSaysSo() async throws {
        let desk = ClientDesk()
        let (first, one) = try await serve(desk)
        let (second, two) = try await serve(desk)
        defer { second.stop() }
        let client = client(ports: [one, two])
        let shown = try await client.prompt(session: Self.seat)
        desk.onPerform = {
            desk.reading = ClientDesk.prompt(asked: "2026-11-24T04:01:00.000Z")
            first.stop()
        }
        await #expect(throws: RelayDeskError.answeredThenNewPrompt) { try await client.decline(shown, reason: "") }
        #expect(desk.done.count == 1)
    }

    /// review-code's probe: the phone polls Needs you while the person taps. Reads and messages at once share one
    /// channel, one call at a time, and every message is performed exactly once.
    @Test func callsAtOnceShareTheChannel() async throws {
        let desk = ClientDesk()
        desk.slowReads = true
        let (relay, client) = try await start(desk)
        defer { relay.stop() }
        _ = try await client.rigs()  // the channel is open before the burst, so every call shares it
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in 0..<20 {
                group.addTask { _ = try await client.rigs() }
                group.addTask { try await client.message(session: Self.seat, text: "m\(n)") }
            }
            try await group.waitForAll()
        }
        #expect(desk.done.count == 20)
    }

    /// review-code's probe: a call that never gets an answer (lid shut, relay stalled) must not hold every call behind
    /// it. It times out, its channel closes, and the next call runs on a new one.
    @Test func aStuckCallTimesOutAndFreesTheLine() async throws {
        let desk = ClientDesk()
        desk.hangReads = true
        let (relay, port) = try await serve(desk)
        defer { relay.stop() }
        let client = client(ports: [port], timeout: .milliseconds(400))
        let stuck = Task { try await client.rigs() }
        try await Task.sleep(for: .milliseconds(100))
        let started = ContinuousClock.now
        try await client.message(session: Self.seat, text: "behind a stuck read")
        #expect(ContinuousClock.now - started < .seconds(2), "waited for one timeout, not for TCP")
        #expect(desk.done == [.send(session: Self.seat, text: "behind a stuck read")])
        await #expect(throws: RelayDeskError.lostReply) { _ = try await stuck.value }
    }

    /// A read whose screen went away while it waited its turn is skipped; a tapped action still runs.
    @Test func aCancelledReadIsSkippedButAnActionRuns() async throws {
        let desk = ClientDesk()
        desk.slowReads = true
        let (relay, port) = try await serve(desk)
        defer { relay.stop() }
        let client = client(ports: [port])
        _ = try await client.rigs()
        let reads = desk.reads
        let holding = Task { try await client.rigs() }
        try await Task.sleep(for: .milliseconds(5))
        let skipped = Task { try await client.rigs() }
        let tapped = Task { try await client.message(session: Self.seat, text: "tapped") }
        skipped.cancel()
        tapped.cancel()
        _ = try await holding.value
        await #expect(throws: RelayDeskError.cancelled) { _ = try await skipped.value }
        try await tapped.value
        #expect(desk.reads == reads + 1, "only the held read reached the Mac")
        #expect(desk.done == [.send(session: Self.seat, text: "tapped")])
    }

    /// A replaced client is closed: its channel goes, and later calls fail without sending or opening a new one.
    @Test func aClosedClientSendsNothing() async throws {
        let desk = ClientDesk()
        let (relay, port) = try await serve(desk)
        defer { relay.stop() }
        let channels = ChannelBox()
        let client = client(ports: [port], keep: channels)
        _ = try await client.rigs()
        await client.close()
        for _ in 0..<20 where channels.first?.isReady == true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(channels.first?.isReady == false, "its channel is closed")
        await #expect(throws: RelayDeskError.unreachable("closed")) {
            try await client.message(session: Self.seat, text: "x")
        }
        await #expect(throws: RelayDeskError.unreachable("closed")) { _ = try await client.rigs() }
        #expect(desk.done.isEmpty)
        #expect(channels.count == 1, "no new channel after close")
    }

    /// Closing beside a call in flight ends that call now, not at its timeout.
    @Test func closeEndsACallInFlight() async throws {
        let desk = ClientDesk()
        desk.hangReads = true
        let (relay, port) = try await serve(desk)
        defer { relay.stop() }
        let channels = ChannelBox()
        let client = client(ports: [port], keep: channels)
        let stuck = Task { try await client.rigs() }
        for _ in 0..<500 where !desk.asked.contains("rigs") { try await Task.sleep(for: .milliseconds(10)) }
        try #require(desk.asked.contains("rigs"), "the read reached the Mac before close")
        let started = ContinuousClock.now
        await client.close()
        await #expect(throws: RelayDeskError.self) { _ = try await stuck.value }
        #expect(ContinuousClock.now - started < .seconds(2), "ended by close, not by the 15 s timeout")
        #expect(channels.count == 1, "the read's retry didn't open a new channel")
    }

    /// A channel the system has marked failed or cancelled while idle isn't sent on: the call goes out on a new one,
    /// and isn't a lost reply. (A peer that closes cleanly still reads as ready to Network until the next read; that
    /// case stays `lostReply`.)
    @Test func aChannelThatDiedIdleIsReplaced() async throws {
        let desk = ClientDesk()
        let (relay, port) = try await serve(desk)
        defer { relay.stop() }
        let channels = ChannelBox()
        let client = client(ports: [port], keep: channels)
        _ = try await client.rigs()
        channels.first?.close()
        try await Task.sleep(for: .milliseconds(100))
        try await client.message(session: Self.seat, text: "after idle")
        #expect(desk.done == [.send(session: Self.seat, text: "after idle")])
        #expect(channels.count == 2, "a new channel was opened")
    }

    /// Any other acting call isn't resent: a lost reply may mean it ran, so the phone is told, not the seat twice.
    @Test func aMessageWithALostReplyIsNotResent() async throws {
        let desk = ClientDesk()
        let (first, one) = try await serve(desk)
        let (second, two) = try await serve(desk)
        defer { second.stop() }
        let client = client(ports: [one, two])
        desk.onPerform = { first.stop() }
        await #expect(throws: RelayDeskError.lostReply) { try await client.message(session: Self.seat, text: "hi") }
        #expect(desk.done.count == 1)
    }
}

/// The channels a test client opened, in order.
final class ChannelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var channels: [RelayChannel] = []
    func add(_ channel: RelayChannel) { lock.withLock { channels.append(channel) } }
    var first: RelayChannel? { lock.withLock { channels.first } }
    var count: Int { lock.withLock { channels.count } }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.withLock {
            defer { value += 1 }; return value
        }
    }
    var peek: Int { lock.withLock { value } }
}

/// A desk with settable answers that records every action. Reads and actions can run a hook, to drop a connection.
final class ClientDesk: RelayDesk, @unchecked Sendable {
    static func prompt(asked: String = RelayDeskClientTests.asked, yes: String? = "1", no: String? = "3")
        -> RelayPromptReading
    {
        RelayPromptReading(
            session: RelayDeskClientTests.seat, seatName: "dev-b1", command: "npm test", observedAt: asked,
            allowOnceKey: yes, declineKey: no)
    }

    private let lock = NSLock()
    var reading: RelayPromptReading? = ClientDesk.prompt()
    var list = RelayNeedsYou()
    var rigList: [RelayRig] = []
    var seatList: [RelaySeat] = []
    var rowForYou = false
    var mismatch: String?
    var result = RelayOutcome.done
    var onPerform: (@Sendable () -> Void)?
    var onRead: (@Sendable () -> Void)?
    /// Reads take a moment, so a call beside one would cross it if the channel weren't one call at a time.
    var slowReads = false
    /// Reads never answer in time, like a Mac whose lid just shut.
    var hangReads = false
    private(set) var done: [RigAction] = []
    /// `rigs()` calls only.
    private(set) var reads = 0
    /// Every read the relay made, by method name, in order: the lists and the reads an action makes first.
    var asked: [String] { lock.withLock { askedLog } }
    private var askedLog: [String] = []
    private func ask(_ name: String) { lock.withLock { askedLog.append(name) } }

    func needsYou() async -> RelayNeedsYou {
        ask("needsYou")
        return list
    }
    func prompt(session: String) async -> RelayPromptReading? {
        ask("prompt")
        return lock.withLock { reading }
    }
    func waitForNoPrompt(session: String) async -> (paneClear: Bool, daemonHolds: Bool) {
        ask("waitForNoPrompt")
        return (true, false)
    }
    func heldRow(session: String) async -> String? {
        ask("heldRow")
        return nil
    }
    func isMadeUp(_ row: String) async -> Bool {
        ask("isMadeUp")
        return false
    }
    func row(_ id: String) async -> QItem? {
        ask("row")
        return try? JSONDecoder().decode(
            QItem.self,
            from: Data(
                #"{"qitemId":"\#(id)","sourceSession":"orch-lead@openrig-app","destinationSession":"\#(rowForYou ? "you@external" : "dev-b2@openrig-app")","state":"pending","summary":"x"}"#
                    .utf8))
    }
    func isForPerson(_ row: QItem) async -> Bool {
        ask("isForPerson")
        return forYou(row, me: "you@external") != nil
    }
    func refusesActing() async -> String? {
        ask("refusesActing")
        return mismatch
    }
    func rigs() async -> [RelayRig] {
        ask("rigs")
        let hook = lock.withLock {
            reads += 1
            return reads == 1 ? onRead : nil
        }
        hook?()
        if slowReads { try? await Task.sleep(for: .milliseconds(20)) }
        if hangReads { try? await Task.sleep(for: .seconds(5)) }
        return rigList
    }
    func seats(rig: String) async -> [RelaySeat]? {
        ask("seats")
        return rig == "openrig-app" ? seatList : nil
    }
    func perform(_ action: RigAction) async -> RelayOutcome {
        let hook = lock.withLock {
            done.append(action)
            return done.count == 1 ? onPerform : nil
        }
        hook?()
        return result
    }
}
