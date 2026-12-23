import Foundation
import OSLog
import RigClient
import RigModel

extension PairedMacs {
    /// The Keychain and the real network. Debug builds apply `OPENRIG_DEBUG_STATE` once launched.
    static func live() -> PairedMacs {
        let standard = RemoteConnector.standardClient()
        #if DEBUG
            let relayHost = DebugHooks.relayHost
        #endif
        let reach: @Sendable (RemoteEndpoint) -> RemoteEndpoint = { endpoint in
            var endpoint = endpoint
            #if DEBUG
                if endpoint.kind == .lan, let relayHost { endpoint.host = relayHost }
            #endif
            return endpoint
        }
        let outbox = FileAnswerOutbox.standard()
        let connector = RemoteConnector(
            client: { standard(reach($0), $1) }, localNetworkDenied: { await RigClient.localNetworkDenied($0) })
        return PairedMacs(vault: KeychainPairingVault(), outbox: outbox) { slot, store in
            RemoteSession(
                slot: slot, store: store, outbox: outbox, connector: connector,
                desk: { RelayTransport.deskClient(reach($0), $1) })
        }
    }
}

/// The pairing flow's pushed screens. The explainer is the root.
enum PairingStep: Hashable {
    case scanner

    static var launchPath: [PairingStep] {
        #if DEBUG
            if DebugHooks.screen == "scanner" { return [.scanner] }
        #endif
        return []
    }
}

#if DEBUG
    /// Launch hooks for headless captures, like the Mac app's `OPENRIG_DEBUG_*`. Pass them to `simctl launch` with
    /// the `SIMCTL_CHILD_` prefix.
    enum DebugHooks {
        static var environment: [String: String] { ProcessInfo.processInfo.environment }

        /// `scanner` opens the scanner, `settings` the Settings tab.
        static var screen: String? { environment["OPENRIG_DEBUG_SCREEN"] }

        /// Pairs at launch through `pair(link:)`, as a scan or paste does, one Mac per link. Links are separated by
        /// spaces. `simctl openurl` would stop at the system's "Open in OpenRig?" confirmation.
        static var pairLinks: [String] {
            environment["OPENRIG_DEBUG_PAIR_LINK"]?.split(separator: " ").map(String.init) ?? []
        }

        /// Handles a link as `onOpenURL` does: it waits for the person's confirmation.
        static var openedLink: String? { environment["OPENRIG_DEBUG_OPEN_LINK"] }

        /// Opens this decision's question screen once the list has it.
        static var openDecision: String? { environment["OPENRIG_DEBUG_OPEN_DECISION"] }

        /// Sends every `lan` reach to this host instead, still through the relay: `127.0.0.1` reaches a relay a
        /// seat runs on loopback, so nothing listens on the Wi-Fi and macOS never asks about the firewall.
        static var relayHost: String? { environment["OPENRIG_DEBUG_RELAY_HOST"] }

        /// `1` opens Pair Again's confirmation at launch, for a capture.
        static var confirmPairAgain: Bool { environment["OPENRIG_DEBUG_CONFIRM_PAIR_AGAIN"] == "1" }

        /// `OPENRIG_DEBUG_UNSENT=<n>` puts n made-up unconfirmed answers in the outbox, under this pairing, so the
        /// Unpair confirmation can be seen with answers waiting.
        static func seedUnsent(for credential: String?) {
            guard let credential, let count = environment["OPENRIG_DEBUG_UNSENT"].flatMap(Int.init) else { return }
            let outbox = FileAnswerOutbox.standard()
            for n in 0..<count {
                try? outbox.add(
                    PendingAnswer(
                        id: "debugunsent\(n)", credentialID: credential, requestID: "qitem-made-up-\(n)",
                        body: Data("{}".utf8)))
            }
        }

        /// Opens this seat's prompt screen, by session.
        static var openPrompt: String? { environment["OPENRIG_DEBUG_OPEN_PROMPT"] }

        /// Opens this row's screen (an FYI, a decision without options, a held row), by row id.
        static var openRow: String? { environment["OPENRIG_DEBUG_OPEN_ROW"] }

        /// On the opened prompt: `decline` opens the Decline sheet; `allow` presses Allow once, and `decline:<text>`
        /// declines with that text, once the prompt is read. Only against a scripted desk.
        static var promptAction: String? { environment["OPENRIG_DEBUG_PROMPT_ACTION"] }

        /// Shows this outcome on the opened prompt without sending anything, for outcomes only a broken link
        /// produces: `lostReply`, `probablyAnswered`, `answeredThenNewPrompt`, `unreachable`, `cannotAllowOnce`.
        static var promptOutcome: PromptOutcome? {
            switch environment["OPENRIG_DEBUG_PROMPT_OUTCOME"] {
            case "lostReply": .lostReply
            case "probablyAnswered": .probablyAnswered
            case "answeredThenNewPrompt": .answeredThenNewPrompt
            case "unreachable": .unreachable
            case "cannotAllowOnce": .cannotAllowOnce
            default: nil
            }
        }

        /// `end` opens the prompt scrolled to its bottom, as if the person had scrolled there.
        static var promptScroll: String? { environment["OPENRIG_DEBUG_PROMPT_SCROLL"] }

        /// Capture checks read these lines with `log show`.
        static let log = Logger(subsystem: "dev.openrig.Remote", category: "debug")

        /// On the opened row: `reply` opens the Reply sheet.
        static var rowAction: String? { environment["OPENRIG_DEBUG_ROW_ACTION"] }

        /// A draft for the opened decision: `reply:<text>`, or `picks:<question>=<option>,…`.
        static var draft: AppAnswerDraft? {
            guard let raw = environment["OPENRIG_DEBUG_DRAFT"] else { return nil }
            if raw.hasPrefix("reply:") { return AppAnswerDraft(reply: String(raw.dropFirst("reply:".count))) }
            guard raw.hasPrefix("picks:") else { return nil }
            let pairs = raw.dropFirst("picks:".count).split(separator: ",").map { $0.split(separator: "=") }
            return AppAnswerDraft(
                picks: Dictionary(
                    pairs.filter { $0.count == 2 }.map { (String($0[0]), String($0[1])) },
                    uniquingKeysWith: { a, _ in a }))
        }

        /// `1` sends the opened decision's draft as soon as it can. Only against a fake daemon.
        static var send: Bool { environment["OPENRIG_DEBUG_SEND"] == "1" }

        /// Replaces the status after each real check, keeping what was read: `unreachable`, `local-network-denied`,
        /// `unpaired`, `unsupported`, `no-safe-address`. Alone it applies to every Mac; `2:unpaired` only to the
        /// second, and several are separated by commas.
        @MainActor static func applyStates(to macs: [RemoteSession]) {
            for part in (environment["OPENRIG_DEBUG_STATE"] ?? "").split(separator: ",") {
                let pieces = part.split(separator: ":", maxSplits: 1).map(String.init)
                if pieces.count == 2, let n = Int(pieces[0]), macs.indices.contains(n - 1) {
                    macs[n - 1].statusOverride = state(pieces[1])
                } else if pieces.count == 1 {
                    for mac in macs { mac.statusOverride = state(pieces[0]) }
                }
            }
        }

        static func state(_ name: String) -> RemoteStatus? {
            switch name {
            case "unreachable": .unreachable(detail: "Could not connect to the server.")
            case "local-network-denied": .localNetworkDenied
            case "unpaired": .unpaired
            case "unsupported": .unsupportedDaemon
            case "no-safe-address": .noSafeAddress
            default: nil
            }
        }
    }
#endif
