import RigDomain
import RigModel
import SwiftUI

struct SeatInspector: View {
    let seat: Seat
    let graph: RigGraph
    @Environment(SelectionStore.self) private var selection
    @State private var tab: Tab = .queue
    @Environment(RigStore.self) private var rig
    @Environment(AppStore.self) private var app

    enum Tab: String, CaseIterable, Identifiable {
        case queue = "Queue", overview = "Overview", spec = "Spec"
        var id: Self { self }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    StatusDot(phase: SeatPhase(seat))
                    Text(seat.displayName).font(.title2.weight(.semibold))
                    if let tally = rig.compactions[seat.id]?.tally {
                        CompactionMark(
                            tally: tally, contextUsed: seat.contextUsedPercent, rule: app.settings.compactionRule)
                    }
                }
                Text([seat.sessionName, seat.model.map(shortModelName)].compactMap(\.self).joined(separator: " · "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Picker("Section", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView {
                switch tab {
                case .queue: queue
                case .overview: overview
                case .spec: spec
                }
            }
            Divider()
            MessageComposer(seat: seat)
        }
        .padding(16)
    }

    @ViewBuilder private var queue: some View {
        let q = seat.sessionName.map { seatQueue(for: $0, in: rig.items, me: rig.me) }
        VStack(alignment: .leading, spacing: 12) {
            if case .down(let presence) = SeatPhase(seat) {
                DownSeatNotice(seat: seat, presence: presence)
                    .padding(10)
                    .background(
                        presence.needsYou && !app.selectedRigStopped ? Color.attention.opacity(0.08) : .clear,
                        in: .rect(cornerRadius: 10))
            }
            if let prompt = rig.prompts.first(where: { $0.seatID == seat.id }) {
                // A prompt means its seat is running, even if the rig list still says stopped.
                needsYouHeading(rigStopped: false)
                NeedsYouRow(entry: .prompt(prompt, linked: prompt.linkedQItem(in: rig.items)))
            }
            if let q, !(q.needsYou.isEmpty && q.owned.isEmpty && q.delegated.isEmpty) {
                if !q.needsYou.isEmpty {
                    needsYouHeading(rigStopped: app.selectedRigStopped)
                    cards(q.needsYou)
                }
                group("Owned", q.owned)
                group("Delegated", q.delegated)
            } else {
                Text("No active work.").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func group(_ title: String, _ items: [QItem]) -> some View {
        if !items.isEmpty {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            cards(items)
        }
    }

    private func cards(_ items: [QItem]) -> some View {
        ForEach(items) { QItemCard(item: $0, now: .now) }
    }

    private func needsYouHeading(rigStopped: Bool) -> some View {
        Text(rigStopped ? "Needs you · rig stopped" : "Needs you")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(rigStopped ? Color.secondary : .attention)
    }

    /// Both counts, whichever the mark uses, or why there's no count; "—" until the first read.
    private func compactionsText(now: Date) -> String {
        let tally: CompactionTally
        switch rig.compactions[seat.id] {
        case .known(let known): tally = known
        case .unknown(let reason): return reason.words
        case nil: return "—"
        }
        return CompactionMark.overview(tally, now: now)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Once a minute, for the row's 24-hour count.
            TimelineView(.periodic(from: .now, by: 60)) { clock in
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    row("Activity", activityText)
                    row("Status", seat.status.rawValue)
                    row("Runtime", seat.runtime ?? "—")
                    row("Context used", seat.contextUsedPercent.map { "\($0)%" } ?? "—")
                    row("Compactions", compactionsText(now: clock.date))
                    row(
                        "Work",
                        "\(seat.work.inProgress) in progress · \(seat.work.pending) pending · \(seat.work.blocked) blocked"
                    )
                    row("tmux", [seat.sessionName, seat.tmuxPane].compactMap(\.self).joined(separator: " "))
                    if let held = seat.heldReason { row("Held", held) }
                }
                .font(.callout)
            }

            if !seat.currentQItems.isEmpty {
                Text("In progress").font(.headline)
                ForEach(seat.currentQItems) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(shortQItemID(item.id)).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .help(item.id)
                        Text(item.bodyExcerpt).font(.callout)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var activityText: String {
        let phase = SeatPhase(seat)
        var text = phase.label
        if let reason = seat.activity?.reason { text += " (\(plainReason(reason)))" }
        if let age = compactAge(since: seat.activity?.since, now: .now) { text += " · \(age)" }
        return text
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }

    private var spec: some View {
        VStack(alignment: .leading, spacing: 14) {
            relation(
                "Delegates to", graph.edges.filter { $0.source == seat.id && $0.kind == .delegatesTo }.map(\.target))
            relation(
                "Takes work from", graph.edges.filter { $0.target == seat.id && $0.kind == .delegatesTo }.map(\.source))
            relation("Observes", graph.edges.filter { $0.source == seat.id && $0.kind == .canObserve }.map(\.target))
            relation("Observed by", graph.edges.filter { $0.target == seat.id && $0.kind == .canObserve }.map(\.source))
            let other = graph.edges.filter {
                ($0.source == seat.id || $0.target == seat.id) && $0.kind != .delegatesTo && $0.kind != .canObserve
            }
            ForEach(other) { edge in
                let peer = edge.source == seat.id ? edge.target : edge.source
                relation(edge.kind.rawValue.replacingOccurrences(of: "_", with: " "), [peer])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func relation(_ title: String, _ seatIDs: [Seat.ID]) -> some View {
        if !seatIDs.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                ForEach(seatIDs, id: \.self) { id in
                    let peer = graph.seats.first { $0.id == id }
                    Button(peer?.displayName ?? id) { selection.seatID = id }
                        .buttonStyle(.link)
                        .font(.callout.monospaced())
                }
            }
        }
    }
}
