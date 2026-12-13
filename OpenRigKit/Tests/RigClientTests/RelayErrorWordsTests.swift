import Foundation
import RigModel
import Testing

@testable import RigClient

/// What the phone shows when the Mac refuses a call, from the relay's real answer to the words on each screen.
extension RelayDeskClientTests {
    static let mac = "Artem's MacBook Pro"
    static let bearerWords = "Update OpenRig on this phone: this Mac needs the newer app. Nothing was done."
    static let cannotCheckWords =
        "This Mac couldn't check this phone with its rig daemon. Nothing was done. Try again in a moment."

    /// The error each kind of call ends in: a read of rigs, a row action, and a message.
    func failures(_ client: RelayDeskClient) async -> (
        read: RelayDeskError?, row: RelayDeskError?, send: RelayDeskError?
    ) {
        var read, row, send: RelayDeskError?
        do { _ = try await client.rigs() } catch { read = error }
        do { try await client.gotIt(row: "qitem-1") } catch { row = error }
        do { try await client.message(session: Self.seat, text: "hi") } catch { send = error }
        return (read, row, send)
    }

    /// Every screen shows the Mac's own words, and none of them tells the person to update the Mac.
    func expectMacWords(_ words: String, _ failed: (read: RelayDeskError?, row: RelayDeskError?, send: RelayDeskError?))
    {
        guard let read = failed.read, let row = failed.row, let send = failed.send else {
            Issue.record("a call went through: \(failed)")
            return
        }
        #expect(RelayErrorWords.read(read, mac: Self.mac) == words)
        #expect(RelayErrorWords.promptRead(read, mac: Self.mac) == words)
        #expect(RelayErrorWords.rowAction(row, mac: Self.mac) == words)
        #expect(RemoteSend.message(to: "dev-b1").words(for: send) == words)
        #expect(RemoteSend.task(for: "dev-b1").words(for: send) == words)
        #expect(PromptOutcome(.allowOnce, .failure(send)) == .failed(words))
    }

    /// A phone that sends no token hears the Mac's `bearer_required`: update the phone.
    @Test func aMissingTokenSaysUpdateThePhone() async throws {
        let desk = ClientDesk()
        desk.rowForYou = true
        let (relay, port) = try await serve(desk)
        defer { relay.stop() }
        let secret = self.secret
        let client = RelayDeskClient(token: "") {
            let channel = RelayChannel(host: "127.0.0.1", port: port, identity: "cred-a", secret: secret)
            try await channel.open()
            return channel
        }
        let failed = await failures(client)
        #expect(failed.read == .refusedSaying(Self.bearerWords))
        expectMacWords(Self.bearerWords, failed)
        #expect(desk.done.isEmpty)
    }

    /// The Mac couldn't ask the daemon about the token: `cannot_check`, in the Mac's words.
    @Test func aTokenTheMacCannotCheckSaysSo() async throws {
        let desk = ClientDesk()
        desk.rowForYou = true
        let daemon = CheckingDaemon()
        daemon.status = 500
        let (relay, port) = try await serve(desk, daemon: daemon)
        defer { relay.stop() }
        let failed = await failures(client(ports: [port]))
        #expect(failed.read == .refusedSaying(Self.cannotCheckWords))
        expectMacWords(Self.cannotCheckWords, failed)
        #expect(desk.done.isEmpty)
    }

    /// Allow once lost its reply and the resend was refused: the refusal covers only the resend, so the first may have
    /// run. The phone says so rather than "Nothing was done".
    @Test func aResendTheMacCannotCheckIsStillUncertain() async throws {
        let desk = ClientDesk()
        let broken = CheckingDaemon()
        broken.status = 500
        let (first, one) = try await serve(desk)
        let (second, two) = try await serve(desk, daemon: broken)
        defer { second.stop() }
        let client = client(ports: [one, two])
        let shown = try await client.prompt(session: Self.seat)
        desk.onPerform = { first.stop() }
        await #expect(throws: RelayDeskError.lostReply) { try await client.allowOnce(shown) }
        #expect(desk.done.count == 1)
    }

    /// The Mac doesn't offer the call at all: a phone newer than the Mac. Here updating the Mac is right.
    @Test func aCallTheMacDoesNotOfferSaysUpdateTheMac() async throws {
        let relay = RelayServer(keys: ["cred-a": secret], host: "127.0.0.1", port: 0) { _ in
            AsyncThrowingStream { $0.finish() }
        }
        let port = try await relay.start()
        defer { relay.stop() }
        let failed = await failures(client(ports: [port]))
        for error in [failed.read, failed.row, failed.send] { #expect(error == .refused) }
        #expect(RelayErrorWords.read(.refused, mac: Self.mac)?.contains("Update OpenRig on the Mac") == true)
    }

    /// Refusals that carry no words of the Mac's own still read as plain words, and don't guess which device is old.
    @Test func aRefusalWithoutWordsNamesNoDevice() {
        let silent: [RelayDeskError] = [.failed(""), .refusedSaying(""), .decoding("keyNotFound(\"rigs\")")]
        for error in silent {
            let shown = [
                RelayErrorWords.read(error, mac: Self.mac) ?? "", RelayErrorWords.promptRead(error, mac: Self.mac),
                RelayErrorWords.rowAction(error, mac: Self.mac),
                RemoteSend.message(to: "dev-b1").words(for: error),
                Self.outcomeWords(PromptOutcome(.allowOnce, .failure(error))),
            ]
            for words in shown {
                #expect(!words.isEmpty, "\(error)")
                #expect(!words.contains("Update OpenRig on the Mac"), "\(error): \(words)")
                #expect(!words.contains("Update OpenRig on this phone"), "\(error): \(words)")
                #expect(!words.contains("keyNotFound"), "\(error): \(words)")
            }
        }
        #expect(RelayErrorWords.read(.cancelled, mac: Self.mac) == nil)
    }

    /// A read whose reply was lost says the Mac couldn't be reached, on the Rigs and prompt screens alike.
    @Test func aLostReadReplySaysUnreachable() {
        #expect(RelayErrorWords.read(.lostReply, mac: Self.mac)?.hasPrefix("Can't reach") == true)
        #expect(RelayErrorWords.promptRead(.lostReply, mac: Self.mac).hasPrefix("Couldn't reach"))
    }

    static func outcomeWords(_ outcome: PromptOutcome) -> String {
        if case .failed(let words) = outcome { words } else { "" }
    }
}
