import RigClient
import RigModel
import SwiftUI

@main
struct OpenRigRemoteApp: App {
    @State private var macs = PairedMacs.live()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(macs)
                // A pairing link opened from the camera, Messages or a web page. It waits for a confirmation.
                .onOpenURL { macs.receive(openedLink: $0.absoluteString) }
                #if DEBUG
                    // Here, not in the model's init: SwiftUI may build an App's @State value more than once.
                    .task {
                        for link in DebugHooks.pairLinks { macs.pair(link: link) }
                        if let link = DebugHooks.openedLink { macs.receive(openedLink: link) }
                        DebugHooks.seedUnsent(for: macs.macs.first?.pairing?.code.credentialID)
                        DebugHooks.applyStates(to: macs.macs)
                    }
                    // A Mac paired later gets its state too.
                    .onChange(of: macs.macs.map(\.slot)) { DebugHooks.applyStates(to: macs.macs) }
                #endif
                // While the app is open: every five seconds, and on each event from each Mac. Cancelled in the
                // background, and restarted when a Mac is added or removed.
                .task(id: [scenePhase == .active ? "active" : ""] + macs.macs.map(\.slot)) {
                    if scenePhase == .active { await macs.keepFresh() }
                }
        }
    }
}

enum RemoteTab: Hashable {
    case needs, rigs, settings

    static var launch: RemoteTab {
        #if DEBUG
            switch DebugHooks.screen {
            case "settings": return .settings
            case "rigs": return .rigs
            default: break
            }
        #endif
        return .needs
    }
}

struct RootView: View {
    @Environment(PairedMacs.self) private var macs
    /// `OPENRIG_DEBUG_SCREEN`'s tab is set here, not in onAppear: a tab switched there kept its tab bar on a pushed
    /// screen that hides it.
    @State private var tab = RemoteTab.launch
    @State private var pairing: PairingRequest?

    /// The pairing sheet: a new Mac, or a new code for one.
    struct PairingRequest: Identifiable {
        let id = UUID()
        var replacing: RemoteSession?
    }

    var body: some View {
        content
            // An alert, not a confirmation dialog: iOS 26 draws a dialog without its Cancel button, which would leave
            // accepting a stranger's link as the only visible choice.
            .alert(
                "Pair with \(macs.pendingCode?.name ?? "this Mac")?", isPresented: pendingBinding,
                presenting: macs.pendingCode
            ) { _ in
                Button("Cancel", role: .cancel) {}
                Button("Pair") { macs.confirmPending() }
            } message: { code in
                Text(pendingMessage(code))
            }
            .alert("OpenRig", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(macs.pairingError ?? "")
            }
            .sheet(item: $pairing) { PairingSheet(replacing: $0.replacing) }
            .environment(\.showPairing) { pairing = PairingRequest(replacing: $0) }
    }

    var pendingBinding: Binding<Bool> {
        Binding(get: { macs.pendingCode != nil }, set: { if !$0 { macs.pendingCode = nil } })
    }

    /// The pairing flow shows its own errors. Once paired, an opened link's error or a failed Remove needs an alert.
    var errorBinding: Binding<Bool> {
        Binding(
            get: { !macs.isEmpty && pairing == nil && macs.pairingError != nil },
            set: { if !$0 { macs.pairingError = nil } })
    }

    func pendingMessage(_ code: PairingCode) -> String {
        let address = RemoteEndpoint.all(in: code).first?.description ?? ""
        let replaces =
            if let old = macs.replaced(by: code) {
                " This replaces the pairing with \(old.macName)."
            } else if !macs.isEmpty {
                " This adds a Mac; the ones paired now stay."
            } else {
                ""
            }
        // The warning first: at large text sizes the alert cuts the end of its message.
        return
            "Pair only if this link came from your own Mac.\(replaces) It asks this phone to answer as \(code.actor) through \(address)."
    }

    @ViewBuilder var content: some View {
        if macs.isEmpty {
            PairingFlow()
        } else {
            TabView(selection: $tab) {
                Tab("Needs you", systemImage: "tray", value: .needs) { NeedsYouView() }
                    .badge(macs.needsCount)
                Tab("Rigs", systemImage: "point.3.connected.trianglepath.dotted", value: .rigs) { RigsView() }
                Tab("Settings", systemImage: "gear", value: .settings) { SettingsView() }
            }
        }
    }
}

/// The dot and words for where the phone stands. The words carry the state; the colour only repeats it.
struct StatusLabel: View {
    @Environment(RemoteSession.self) private var model

    var body: some View {
        Label {
            Text(Self.words(for: model.status))
        } icon: {
            Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(Self.colour(for: model.status))
        }
        .labelStyle(.titleAndIcon)
    }

    static func words(for status: RemoteStatus?) -> String {
        switch status {
        case nil: "Connecting…"
        case .connected: "Connected"
        case .unreachable: "Can't reach"
        case .localNetworkDenied: "Local Network off"
        case .unpaired: "Unpaired"
        case .unsupportedDaemon: "Can't talk to it"
        case .noSafeAddress: "Needs a new code"
        }
    }

    /// After a Mac's name, in the line under a tab's title: "Studio can't be reached".
    static func phrase(for status: RemoteStatus?) -> String {
        switch status {
        case nil: "is connecting"
        case .connected: "is connected"
        case .unreachable: "can't be reached"
        case .localNetworkDenied: "needs Local Network access"
        case .unpaired: "unpaired this phone"
        case .unsupportedDaemon: "needs an update"
        case .noSafeAddress: "needs a new code"
        }
    }

    static func colour(for status: RemoteStatus?) -> Color {
        switch status {
        case nil: .secondary
        case .connected: .statusGood
        default: .statusBad
        }
    }
}

extension Color {
    /// Deeper in light appearance so the dot keeps its contrast on white (mock-designer's measurements).
    static let statusGood = Color(UIColor { $0.userInterfaceStyle == .dark ? .systemGreen : UIColor(rgb: 0x18914E) })
    static let statusBad = Color(UIColor { $0.userInterfaceStyle == .dark ? .systemRed : UIColor(rgb: 0xC24236) })
    /// "Needs you", as the Mac's `attention`: a soft coral in dark appearance, a deeper red in light for contrast on
    /// white. The prompt's command block is this at 8%, as on the Mac.
    static let attention = Color(
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: 0xED8775) : UIColor(rgb: 0xC74033) })
    /// Behind white text: deep enough for 4.5:1 in both appearances, as the Mac's `attentionFill`.
    static let attentionFill = Color(UIColor(rgb: 0xC24236))
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
