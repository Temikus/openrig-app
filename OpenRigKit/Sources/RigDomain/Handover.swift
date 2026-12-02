import Foundation

/// `rig seat handover <seat> --source rebuild --dry-run --json`: what a handover would do, before anything changes.
public struct HandoverPlan: Decodable, Sendable, Equatable {
    public struct Phase: Decodable, Sendable, Equatable, Identifiable {
        public struct Step: Decodable, Sendable, Equatable, Identifiable {
            public var id: String
            public var title: String
            public var description: String?
        }

        public var id: String
        public var title: String
        public var steps: [Step]
    }

    public struct Status: Decodable, Sendable, Equatable {
        public var sessionStatus: String?
        public var startupStatus: String?
        public var occupantLifecycle: String?
    }

    public var ok: Bool
    public var reason: String?
    public var currentOccupant: String?
    public var currentStatus: Status?
    public var phases: [Phase]
    /// Set when the plan refuses (`ok: false`).
    public var error: String?

    private enum CodingKeys: String, CodingKey {
        case ok, reason, currentOccupant, currentStatus, phases, error, message
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        reason = try? c.decode(String.self, forKey: .reason)
        currentOccupant = try? c.decode(String.self, forKey: .currentOccupant)
        currentStatus = try? c.decode(Status.self, forKey: .currentStatus)
        phases = (try? c.decode([Phase].self, forKey: .phases)) ?? []
        error = (try? c.decode(String.self, forKey: .error)) ?? (try? c.decode(String.self, forKey: .message))
    }

    /// Why Hand Over can't run now, or nil. The plan's own refusal first, then a seat that isn't running and ready.
    public var refusal: String? {
        if !ok { return error ?? "OpenRig refused the handover plan." }
        if let status = currentStatus?.sessionStatus, status != "running" {
            return "The seat isn't running (\(status))."
        }
        if let startup = currentStatus?.startupStatus, startup != "ready" {
            return "The seat hasn't finished starting (\(startup))."
        }
        return nil
    }
}

/// What a `rebuild` successor is primed from, in the daemon's order (`rebuild-priming-chain.js`, rig 0.7.22): the
/// seat's authored recap, its lineage lessons, then the latest restore packet. The dry-run plan doesn't list them,
/// so the sheet checks each and names a missing one as a gap, as the daemon records it.
public struct PrimingArtifact: Sendable, Equatable, Identifiable {
    public var path: String
    public var label: String
    public var present: Bool
    public var modified: Date?

    public var id: String { path }
}

public enum RebuildPriming {
    /// `<topology root>/rigs/<rig>/seats/<member folder>/{RECAP.md, LEARNED.md}`, plus the restore packet named by
    /// `<openrig home>/compaction/restore-pending/<session>.json` when there is one. `session` is the canonical
    /// `<member>@<rig>`.
    public static func chain(session: String, topologyRoot: URL, openRigHome: URL, fileManager: FileManager = .default)
        -> [PrimingArtifact]
    {
        guard let at = session.firstIndex(of: "@") else { return [] }
        let member = String(session[..<at])
        let rig = String(session[session.index(after: at)...])
        guard !member.isEmpty, !rig.isEmpty, !member.contains("/"), !rig.contains("/") else { return [] }
        let seat = topologyRoot.appending(path: "rigs").appending(path: rig).appending(path: "seats")
            .appending(path: member)
        func artifact(_ url: URL, _ label: String) -> PrimingArtifact {
            let attributes = try? fileManager.attributesOfItem(atPath: url.path)
            return PrimingArtifact(
                path: url.path(percentEncoded: false), label: label, present: attributes != nil,
                modified: attributes?[.modificationDate] as? Date)
        }
        var chain = [
            artifact(seat.appending(path: "RECAP.md"), "Authored recap"),
            artifact(seat.appending(path: "LEARNED.md"), "Lineage lessons"),
        ]
        let key = session.replacing(/[^a-zA-Z0-9_.@-]/, with: "_")
        let marker = openRigHome.appending(path: "compaction/restore-pending/\(key).json")
        struct Marker: Decodable { var outputDir: String? }
        if let data = try? Data(contentsOf: marker) {
            let dir = (try? JSONDecoder().decode(Marker.self, from: data))?.outputDir?
                .trimmingCharacters(in: .whitespaces)
            if let dir, !dir.isEmpty {
                chain.append(artifact(URL(filePath: dir), "Latest restore packet"))
            } else {
                // The daemon lists such a marker itself, as INVALID: its packet address can't be used.
                var invalid = artifact(marker, "Restore-packet marker INVALID: no usable packet address")
                invalid.present = false
                chain.append(invalid)
            }
        }
        return chain
    }
}

/// The queue row asking a seat to write its handover packet before it is replaced.
public enum HandoverAsk {
    public static func summary(seat: String) -> String { "Write your handover packet: \(seat) is being handed over" }

    public static func body(seat: String, reason: String) -> String {
        """
        # Prepare to hand over this seat

        The person is handing \(seat) to a fresh successor from OpenRig.app (reason: \(reason)). The successor is \
        rebuilt from your seat's durable files, so write them now, while you can:

        1. Follow the `retiring-and-inheriting-a-seat` skill: author your handover packet (what you're doing, \
        what's decided and why, your standing duties, what only you know).
        2. Write the seat's recap: `rig context recap-write --file <your draft>`. The successor reads it first.
        3. Close this row as done (closure reason no-follow-on), naming what you wrote in the resolution.

        Don't start new work. If you can't write the packet, close this row with the reason instead; the person \
        can still hand over without it.
        """
    }

    /// Where the wait stands. `written` compares the recap's time with when the ask was sent.
    public enum State: Sendable, Equatable {
        case waiting
        case written
        case closedWithoutPacket(resolution: String?)
        case withdrawn
    }

    /// A row no longer worked on: done, handed off, or any state that isn't open.
    public static func isClosed(_ state: String) -> Bool { !["pending", "in-progress", "blocked"].contains(state) }

    /// The state for a row in `state` (nil while it can't be read), with the recap last modified at `recap`.
    public static func state(rowState: String?, resolution: String?, recap: Date?, askedAt: Date) -> State {
        guard let rowState, isClosed(rowState) else { return .waiting }
        if let recap, recap >= askedAt { return .written }
        return .closedWithoutPacket(resolution: resolution)
    }
}

/// What a failed handover left the seat in, from `rig seat status <seat> --json`, so the person knows whether the old
/// occupant is still there, gone, or replaced by a successor OpenRig launched but didn't adopt.
public struct HandoverFailure: Sendable, Equatable {
    public var message: String
    /// `rig seat handover <seat> --recover --reason …`, when OpenRig says a launched successor can be adopted.
    public var recover: String?

    /// `status` is the seat status report's fields (`session_status`, `startup_status`, `occupant_lifecycle`);
    /// `error` is OpenRig's failure text. Seen live (rig 0.7.22): after `start_agent` failed, the seat read
    /// running / attention_required / unknown, with the old conversation ended and a plain shell in its pane.
    public static func describe(
        seat: String, reason: String, error: String?, sessionStatus: String?, startupStatus: String?,
        occupantLifecycle: String?
    ) -> HandoverFailure {
        let said = error.map { "OpenRig: \($0)" } ?? "OpenRig gave no reason."
        if error?.contains("--recover") == true {
            return HandoverFailure(
                message: "A successor was launched but not adopted. \(said)",
                recover: "rig seat handover \(shellQuote(seat)) --recover --reason \(shellQuote(reason))")
        }
        switch (sessionStatus, startupStatus, occupantLifecycle) {
        case ("running"?, "ready"?, "active"?):
            return HandoverFailure(
                message: "Nothing changed: the current occupant is still running. \(said)", recover: nil)
        case ("running"?, _, _):
            return HandoverFailure(
                // A pane that returned to the shell is replaced without --stop, and an executing launch needs a reason
                // (`rig seat launch --help`, rig 0.7.22; review of 269a0f4).
                message: "The old conversation has ended and no successor started: the seat's pane holds a shell, "
                    + "not an agent. Start the seat again (rig seat launch \(shellQuote(seat)) --fresh --reason "
                    + "\(shellQuote(reason))); its recap is kept. " + said,
                recover: nil)
        default:
            return HandoverFailure(
                message: "The seat isn't running (\(sessionStatus ?? "no session")). \(said)", recover: nil)
        }
    }
}

/// Quotes `s` for a shell the way RigCLI's `shellQuote` does, so a pasted command survives a reason with a quote.
fileprivate func shellQuote(_ s: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@%+=:,./-_"))
    if !s.isEmpty && s.unicodeScalars.allSatisfy(safe.contains) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// A handover's result: who sits in the seat now and how continuity went. Read back from `rig seat status <seat>
/// --json` after the command succeeds (`fromStatus`): its handover fields are what OpenRig recorded.
public struct HandoverOutcome: Decodable, Sendable, Equatable {
    public var ok: Bool
    public var newOccupant: String?
    public var continuityOutcome: String?
    public var error: String?
    /// `handover_result` (`complete`) and `handover_at`, from the seat's status.
    public var result: String?
    public var at: String?

    /// The seat's status after a handover (rig 0.7.22): `handover_result`, `continuity_outcome`, `current_occupant`,
    /// `handover_at`. `ok` is whether OpenRig recorded the handover as complete.
    public static func fromStatus(_ data: Data) -> HandoverOutcome? {
        struct Status: Decodable {
            var currentOccupant: String?
            var continuityOutcome: String?
            var handoverResult: String?
            var handoverAt: String?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let status = try? decoder.decode(Status.self, from: data), status.handoverResult != nil else {
            return nil
        }
        var outcome = HandoverOutcome(
            ok: status.handoverResult == "complete", newOccupant: status.currentOccupant,
            continuityOutcome: status.continuityOutcome)
        outcome.result = status.handoverResult
        outcome.at = status.handoverAt
        return outcome
    }

    public init(ok: Bool, newOccupant: String? = nil, continuityOutcome: String? = nil, error: String? = nil) {
        self.ok = ok
        self.newOccupant = newOccupant
        self.continuityOutcome = continuityOutcome
        self.error = error
    }

    /// The command succeeded but its JSON couldn't be read: say so rather than guess.
    public static let unread = HandoverOutcome(ok: true, error: "OpenRig's reply couldn't be read.")

    private enum CodingKeys: String, CodingKey {
        case ok, newOccupant, successor, continuityOutcome, error, message
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        newOccupant =
            (try? c.decode(String.self, forKey: .newOccupant)) ?? (try? c.decode(String.self, forKey: .successor))
        continuityOutcome = try? c.decode(String.self, forKey: .continuityOutcome)
        error = (try? c.decode(String.self, forKey: .error)) ?? (try? c.decode(String.self, forKey: .message))
    }
}
