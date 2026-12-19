import Foundation
import RigModel
import Testing

@testable import RigClient

@MainActor @Suite struct PairedMacsTests {
    /// Loopback accepts only two hosts, so each Mac here is one of them.
    static func link(_ host: String, credential: String, name: String, mac: String? = nil) -> String {
        "openrig-remote://pair?v=1&reach=loopback:7433:\(host)&actor=human-example@external&credential=\(credential)"
            + "&token=orapp_\(credential)&name=\(name)" + (mac.map { "&mac=\($0)" } ?? "")
    }
    let studio = Self.link("127.0.0.1", credential: "c-studio", name: "Studio", mac: "M-STUDIO")
    let laptop = Self.link("localhost", credential: "c-laptop", name: "Laptop", mac: "M-LAPTOP")

    func answer(_ id: String, for credential: String) -> PendingAnswer {
        PendingAnswer(id: id, credentialID: credential, requestID: "qitem-\(id)", body: Data("{}".utf8))
    }

    /// Each Mac's status comes from its host, so one Mac can be unpaired while the other is fine.
    func macs(
        _ vault: MemoryPairingVault = MemoryPairingVault(), outbox: any AnswerOutbox = MemoryAnswerOutbox(),
        status: [String: RemoteStatus] = [:]
    ) -> PairedMacs {
        PairedMacs(vault: vault, outbox: outbox) { slot, store in
            RemoteSession(
                slot: slot, store: store, outbox: outbox,
                connect: { code in
                    RemoteConnector.Outcome(
                        status: status[code.reaches[0].addresses[0]] ?? .unreachable(detail: nil), client: nil)
                })
        }
    }

    @Test func anOpenedLinkWaitsForTheYes() throws {
        let vault = MemoryPairingVault()
        let paired = macs(vault)
        paired.receive(openedLink: studio)
        #expect(paired.pendingCode?.name == "Studio")
        #expect(try vault.slots().isEmpty)
        paired.confirmPending()
        #expect(paired.pendingCode == nil)
        #expect(paired.macs.map(\.macName) == ["Studio"])
        #expect(try vault.slots().count == 1)
    }

    @Test func anotherMacsCodeAddsAMacAndBothComeBackAtLaunch() throws {
        let vault = MemoryPairingVault()
        let paired = macs(vault)
        paired.pair(link: studio)
        paired.pair(link: laptop)
        #expect(paired.macs.map(\.macName) == ["Studio", "Laptop"])
        #expect(Set(paired.macs.map(\.slot)).count == 2)

        let relaunched = macs(vault)
        #expect(relaunched.macs.map(\.macName) == ["Studio", "Laptop"], "in pairing order")
    }

    /// A new code from a paired Mac replaces only that Mac's pairing, in its place, and drops only its answers.
    @Test func aNewCodeFromAPairedMacReplacesThatMac() throws {
        let outbox = MemoryAnswerOutbox()
        let paired = macs(outbox: outbox)
        paired.pair(link: studio)
        paired.pair(link: laptop)
        let slot = paired.macs[0].slot
        try outbox.add(answer("studio1", for: "c-studio"))
        try outbox.add(answer("laptop1", for: "c-laptop"))

        paired.pair(link: Self.link("127.0.0.1", credential: "c-studio-2", name: "Studio renamed", mac: "M-STUDIO"))
        #expect(paired.macs.map(\.macName) == ["Studio renamed", "Laptop"])
        #expect(paired.macs[0].slot == slot)
        #expect(try outbox.load().map(\.id) == ["laptop1"])
    }

    @Test func removingAMacLeavesTheOthersPairingAndAnswers() async throws {
        let vault = MemoryPairingVault()
        let outbox = MemoryAnswerOutbox()
        let paired = macs(vault, outbox: outbox)
        paired.pair(link: studio)
        paired.pair(link: laptop)
        try outbox.add(answer("studio1", for: "c-studio"))
        try outbox.add(answer("laptop1", for: "c-laptop"))
        try outbox.add(answer("laptop2", for: "c-laptop"))
        await paired.refresh()
        #expect(paired.macs.map(\.unsentAnswers) == [1, 2], "each Mac's Remove counts only its own")

        paired.remove(paired.macs[0])
        #expect(paired.macs.map(\.macName) == ["Laptop"])
        #expect(try outbox.load().map(\.id) == ["laptop1", "laptop2"])
        #expect(macs(vault).macs.map(\.macName) == ["Laptop"])
    }

    /// Codes from Macs before the Mac id: the same name at the same address is the same Mac; another address isn't.
    @Test func aCodeWithoutAMacIDMatchesOnNameAndAddress() {
        let paired = macs()
        paired.pair(link: Self.link("127.0.0.1", credential: "c1", name: "Mini"))
        paired.pair(link: Self.link("127.0.0.1", credential: "c2", name: "Mini"))
        #expect(paired.macs.count == 1)
        #expect(paired.macs[0].pairing?.code.credentialID == "c2")
        paired.pair(link: Self.link("localhost", credential: "c3", name: "Mini"))
        #expect(paired.macs.count == 2)
    }

    /// A pairing made before the Mac id, then a new code from the same Mac, now with an id and on another port.
    @Test func aPairingWithoutAnIDIsReplacedByItsMacsNewCode() throws {
        let paired = macs()
        paired.pair(
            link: "openrig-remote://pair?v=1&reach=loopback:7433:127.0.0.1&actor=human-example@external"
                + "&credential=c1&token=orapp_c1&name=Mini")
        paired.pair(
            link: "openrig-remote://pair?v=1&reach=loopback:7444:127.0.0.1&actor=human-example@external"
                + "&credential=c2&token=orapp_c2&name=Mini&mac=M-MINI")
        #expect(paired.macs.count == 1)
        #expect(paired.macs[0].pairing?.code.credentialID == "c2")
    }

    /// A slot the Keychain won't read still owns its answers: only a full read of every slot drops strays.
    @Test func anUnreadableSlotKeepsItsAnswers() throws {
        let vault = UnreadableSlotVault(MemoryPairingVault())
        let outbox = MemoryAnswerOutbox()
        macs(vault.inner, outbox: outbox).pair(link: laptop)
        try outbox.add(answer("hidden1", for: "c-hidden"))
        _ = PairedMacs(vault: vault, outbox: outbox) { slot, store in
            RemoteSession(
                slot: slot, store: store, outbox: outbox,
                connect: { _ in
                    RemoteConnector.Outcome(status: .unreachable(detail: nil), client: nil)
                })
        }
        #expect(try outbox.load().map(\.id) == ["hidden1"])
    }

    /// Phones from before multi-Mac pairing kept one item, account `pairing`. It loads as a Mac, and a code from
    /// another Mac adds to it.
    @Test func theOldSinglePairingLoadsAsTheFirstMac() throws {
        let code = try PairingCode(parsing: Self.link("127.0.0.1", credential: "c-old", name: "Old"))
        let old = RemotePairing(code: code, pairedAt: .now)
        let paired = macs(MemoryPairingVault(["pairing": old]))
        #expect(paired.macs.map(\.slot) == ["pairing"])
        paired.pair(link: laptop)
        #expect(paired.macs.map(\.macName) == ["Old", "Laptop"])
    }

    /// Answers whose Mac is gone, e.g. after a remove the app didn't finish, never go anywhere.
    @Test func answersForAMacNoLongerHeldAreDroppedAtLaunch() throws {
        let vault = MemoryPairingVault()
        let outbox = MemoryAnswerOutbox()
        macs(vault, outbox: outbox).pair(link: laptop)
        try outbox.add(answer("gone1", for: "c-gone"))
        try outbox.add(answer("laptop1", for: "c-laptop"))
        _ = macs(vault, outbox: outbox)
        #expect(try outbox.load().map(\.id) == ["laptop1"])
    }

    @Test func oneMacUnpairedLeavesTheOtherConnected() async throws {
        let endpoint = RemoteEndpoint(kind: .loopback, host: "localhost", port: 7433)
        let paired = macs(status: ["127.0.0.1": .unpaired, "localhost": .connected(endpoint)])
        paired.pair(link: studio)
        paired.pair(link: laptop)
        await paired.refresh()
        #expect(paired.macs.map(\.status) == [.unpaired, .connected(endpoint)])
        #expect(paired.macs[0].needsYouList == nil)
        #expect(paired.macs[1].needsYouList?.count == 0)
    }

    @Test func aBrokenLinkAddsNothing() {
        let paired = macs()
        paired.pair(link: "openrig-remote://pair?v=9")
        #expect(paired.pairingError?.contains("newer OpenRig") == true)
        #expect(paired.isEmpty)
    }
}

/// A vault with one more slot whose item won't read, as a locked or damaged Keychain item might.
final class UnreadableSlotVault: PairingVault {
    let inner: MemoryPairingVault
    init(_ inner: MemoryPairingVault) { self.inner = inner }

    func slots() throws -> [String] { try inner.slots() + ["unreadable"] }
    func store(slot: String) -> any PairingStore {
        slot == "unreadable" ? FailingLoadStore() : inner.store(slot: slot)
    }

    final class FailingLoadStore: PairingStore {
        struct Failure: Error {}
        func load() throws -> RemotePairing? { throw Failure() }
        func save(_ pairing: RemotePairing) throws { throw Failure() }
        func delete() throws { throw Failure() }
    }
}
