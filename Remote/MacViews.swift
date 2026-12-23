import RigClient
import SwiftUI

/// A screen on a tab's stack, on one paired Mac. The pushed screen gets that Mac's session. `mac` nil is the first
/// Mac: launch hooks name no Mac.
struct MacRoute<Link: Hashable>: Hashable {
    var mac: String?
    var link: Link
}

extension PairedMacs {
    func session(_ slot: String?) -> RemoteSession? {
        slot.map { slot in macs.first { $0.slot == slot } } ?? macs.first
    }

    var statuses: [RemoteStatus?] { macs.map(\.status) }

    /// Drops screens whose Mac is gone or unpaired this phone: they can't act any more. A Mac still connecting
    /// (status nil, e.g. after a new code) keeps them.
    func keepOpen<Link>(_ path: inout [MacRoute<Link>]) {
        path.removeAll { route in session(route.mac).map { $0.status?.closesOpenScreens == true } ?? true }
    }
}

extension EnvironmentValues {
    /// Opens the pairing sheet: a new Mac (nil), or a new code for this Mac.
    @Entry var showPairing: (RemoteSession?) -> Void = { _ in }
}

/// What the pairing screens do with a scanned or pasted link: add a Mac, or replace one, then close the sheet.
struct PairTarget {
    var replacing: RemoteSession?
    var done: () -> Void = {}
}

extension EnvironmentValues {
    @Entry var pairTarget = PairTarget()
}

extension PairedMacs {
    func pair(link: String, _ target: PairTarget) {
        if let replacing = target.replacing { pair(link: link, replacing: replacing) } else { pair(link: link) }
        if pairingError == nil { target.done() }
    }
}

/// The line under a tab's title. One Mac: its status dot and name, as before. Several: how many, and which need a
/// look. VoiceOver hears the status in words.
struct MacLine: View {
    @Environment(PairedMacs.self) private var macs

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(colour)
            Text(words)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    var troubled: [RemoteSession] { macs.macs.filter { $0.status != nil && !$0.status!.isConnected } }

    var colour: Color {
        if macs.macs.count == 1 { return StatusLabel.colour(for: macs.macs.first?.status) }
        if !troubled.isEmpty { return .statusBad }
        return macs.macs.allSatisfy { $0.status != nil } ? .statusGood : .secondary
    }

    var words: String {
        guard macs.macs.count > 1 else { return macs.macs.first?.macName ?? "" }
        let count = "\(macs.macs.count) Macs"
        switch troubled.count {
        case 0: return count
        case 1: return "\(count) · \(troubled[0].macName) \(StatusLabel.phrase(for: troubled[0].status))"
        default: return "\(count) · \(troubled.count) need a look"
        }
    }

    var spoken: String {
        guard macs.macs.count > 1 else {
            let only = macs.macs.first
            return "\(only?.macName ?? ""), \(StatusLabel.words(for: only?.status))"
        }
        return macs.macs.map { "\($0.macName), \(StatusLabel.words(for: $0.status))" }.joined(separator: "; ")
    }
}

/// A Mac's section header when several are paired: its dot, its name, and its status in words.
struct MacHeader: View {
    @Environment(RemoteSession.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.fill").font(.system(size: 7))
                .foregroundStyle(StatusLabel.colour(for: model.status))
            // Explicit: a section header turns `.primary` grey, like the groups' small headers under it.
            Text(model.macName).font(.headline).foregroundStyle(Color(uiColor: .label))
            Spacer()
            Text(StatusLabel.words(for: model.status)).font(.footnote).foregroundStyle(.secondary)
        }
        .textCase(nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.macName), \(StatusLabel.words(for: model.status))")
        .accessibilityAddTraits(.isHeader)
    }
}

/// When several Macs are paired, a Mac that can't show its list says why in its own section, with what to do. The
/// other Macs keep working. The full-screen states are for one Mac.
struct MacStateCard: View {
    @Environment(RemoteSession.self) private var model
    @State private var confirmingRemove = false

    var body: some View {
        switch model.status {
        case nil, .connected:
            ProgressView("Connecting to \(model.macName)…").frame(maxWidth: .infinity, alignment: .leading)
        case .unreachable:
            card(
                "Can't reach \(model.macName)",
                "Check that it's awake with OpenRig open, that “Let paired phones connect” is on in its Settings › Phone, and that this phone is on the same Wi-Fi."
            ) {
                Button("Try again") { Task { await model.refresh() } }.disabled(model.checking)
                PairAgainButton()
            }
        case .unpaired:
            card(
                "This phone was unpaired",
                "\(model.macName) no longer accepts this phone. Pair again from OpenRig on that Mac."
                    + (model.unconfirmedPromptSeat.map {
                        "\n\nAn answer you sent just before may have gone through. Look at \($0) on the Mac."
                    } ?? "")
            ) {
                PairAgainButton().buttonStyle(.borderedProminent)
                Button("Remove", role: .destructive) { confirmingRemove = true }
            }
        case .unsupportedDaemon:
            card(
                "Can't talk to \(model.macName)",
                "Something answered at \(model.address ?? "that address"), but not an OpenRig this app can use. Update OpenRig on the Mac, then pair again."
            ) {
                Button("Try again") { Task { await model.refresh() } }.disabled(model.checking)
                PairAgainButton()
            }
        case .noSafeAddress:
            card(
                "This pairing has no encrypted link",
                "\(model.macName) made this code in a build this phone can't reach safely. Pair again with a new code from that Mac."
            ) {
                PairAgainButton().buttonStyle(.borderedProminent)
                Button("Remove", role: .destructive) { confirmingRemove = true }
            }
        case .localNetworkDenied:
            // NeedsYouView shows one full screen for this: it stops every Mac.
            Text(StatusLabel.words(for: model.status))
        }
    }

    func card(_ title: String, _ description: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(description).font(.subheadline)
            HStack(spacing: 8) { actions() }.buttonStyle(.bordered).padding(.top, 4)
        }
        .padding(.vertical, 4)
        .unpairConfirmation(model, isPresented: $confirmingRemove, .remove)
    }
}

extension RemoteStatus {
    var isConnected: Bool { if case .connected = self { true } else { false } }
}

/// Opens the pairing sheet for this Mac. A new code drops its unsent answers, so with some waiting it asks first.
struct PairAgainButton: View {
    @Environment(RemoteSession.self) private var model
    @Environment(\.showPairing) private var showPairing
    @State private var confirming = false

    var body: some View {
        Button("Pair Again…") { if model.unsentAnswers > 0 { confirming = true } else { showPairing(model) } }
            .unpairConfirmation(model, isPresented: $confirming, .pairAgain) { showPairing(model) }
    }
}

/// The pairing flow in a sheet, from Settings or a Mac's Pair Again: the same explainer and scanner as first launch.
struct PairingSheet: View {
    var replacing: RemoteSession?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PairingFlow(title: replacing.map { "New code for \($0.macName)" } ?? "Pair another Mac")
            .environment(\.pairTarget, PairTarget(replacing: replacing, done: { dismiss() }))
    }
}
