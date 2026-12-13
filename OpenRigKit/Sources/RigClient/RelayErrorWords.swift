/// What the phone's screens say when a Mac-side call through the relay fails. When the Mac sent words of its own,
/// they are shown as they are: only the Mac knows which device needs updating.
public enum RelayErrorWords {
    /// Rigs and seat cards, when a read fails. Nil when the read was cancelled because the screen went away.
    public static func read(_ error: RelayDeskError, mac: String) -> String? {
        switch error {
        case .cancelled: nil
        case .unreachable, .lostReply: "Can't reach \(mac). This is what it showed last."
        case .unpaired: "\(mac) no longer accepts this phone. Pair again from OpenRig on the Mac."
        case .refused: "\(mac) can't show this yet. Update OpenRig on the Mac."
        case .decoding: misread(mac)
        case .failed(""): "\(mac) couldn't show this and didn't say why. Look on the Mac."
        default: said(error) ?? "\(mac) couldn't show this."
        }
    }

    /// The prompt screen, when it has no prompt to show.
    public static func promptRead(_ error: RelayDeskError, mac: String) -> String {
        switch error {
        case .unreachable, .lostReply:
            "Couldn't reach \(mac). Prompts show only when this phone reaches the Mac through Wi-Fi."
        case .unpaired: "\(mac) no longer accepts this phone. Pair again from OpenRig on the Mac."
        case .refused: "\(mac) can't show prompts yet. Update OpenRig on the Mac."
        case .decoding: misread(mac)
        default: said(error) ?? "\(mac) didn't give this prompt. Look at the seat on the Mac."
        }
    }

    /// Reply, Got it or Done on a row. Each says whether anything was sent.
    public static func rowAction(_ error: RelayDeskError, mac: String) -> String {
        switch error {
        case .unreachable, .cancelled: "Couldn't reach \(mac). Nothing was sent."
        case .notForYou: "This is no longer waiting on you. Nothing was sent."
        case .unpaired: "\(mac) no longer accepts this phone. Nothing was sent. Pair again from OpenRig on the Mac."
        case .lostReply: "\(mac) didn't reply, so it may have been done. Look on the Mac before trying again."
        case .refused: "\(mac) can't do this yet. Nothing was done. Update OpenRig on the Mac."
        case .decoding: "The answer from \(mac) didn't make sense to this phone. Look on the Mac before trying again."
        case .failed(""): "\(mac) couldn't do it and didn't say why. Look on the Mac."
        default: said(error) ?? "\(mac) refused it. Nothing was done."
        }
    }

    /// The Mac's own words, when the error carries some.
    static func said(_ error: RelayDeskError) -> String? {
        switch error {
        case .refusedSaying(let message), .failed(let message), .actorMismatch(let message), .notFound(let message):
            message.isEmpty ? nil : message
        default: nil
        }
    }

    /// Either app can be the older one, so name both.
    private static func misread(_ mac: String) -> String {
        "The answer from \(mac) didn't make sense to this phone. Update OpenRig on both."
    }
}
