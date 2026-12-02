import RigDomain
import SwiftUI

/// Hand Over Seat: reason, the packet ask, OpenRig's plan, then Hand Over.
struct HandoverSheet: View {
    @Bindable var model: HandoverStore
    @Environment(\.dismiss) private var dismiss
    @Environment(ActionStore.self) private var actions

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Hand over \(model.seatName)").font(.title2.bold())
                    Text(
                        "A fresh successor takes the seat, rebuilt from its durable files: its recap, its lessons and "
                            + "its latest restore packet. The current conversation ends; its transcript stays on disk."
                    )
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if case .done(let outcome) = model.phase { done(outcome) } else { steps }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 620, height: 560)
        .task { await model.loadPlan() }
        .onDisappear { model.withdraw() }
    }

    @ViewBuilder private var steps: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Reason").font(.caption).foregroundStyle(.secondary)
            TextField("Reason", text: $model.reason)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Reason")
                .disabled(model.phase == .asking || model.phase == .handingOver)
        }
        Toggle("Ask \(model.seatName) to write its handover packet first", isOn: $model.askFirst)
            .disabled(model.phase != .ready || model.ask != nil)
        askStatus
        plan
    }

    @ViewBuilder private var askStatus: some View {
        if model.phase == .asking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for \(model.seatName) to write its packet…").foregroundStyle(.secondary)
                Button("Cancel Ask") { model.withdraw() }
            }
        } else if let ask = model.ask {
            switch ask {
            case .written:
                Label(
                    "\(model.seatName) wrote its packet. The plan below is refreshed.", systemImage: "checkmark.circle"
                )
                .foregroundStyle(.green)
            case .closedWithoutPacket(let resolution):
                Label(
                    "\(model.seatName) closed the ask without writing a recap"
                        + (resolution.map { ": \($0)" } ?? "."),
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(.orange)
            case .withdrawn:
                Text("The packet ask was withdrawn.").foregroundStyle(.secondary)
            case .waiting:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var plan: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The plan").font(.headline)
            if let plan = model.plan, plan.ok {
                ForEach(plan.phases) { phase in
                    Text(phase.title).font(.subheadline.weight(.semibold))
                    ForEach(phase.steps) { step in
                        VStack(alignment: .leading, spacing: 1) {
                            Text("• " + step.title)
                            if let description = step.description {
                                Text(description).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                Text("Primed from").font(.subheadline.weight(.semibold))
                ForEach(model.priming) { artifact in
                    Label {
                        Text(artifact.label + (artifact.present ? "" : " (missing)"))
                            .foregroundStyle(artifact.present ? .primary : .secondary)
                    } icon: {
                        Image(systemName: artifact.present ? "doc.text" : "questionmark.circle")
                    }
                    .help(artifact.path)
                    .accessibilityLabel("\(artifact.label), \(artifact.present ? "present" : "missing")")
                }
            } else if case .failed(let message) = model.phase {
                Text(message).foregroundStyle(.red)
            } else if let refusal = model.plan?.refusal {
                Text(refusal).foregroundStyle(.red)
            } else {
                ProgressView("Asking OpenRig for the plan…")
            }
        }
    }

    private func done(_ outcome: HandoverOutcome) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Handed over", systemImage: "checkmark.circle").font(.headline).foregroundStyle(.green)
            if let occupant = outcome.newOccupant { Text("New occupant: \(occupant)") }
            if let continuity = outcome.continuityOutcome { Text("Continuity: \(continuity)") }
            if let note = outcome.error { Text(note).foregroundStyle(.secondary) }
            Text("Its compaction count starts again: it's a new conversation.").font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if case .failed(let message)? = actions.status[HandoverStore.actionKey] {
                Text(message).foregroundStyle(.red).lineLimit(2).textSelection(.enabled)
            } else if model.phase == .ready, let blocker = model.blocker {
                Text(blocker).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if case .done = model.phase {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if model.askFirst && model.ask == nil {
                    Button("Ask for Packet") { Task { await model.askForPacket() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.phase != .ready || model.blocker != nil)
                } else {
                    Button("Hand Over") { Task { await model.handOver() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.phase != .ready || model.blocker != nil)
                }
            }
        }
    }
}
