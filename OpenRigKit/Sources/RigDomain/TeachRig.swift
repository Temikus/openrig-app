import Foundation
import RigModel
import Yams

/// Teach Rig (Needs You): put the human-asks skill in OpenRig's managed skill catalog, select it in each seat's project
/// (`project.yaml` `install.skills` in the seat's working folder), then start the rig again from its spec. Only a rig
/// started from its spec projects a project's catalog skills (checked on rig 0.7.22: a resume, a fresh seat launch and
/// `rig skill loadout --seat --apply` all keep the selection the seat was launched with).
public enum TeachRig {
    public static let skill = "human-asks"

    /// One seat's own skills, from `rig skill loadout --seat <session> --json`.
    public struct SeatSkills: Decodable, Sendable, Equatable {
        public struct Seat: Decodable, Sendable, Equatable {
            public var sessionName: String
            public var runtime: String
            public var cwd: String
        }
        public struct Skill: Decodable, Sendable, Equatable {
            public var id: String
        }
        public var seat: Seat
        public var skills: [Skill]

        public init(session: String, runtime: String, cwd: String, skills: [String]) {
            seat = Seat(sessionName: session, runtime: runtime, cwd: cwd)
            self.skills = skills.map(Skill.init)
        }

        public var hasSkill: Bool { skills.contains { $0.id == TeachRig.skill } }
    }

    /// The catalog folder as Teach Rig finds it.
    public enum Catalog: Equatable, Sendable {
        /// Not a Git checkout yet (OpenRig reads committed folders only).
        case notARepo
        /// A Git checkout without the skill.
        case without
        /// The skill is there with the app's bytes.
        case current
        /// The skill is there with other bytes: the app's earlier version (`ours`), or someone else's.
        case differs(ours: Bool)
    }

    /// One change Teach Rig makes before the restart, as the confirm sheet lists it.
    public enum Step: Equatable, Sendable {
        /// `git init` in the catalog folder.
        case initCatalog(String)
        /// Copy the skill into the catalog and commit it.
        case commitSkill(folder: String, updating: Bool)
        /// Write a project's `project.yaml`, creating it when `creating`.
        case selectInProject(path: String, creating: Bool)
    }

    public struct Plan: Equatable, Sendable {
        public var steps: [Step] = []
        /// Why Teach Rig can't go ahead, said instead of the steps.
        public var problems: [String] = []
        public var ready: Bool { problems.isEmpty }
    }

    /// The steps for `catalog` at `catalogRoot` and each project folder's `project.yaml` text (nil when absent).
    /// `unreadable` holds the folders whose `project.yaml` exists but couldn't be read: never replaced.
    public static func plan(
        catalog: Catalog, catalogRoot: String, projects: [String: String?], unreadable: [String] = []
    ) -> Plan {
        var plan = Plan()
        let folder = (catalogRoot as NSString).appendingPathComponent(skill)
        switch catalog {
        case .notARepo:
            plan.steps.append(.initCatalog(catalogRoot))
            plan.steps.append(.commitSkill(folder: folder, updating: false))
        case .without:
            plan.steps.append(.commitSkill(folder: folder, updating: false))
        case .current:
            break
        case .differs(ours: true):
            plan.steps.append(.commitSkill(folder: folder, updating: true))
        case .differs(ours: false):
            plan.problems.append(
                "\(folder) holds a different human-asks skill that the app didn't put there. Rename one of them first.")
        }
        for dir in unreadable.sorted() {
            let path = (dir as NSString).appendingPathComponent("project.yaml")
            plan.problems.append("\(path): the app couldn't read it. Add \(skill) under install.skills by hand.")
        }
        for (dir, text) in projects.sorted(by: { $0.key < $1.key }) {
            let path = (dir as NSString).appendingPathComponent("project.yaml")
            switch projectChange(text) {
            case .unchanged: break
            case .write: plan.steps.append(.selectInProject(path: path, creating: text == nil))
            case .byHand(let why): plan.problems.append("\(path): \(why) Add \(skill) under install.skills by hand.")
            }
        }
        return plan
    }

    public enum ProjectChange: Equatable, Sendable {
        case unchanged
        case write
        /// The file can't be rewritten safely.
        case byHand(String)
    }

    /// What selecting the skill does to a `project.yaml` (nil: there is none yet).
    public static func projectChange(_ text: String?) -> ProjectChange {
        guard let text else { return .write }
        guard let root = try? Yams.compose(yaml: text)?.mapping else {
            return .byHand("it isn't a YAML mapping.")
        }
        if root["install"]?["skills"]?.sequence?.contains(where: { $0.string == skill }) == true { return .unchanged }
        // Rewriting through a YAML parser would drop the person's comments, trailing ones included. A "#" in a value
        // is rare enough to leave to the person too.
        if text.contains("#") { return .byHand("it has comments, which rewriting it would lose.") }
        if let install = root["install"], install.mapping == nil {
            return .byHand("its install isn't a mapping.")
        }
        if let skills = root["install"]?["skills"], skills.sequence == nil {
            return .byHand("its install.skills isn't a list.")
        }
        return .write
    }

    /// The `project.yaml` with the skill selected: a new file, or `text` with it added under `install.skills` and every
    /// other key kept. Nil when it's already selected or the file can't be rewritten (`projectChange`).
    public static func projectYAML(selecting text: String?) throws -> String? {
        guard projectChange(text) == .write else { return nil }
        guard let text else {
            return "schema: openrig.project/v0alpha1\nkind: project\ninstall:\n  skills:\n    - \(skill)\n"
        }
        guard var root = try Yams.compose(yaml: text)?.mapping else { return nil }
        var install = root["install"]?.mapping ?? Node.Mapping([])
        var skills = install["skills"]?.sequence.map(Array.init) ?? []
        skills.append(Node(skill))
        install["skills"] = Node(skills)
        root["install"] = .mapping(install)
        return try Yams.serialize(node: .mapping(root), width: -1)
    }

    /// The seats OpenRig doesn't list the skill for. Only Claude Code and Codex seats have their own skills.
    public static func lacking(_ seats: [SeatSkills]) -> [String] {
        seats.filter { ["claude-code", "codex"].contains($0.seat.runtime) && !$0.hasSkill }.map(\.seat.sessionName)
    }

    /// The project folders to select the skill in: each Claude Code or Codex seat's working folder, once, but never a
    /// worktree (`<root>/.claude/worktrees/<name>`) or a folder under another listed one: there `project.yaml` would be
    /// an untracked file a builder could commit. A launch reads only the seat's own folder (rig 0.7.26), so seats in
    /// worktrees go without the skill; the seats that ask the person work in the project root.
    public static func projectFolders(_ seats: [SeatSkills]) -> [String] {
        let roots = Set(
            seats.filter { ["claude-code", "codex"].contains($0.seat.runtime) }.map { seat in
                seat.seat.cwd.range(of: "/.claude/worktrees/").map { String(seat.seat.cwd[..<$0.lowerBound]) }
                    ?? seat.seat.cwd
            })
        return roots.filter { dir in !roots.contains { $0 != dir && dir.hasPrefix($0 + "/") } }.sorted()
    }

    /// Why "Restart <rig> from its spec" isn't offered, or nil when it is.
    public enum RestartBlock: Equatable, Sendable {
        /// The library has no saved spec named after the rig.
        case noSpec
        /// Seats running a turn or waiting for input.
        case working([String])
        /// Seats holding open queue work (pending, in progress or held).
        case openWork([String])
        /// The rig's seats haven't been read yet.
        case checking
        /// Seats work in more than one folder and the spec names a relative `cwd`, which `rig up` would resolve
        /// against the spec's own folder without one `--cwd` to give it.
        case splitFolders

        public var message: String {
            switch self {
            case .noSpec:
                "This rig has no saved spec in your library, so it can't be started again from one."
            case .working(let seats): "Wait until \(list(seats)) \(seats.count == 1 ? "is" : "are") idle."
            case .openWork(let seats):
                "\(list(seats)) \(seats.count == 1 ? "holds" : "hold") open queue work, which a fresh start would drop."
            case .checking: "Checking the seats…"
            case .splitFolders:
                "Its seats work in different folders and its spec has a relative working folder, so a restart would "
                    + "start them in the wrong place."
            }
        }
    }

    /// `seats` is nil until the rig's seats have been read: unknown seats might be busy, so that blocks too.
    /// `splitRelative`: the seats work in more than one folder and the spec has a relative `cwd`.
    public static func restartBlock(seats: [RigModel.Seat]?, hasSpec: Bool, splitRelative: Bool = false)
        -> RestartBlock?
    {
        guard hasSpec else { return .noSpec }
        guard let seats else { return .checking }
        if splitRelative { return .splitFolders }
        // Only a fresh idle reading counts as idle: a seat with no, stale or unknown activity might be mid-turn.
        let working = seats.filter { $0.activity?.state != .idle || $0.activity?.stale == true }.map(\.displayName)
        if !working.isEmpty { return .working(working) }
        let busy = seats.filter {
            $0.work.pending + $0.work.inProgress + $0.work.blocked > 0 || !$0.currentQItems.isEmpty
        }.map(\.displayName)
        if !busy.isEmpty { return .openWork(busy) }
        return nil
    }

    /// The commands the restart runs: `rig down --delete` (it snapshots first), then `rig up` on the saved spec,
    /// in the seats' folder when they all share one.
    public static func restartCommands(rig: String, spec: String, seats: [SeatSkills]) -> [[String]] {
        let folders = Set(seats.map(\.seat.cwd))
        var up = ["up", spec]
        if folders.count == 1, let folder = folders.first { up += ["--cwd", folder] }
        return [["down", rig, "--delete"], up + ["--yes"]]
    }

    /// Whether a rig spec names a member `cwd` that isn't absolute (or none, which is the rig root). A spec that
    /// doesn't parse counts as relative, so the restart, which deletes the rig, is refused.
    public static func specHasRelativeCwd(_ yaml: String) -> Bool {
        guard let root = try? Yams.compose(yaml: yaml) else { return true }
        return (root["pods"]?.sequence ?? []).contains { pod in
            (pod["members"]?.sequence ?? []).contains { !($0["cwd"]?.string?.hasPrefix("/") ?? false) }
        }
    }

    private static func list(_ names: [String]) -> String {
        names.count <= 2
            ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
