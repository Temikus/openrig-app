import RigDomain
import SwiftUI

/// Hand Over Seat: reason, the packet ask, OpenRig's plan, then Hand Over.
struct HandoverSheet: View {
    @Bindable var model: HandoverStore
    @Environment(\.dismiss) private var dismiss
    @Environment(ActionStore.self) private var actions
    @State private var confirming = false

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
                    switch model.phase {
                    case .done(let outcome): done(outcome)
                    case .handoverFailed(let failure): failed(failure)
                    default: steps
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 620, height: 560)
        .confirmationDialog("Hand over \(model.seatName)?", isPresented: $confirming) {
            Button("Hand Over", role: .destructive) { Task { await model.handOver() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "\(model.seatName)'s current conversation ends. A successor starts from its files: its recap, its "
                    + "lessons and its latest restore packet.")
        }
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

    private func failed(_ failure: HandoverFailure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("The handover didn't complete", systemImage: "exclamationmark.triangle").font(.headline)
                .foregroundStyle(.orange)
            Text(failure.message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let recover = failure.recover {
                Text("To adopt the successor it launched:").font(.caption).foregroundStyle(.secondary)
                Text(recover).font(.callout.monospaced()).textSelection(.enabled)
            }
        }
    }

    private func done(_ outcome: HandoverOutcome) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Handed over", systemImage: "checkmark.circle").font(.headline).foregroundStyle(.green)
            if let occupant = outcome.newOccupant { Text("New occupant: \(occupant)") }
            if let continuity = outcome.continuityOutcome { Text("Continuity: \(continuity)") }
            if let result = outcome.result {
                Text("OpenRig recorded: \(result)" + (outcome.at.map { ", at \($0)" } ?? ""))
            }
            if let note = outcome.error { Text(note).foregroundStyle(.secondary) }
            Text("Its compaction count starts again: it's a new conversation.").font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if case .handoverFailed = model.phase {
                EmptyView()
            } else if case .failed(let message)? = actions.status[HandoverStore.actionKey] {
                Text(message).foregroundStyle(.red).lineLimit(2).textSelection(.enabled)
            } else if model.phase == .ready, let blocker = model.blocker {
                Text(blocker).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if case .done = model.phase {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else if case .handoverFailed = model.phase {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if model.askFirst && model.ask == nil {
                    Button("Ask for Packet") { Task { await model.askForPacket() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.phase != .ready || model.blocker != nil)
                } else {
                    // No Return shortcut, and a confirm: it ends the current conversation for good (review of 844c64d).
                    Button("Hand Over…") { confirming = true }
                        .disabled(model.phase != .ready || model.blocker != nil)
                }
            }
        }
    }
}
