import Foundation

/// `GET /api/community-harnesses`: the presets installed under `$OPENRIG_HOME/community-harnesses`, usable or not.
public struct CommunityHarnesses: Decodable, Sendable, Equatable {
    /// The folder the daemon reads presets from.
    public var dir: String
    public var harnesses: [CommunityHarness]

    public init(dir: String, harnesses: [CommunityHarness]) {
        self.dir = dir
        self.harnesses = harnesses
    }
}

/// One installed preset. A seat runs it by naming it as its runtime.
public struct CommunityHarness: Decodable, Sendable, Equatable, Identifiable {
    public var name: String
    public var usable: Bool
    public var maintainer: String?
    /// What the preset says doesn't work.
    public var limits: [String]?
    /// What the daemon types to start it. Nil when the preset can't be used.
    public var command: String?
    /// The preset file.
    public var path: String
    /// Why an unusable preset can't be used, in OpenRig's words.
    public var problem: String?

    public var id: String { name }

    public init(
        name: String, usable: Bool = true, maintainer: String? = nil, limits: [String]? = nil, command: String? = nil,
        path: String = "", problem: String? = nil
    ) {
        self.name = name
        self.usable = usable
        self.maintainer = maintainer
        self.limits = limits
        self.command = command
        self.path = path
        self.problem = problem
    }
}
