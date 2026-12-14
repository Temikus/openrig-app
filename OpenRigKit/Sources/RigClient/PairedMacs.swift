import Foundation
import Observation
import RigModel

/// Every Mac the phone is paired with, one `RemoteSession` each, in the order they were paired. Adds a Mac, replaces
/// one that sends a new code, and removes one.
@Observable @MainActor
public final class PairedMacs {
    public private(set) var macs: [RemoteSession]
    /// Why the last link didn't pair, or why Remove failed.
    public var pairingError: String?
    /// A link opened from outside the app, waiting for the person's yes.
    public var pendingCode: PairingCode?

    private let vault: any PairingVault
    private let outbox: any AnswerOutbox
    private let makeSession: (String, any PairingStore) -> RemoteSession

    /// `session`: makes the session for a slot and its store. Slots that don't read back as a pairing are skipped.
    public init(
        vault: any PairingVault, outbox: any AnswerOutbox,
        session: @escaping (_ slot: String, _ store: any PairingStore) -> RemoteSession
    ) {
        self.vault = vault
        self.outbox = outbox
        makeSession = session
        let slots = try? vault.slots()
        macs = (slots ?? []).map { session($0, vault.store(slot: $0)) }.filter { $0.pairing != nil }
            .sorted { $0.pairing!.pairedAt < $1.pairing!.pairedAt }
        // Answers for a Mac no longer held, left by a remove the app didn't finish. Only when every slot read back:
        // an unreadable one still owns its answers.
        if let slots, macs.count == slots.count {
            try? outbox.removeAll(except: Set(macs.compactMap { $0.pairing?.code.credentialID }))
        }
    }

    public var isEmpty: Bool { macs.isEmpty }

    /// What every Mac's Needs you lists.
    public var needsCount: Int { macs.reduce(0) { $0 + ($1.needsYouList?.count ?? 0) } }

    /// The paired Mac a code comes from, which pairing it replaces. Matched on the Mac's id when both have one;
    /// otherwise (an older Mac, or a pairing made before the id) by name and first address. The port can change.
    public func replaced(by code: PairingCode) -> RemoteSession? {
        macs.first { session in
            guard let held = session.pairing?.code else { return false }
            if let id = code.macID, let heldID = held.macID { return heldID == id }
            return held.name != nil && held.name == code.name
                && RemoteEndpoint.all(in: held).first?.host == RemoteEndpoint.all(in: code).first?.host
        }
    }

    // MARK: Pairing

    /// A scan or paste inside the app: the person chose it, so it pairs at once.
    public func pair(link: String) {
        do {
            pair(try PairingCode(parsing: link))
        } catch {
            pairingError = RemoteSession.message(for: error)
        }
    }

    /// A link from another app or a web page. Anyone can send one, so it pairs only after the person confirms.
    public func receive(openedLink link: String) {
        do {
            pendingCode = try PairingCode(parsing: link)
        } catch {
            pairingError = RemoteSession.message(for: error)
        }
    }

    public func confirmPending() {
        if let pendingCode { pair(pendingCode) }
        pendingCode = nil
    }

    /// Replaces the pairing of the Mac the code comes from, or adds a Mac. A failed save changes nothing.
    public func pair(_ code: PairingCode) {
        if let session = replaced(by: code) { return pair(code, into: session) }
        let slot = "mac-\(UUID().uuidString)"
        pair(code, into: makeSession(slot, vault.store(slot: slot)))
    }

    /// Pair Again on one Mac: the code replaces that Mac's pairing, whichever Mac it names.
    public func pair(link: String, replacing session: RemoteSession) {
        do {
            pair(try PairingCode(parsing: link), into: session)
        } catch {
            pairingError = RemoteSession.message(for: error)
        }
    }

    private func pair(_ code: PairingCode, into session: RemoteSession) {
        session.pair(code)
        if let error = session.pairingError {
            pairingError = error
            session.pairingError = nil
            return
        }
        pairingError = nil
        if !macs.contains(where: { $0 === session }) { macs.append(session) }
    }

    /// Forgets one Mac on this phone, with its unconfirmed answers. The others stay paired.
    public func remove(_ session: RemoteSession) {
        session.unpair()
        if let error = session.pairingError {
            pairingError = error
            session.pairingError = nil
            return
        }
        macs.removeAll { $0 === session }
    }

    // MARK: Checking

    /// Keeps each Mac fresh on its own, so a sleeping Mac never holds up the others. Restart it when `macs` changes.
    public func keepFresh(every interval: Duration = .seconds(5)) async {
        let current = macs
        await withDiscardingTaskGroup { group in
            for session in current {
                group.addTask { await session.keepFresh(every: interval) }
            }
        }
    }

    public func refresh() async {
        let current = macs
        await withDiscardingTaskGroup { group in
            for session in current {
                group.addTask { await session.refresh() }
            }
        }
    }
}
