import RigModel

/// A start, stop, archive or delete the app runs on a whole rig.
public enum RigOp: Equatable, Sendable {
    case starting, stopping, archiving, deleting

    /// As in "Couldn't start kernel".
    public var verb: String {
        switch self {
        case .starting: "start"
        case .stopping: "stop"
        case .archiving: "archive"
        case .deleting: "delete"
        }
    }
}

/// What a confirmed archive or delete does, once the rig list has been read again.
public enum RemovalCheck: Equatable, Sendable {
    /// Go ahead, on the rig as just read: its name may have changed since the confirmation.
    case proceed(RigSummary)
    /// The read failed, so whether the rig runs is unknown.
    case unreadable
    /// It started since the confirmation. `rig down --delete` would stop its seats first.
    case running(RigSummary)
    /// Not in the list, or archived since: the sidebar no longer shows it either.
    case gone
    case daemonDown
}

/// `fresh` is the new read of the rig list, nil when it failed.
public func removalCheck(of asked: RigSummary.ID, fresh: [RigSummary]?, daemonUp: Bool) -> RemovalCheck {
    guard let fresh else { return .unreadable }
    guard let rig = fresh.first(where: { $0.id == asked && !$0.isArchived }) else { return .gone }
    guard daemonUp else { return .daemonDown }
    return isStopped(rig) ? .proceed(rig) : .running(rig)
}

/// The last result of a rig op, as the app keeps it next to the rig.
public enum RigResult: Equatable, Sendable {
    case succeeded
    /// The op that failed or was refused; nil when the app didn't record which.
    case failed(RigOp?)
}

/// Rigs whose last result no longer describes them after a list refresh, so it should be cleared.
/// - A rig that left the list: otherwise an unarchived rig would come back showing "archived".
/// - A rig whose lifecycle changed on its own: a success line, or a refused archive or delete, was about the old
///   state. A failed start or stop stays until dismissed, so nobody misses it.
/// Rigs with an op in flight are skipped: that op writes their result.
public func outdatedResults(
    old: [RigSummary], new: [RigSummary], inFlight: Set<RigSummary.ID>, results: [RigSummary.ID: RigResult]
) -> Set<RigSummary.ID> {
    var outdated: Set<RigSummary.ID> = []
    for (id, result) in results where !inFlight.contains(id) {
        guard let now = new.first(where: { $0.id == id }) else {
            outdated.insert(id)
            continue
        }
        guard let before = old.first(where: { $0.id == id }), before.lifecycle != now.lifecycle else { continue }
        switch result {
        case .succeeded, .failed(.archiving?), .failed(.deleting?): outdated.insert(id)
        case .failed: break
        }
    }
    return outdated
}
