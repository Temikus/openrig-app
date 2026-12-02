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
        if let data = try? Data(contentsOf: marker),
            let dir = (try? JSONDecoder().decode(Marker.self, from: data))?.outputDir, !dir.isEmpty
        {
            chain.append(artifact(URL(filePath: dir), "Latest restore packet"))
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

/// `rig seat handover … --json` once it has run: who sits in the seat now and how continuity went.
public struct HandoverOutcome: Decodable, Sendable, Equatable {
    public var ok: Bool
    public var newOccupant: String?
    public var continuityOutcome: String?
    public var error: String?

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
