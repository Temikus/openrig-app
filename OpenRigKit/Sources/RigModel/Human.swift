/// The person using the app, as OpenRig addresses them.
public enum Human {
    /// "The unnamed person at the terminal". Not `operator-human@kernel`: that seat is the TUI's own pane, so an agent
    /// replying to it types into the TUI. Sent from a human address, a message tells the agent to reply with a queue row.
    public static let session = "human@host"

    /// Who the app acts as: the gateway's default person when one is registered, else the unnamed person. Replies to
    /// `human@host` have no wake route, so the daemon's stuck sweep pings the sender about each one.
    public static func address(in gateway: GatewayParticipants?) -> String {
        gateway?.defaultAddress ?? session
    }

    /// The unnamed person's addresses: the daemon accepts `human@kernel` for `human@host`, and older rows use either.
    public static let unnamed = [session, "human@kernel"]

    /// Where rows for the person arrive: who the app acts as, the unnamed person's addresses, then `<id>@<rig>` for
    /// each rig. The daemon keeps a destination as the sender wrote it, so each is read separately.
    public static func addresses(of me: String, rigs: [String] = []) -> [String] {
        let atRigs = id(of: me).map { id in rigs.map { "\(id)@\($0)" } } ?? []
        var seen: Set<String> = []
        return ([me] + unnamed + atRigs).filter { seen.insert($0).inserted }
    }

    /// Whether the daemon delivers a row sent to `session` to the person the app acts as. Mirrors the daemon's
    /// `resolveRegisteredHumanAddress` (0.7.26): `artem@openrig-app` and `artem@kernel` both mean `artem@external`.
    public static func isYou(_ session: String, me: String) -> Bool {
        if session == me || unnamed.contains(session) { return true }
        guard let id = id(of: me) else { return false }
        return member(of: session) == id
    }

    /// A registered person's id. The unnamed person has none.
    private static func id(of me: String) -> String? {
        me.wholeMatch(of: /([A-Za-z0-9._:-]+)@external/).map { String($0.1) }
    }

    /// The daemon's `parseSessionName`: the text before the first "@", when text follows it.
    private static func member(of session: String) -> String? {
        guard let at = session.firstIndex(of: "@"), at != session.startIndex,
            session.index(after: at) != session.endIndex
        else { return nil }
        return String(session[..<at])
    }

    /// The daemon's human addresses: `human@host`, `human@kernel`, and `human-<name>@` either.
    public static func isAddress(_ session: String) -> Bool {
        session.wholeMatch(of: /human(?:-[A-Za-z0-9._-]+)?@(?:host|kernel)/) != nil
    }
}
