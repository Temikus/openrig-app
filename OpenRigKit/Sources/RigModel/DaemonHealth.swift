import Foundation

/// `GET /healthz`.
public struct DaemonHealth: Decodable, Sendable, Equatable {
    public var status: String
    public var semver: String?
    public var commit: String?
    public var eventLoopHealthy: Bool?
    /// The addresses the daemon listens on. Nil when the daemon doesn't say.
    public var bind: Bind?
    /// Studio's state, from 0.8.0: `ready`, `starting`, `failed` or `stopping`. Nil when the daemon doesn't say.
    public var studioState: String?

    public var isStudioReady: Bool { studioState == "ready" }
    public var isHealthy: Bool { status == "ok" && eventLoopHealthy != false }

    public init(
        status: String, semver: String? = nil, commit: String? = nil, eventLoopHealthy: Bool? = nil, bind: Bind? = nil,
        studioState: String? = nil
    ) {
        self.status = status
        self.semver = semver
        self.commit = commit
        self.eventLoopHealthy = eventLoopHealthy
        self.bind = bind
        self.studioState = studioState
    }

    public struct Bind: Decodable, Sendable, Equatable {
        /// `explicit` (`rig daemon start --host`) or `default`.
        public var mode: String?
        public var hosts: [String]
        public var tailscaleDetected: Bool?

        public init(mode: String? = nil, hosts: [String], tailscaleDetected: Bool? = nil) {
            self.mode = mode
            self.hosts = hosts
            self.tailscaleDetected = tailscaleDetected
        }

        private enum CodingKeys: String, CodingKey { case mode, hosts, tailscaleDetected }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            mode = c.lenient(String.self, .mode)
            hosts = c.lenient([String].self, .hosts) ?? []
            tailscaleDetected = c.lenient(Bool.self, .tailscaleDetected)
        }

        /// Where a phone can reach this daemon: its tailnet IPv4 or MagicDNS name. Nil while the daemon listens on no
        /// tailnet address, e.g. when Tailscale was off as it started.
        public var tailnetHost: String? { hosts.first { PairingCode.Reach.Kind.tailnet.accepts($0) } }
    }

    private enum CodingKeys: String, CodingKey { case status, semver, commit, eventLoop, bind, studio }
    private enum EventLoopKeys: String, CodingKey { case healthy }
    private enum StudioKeys: String, CodingKey { case state }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.lenient(String.self, .status) ?? "unknown"
        semver = c.lenient(String.self, .semver)
        commit = c.lenient(String.self, .commit)
        let loop = try? c.nestedContainer(keyedBy: EventLoopKeys.self, forKey: .eventLoop)
        eventLoopHealthy = loop?.lenient(Bool.self, .healthy)
        bind = c.lenient(Bind.self, .bind)
        let studio = try? c.nestedContainer(keyedBy: StudioKeys.self, forKey: .studio)
        studioState = studio?.lenient(String.self, .state)
    }
}

/// Whether the app was built against this daemon's internal HTTP API (PLAN.md risk 3).
public enum DaemonCompatibility: Equatable, Sendable {
    case tested
    case untested(String)
    /// Below `DaemonHealth.minimum`.
    case tooOld(String)
    case unknown
}

extension DaemonHealth {
    /// The newest minor version the app was tested with. Later ones may have changed the internal API.
    private static let newestTested = (major: 0, minor: 8)
    /// The oldest daemon the app works with: earlier ones refuse typed words that name their question.
    public static let minimum = "0.7.28"
    /// The tested versions, as the app names them: "0.7.28 to 0.8.x".
    public static let testedRange = "\(minimum) to \(newestTested.major).\(newestTested.minor).x"

    public var compatibility: DaemonCompatibility {
        guard let semver else { return .unknown }
        guard let version = Self.numbers(semver), let minimum = Self.numbers(Self.minimum) else { return .unknown }
        if version < minimum { return .tooOld(semver) }
        return (version.0, version.1) <= Self.newestTested ? .tested : .untested(semver)
    }

    /// Major, minor and patch. A pre-release counts as its release: "0.7.28-beta.1" is 0.7.28.
    private static func numbers(_ semver: String) -> (Int, Int, Int)? {
        let release = semver.prefix { $0 != "-" && $0 != "+" }
        let parts = release.split(separator: ".").map { Int($0) }
        guard parts.count == 3, let major = parts[0], let minor = parts[1], let patch = parts[2] else { return nil }
        return (major, minor, patch)
    }
}
