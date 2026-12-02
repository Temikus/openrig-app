import Foundation
import Observation
import RigClient
import RigDomain
import RigModel

/// Hand Over Seat: optionally ask the seat to write its handover packet, show OpenRig's plan, then hand the seat to a
/// fresh successor rebuilt from its durable files (`rig seat handover --source rebuild`).
@MainActor @Observable
final class HandoverStore: Identifiable {
    enum Phase: Equatable {
        case planning
        case ready
        case asking
        case handingOver
        case done(HandoverOutcome)
        case failed(String)
    }

    static let actionKey = "handover"

    let session: String
    let seatName: String
    var reason = "context-wall"
    var askFirst = true
    private(set) var phase = Phase.planning
    private(set) var plan: HandoverPlan?
    private(set) var priming: [PrimingArtifact] = []
    /// The packet ask's outcome, once it has one.
    private(set) var ask: HandoverAsk.State?
    private var askRow: String?
    private var askedAt = Date.distantPast
    private var waiting: Task<Void, Never>?

    private let rig: RigStore
    private let actions: ActionStore
    private let openRigHome: URL
    private var topologyRoot: URL?

    nonisolated var id: String { session }

    init(session: String, seatName: String, rig: RigStore, actions: ActionStore, openRigHome: URL) {
        self.session = session
        self.seatName = seatName
        self.rig = rig
        self.actions = actions
        self.openRigHome = openRigHome
        actions.clear(Self.actionKey)
    }

    /// Why Hand Over can't run now: OpenRig's refusal, or a seat that is mid-turn or at a prompt.
    var blocker: String? {
        if let refusal = plan?.refusal { return refusal }
        guard let seat = rig.seat(session: session) else { return "The seat isn't in this rig any more." }
        if rig.prompts.contains(where: { $0.seatID == seat.id }) {
            return "\(seatName) is at a permission prompt. Answer it first."
        }
        if seat.activity?.state == .running { return "\(seatName) is mid-turn. Wait until it's idle." }
        return nil
    }

    // MARK: Plan

    /// The dry run, and the files a rebuild would prime from. Changes nothing.
    func loadPlan() async {
        guard let cli = actions.cli else {
            phase = .failed("rig not found. Pick it in Settings › Connection.")
            return
        }
        if topologyRoot == nil,
            let out = try? await cli.run(arguments: ["config", "get", "topology.root"]), out.succeeded,
            !out.stdout.isEmpty
        {
            topologyRoot = URL(filePath: out.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let action = RigAction.handOverSeat(session: session, reason: trimmedReason, dryRun: true)
        guard let out = try? await cli.run(arguments: action.arguments),
            let plan = try? JSONDecoder().decode(HandoverPlan.self, from: Data(out.stdout.utf8))
        else {
            phase = .failed("rig seat handover --dry-run didn't answer.")
            return
        }
        self.plan = plan
        priming = RebuildPriming.chain(
            session: session, topologyRoot: topologyRoot ?? openRigHome.appending(path: "topology"),
            openRigHome: openRigHome)
        if phase == .planning { phase = .ready }
    }

    private var trimmedReason: String {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "context-wall" : text
    }

    // MARK: The packet ask

    /// Sends the seat a queue row asking for its handover packet, then waits for it to close.
    func askForPacket() async {
        guard phase == .ready else { return }
        phase = .asking
        ask = nil
        askedAt = .now
        guard
            let created = await actions.result(
                of: .create(
                    destination: session, summary: HandoverAsk.summary(seat: session),
                    body: HandoverAsk.body(seat: session, reason: trimmedReason), priority: .routine),
                key: Self.actionKey, success: "Asked \(seatName) for its handover packet")
        else {
            phase = .ready
            return
        }
        struct Created: Decodable { var qitemId: String }
        guard let row = (try? JSONDecoder().decode(Created.self, from: Data(created.stdout.utf8)))?.qitemId else {
            phase = .failed("The ask was sent, but rig queue create didn't return its id. Check \(session)'s queue.")
            return
        }
        askRow = row
        waiting = Task { await self.wait(for: row) }
    }

    private func wait(for row: String) async {
        while !Task.isCancelled {
            if let cli = actions.cli, let out = try? await cli.run(arguments: ["queue", "show", row, "--json"]) {
                struct Row: Decodable {
                    var state: String
                    var resolution: String?
                }
                let read = try? JSONDecoder().decode(Row.self, from: Data(out.stdout.utf8))
                let recap = priming.first?.path
                let modified = recap.flatMap {
                    (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
                }
                let state = HandoverAsk.state(
                    rowState: read?.state, resolution: read?.resolution, recap: modified, askedAt: askedAt)
                if state != .waiting {
                    askRow = nil
                    ask = state
                    phase = .ready
                    await loadPlan()
                    return
                }
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// Withdraws an open ask (Cancel, or the sheet going away), so it doesn't sit in the seat's queue.
    func withdraw() {
        waiting?.cancel()
        waiting = nil
        guard let row = askRow else { return }
        askRow = nil
        ask = .withdrawn
        if phase == .asking { phase = .ready }
        let actions = actions
        Task {
            await actions.perform(
                .close(id: row, reason: .canceled, target: nil, resolution: "The person withdrew the handover."),
                key: Self.actionKey, success: "Withdrew the packet ask")
        }
    }

    // MARK: Hand over

    func handOver() async {
        guard blocker == nil, phase == .ready else { return }
        phase = .handingOver
        guard
            let out = await actions.result(
                of: .handOverSeat(session: session, reason: trimmedReason, dryRun: false), key: Self.actionKey,
                success: "Handed \(seatName) over")
        else {
            phase = .failed("The handover didn't complete. The command's error is below.")
            return
        }
        let outcome =
            (try? JSONDecoder().decode(HandoverOutcome.self, from: Data(out.stdout.utf8)))
            ?? HandoverOutcome.unread
        phase = outcome.ok ? .done(outcome) : .failed(outcome.error ?? "OpenRig refused the handover.")
        await rig.refresh()
    }
}
