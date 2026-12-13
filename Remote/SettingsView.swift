import RigClient
import SwiftUI

/// The paired Macs, adding one, and removing one. One Mac shows its details here, as before; several each open
/// their own screen.
struct SettingsView: View {
    @Environment(PairedMacs.self) private var macs
    @Environment(\.showPairing) private var showPairing
    @State private var path: [String] = []
    @State private var removing: RemoteSession?

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                if macs.macs.count == 1, let only = macs.macs.first {
                    MacDetails().environment(only)
                    Section { pairAnother }
                    Section {
                        Button("Unpair this phone", role: .destructive) { removing = only }
                    } footer: {
                        Text(
                            "This only forgets the Mac on this phone. To cut the phone off, unpair it in OpenRig on the Mac, under Settings › Phone."
                        )
                    }
                } else {
                    Section {
                        ForEach(macs.macs, id: \.slot) { session in
                            NavigationLink(value: session.slot) { MacRow().environment(session) }
                                .swipeActions {
                                    Button("Remove", role: .destructive) { removing = session }
                                }
                        }
                        pairAnother
                    } header: {
                        Text("Paired Macs")
                    } footer: {
                        Text(
                            "Swipe a Mac to remove it. Removing only forgets the Mac on this phone. To cut the phone off, unpair it on that Mac, under Settings › Phone."
                        )
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: String.self) { slot in
                if let session = macs.session(slot) { MacScreen().environment(session) }
            }
            .unpairConfirmation(
                removing, isPresented: removingBinding, macs.macs.count == 1 ? .unpair : .remove)
        }
        // A removed Mac's screen closes.
        .onChange(of: macs.macs.map(\.slot)) { path.removeAll { slot in !macs.macs.contains { $0.slot == slot } } }
    }

    var pairAnother: some View {
        Button("Pair Another Mac…") { showPairing(nil) }
    }

    var removingBinding: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }
}

/// A Mac in the list: its name, its address under it so two Macs of one name can be told apart, and its status.
private struct MacRow: View {
    @Environment(RemoteSession.self) private var model

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.macName)
                if let address = model.address {
                    Text(address).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            Spacer()
            StatusLabel().font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One Mac's details: today's Paired Mac section.
private struct MacDetails: View {
    @Environment(RemoteSession.self) private var model

    var body: some View {
        Section("Paired Mac") {
            LabeledContent(model.macName) { StatusLabel() }
            if let address = model.address {
                LabeledContent("Address") { Text(address).monospaced() }
            }
            if let answeringAs = model.answeringAs {
                LabeledContent("Answering as", value: answeringAs)
            }
            if let pairedAt = model.pairing?.pairedAt {
                LabeledContent("Paired", value: pairedAt.formatted(date: .abbreviated, time: .omitted))
            }
        }
    }
}

/// One of several Macs, with Pair Again and Remove. Pair Again is here because a Mac out of reach keeps its last
/// list on Needs you, which then has no card to offer it.
private struct MacScreen: View {
    @Environment(RemoteSession.self) private var model
    @Environment(\.showPairing) private var showPairing
    @State private var confirmingRemove = false

    var body: some View {
        Form {
            MacDetails()
            Section { Button("Pair Again…") { showPairing(model) } }
            Section {
                Button("Remove This Mac", role: .destructive) { confirmingRemove = true }
            } footer: {
                Text("This only forgets \(model.macName) on this phone. Your other Macs stay paired.")
            }
        }
        .navigationTitle(model.macName)
        .navigationBarTitleDisplayMode(.inline)
        .unpairConfirmation(model, isPresented: $confirmingRemove, .remove)
    }
}
