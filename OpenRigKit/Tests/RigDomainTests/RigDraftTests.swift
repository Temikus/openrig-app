import Foundation
import Testing
import Yams

@testable import RigDomain

@Suite struct RigDraftTests {
    /// Shaped like the shipped templates: relative agent refs, a startup file, pod and rig edges.
    static let template = """
        version: "0.2"
        name: factory
        culture_file: CULTURE.md
        pods:
          - id: orch
            members:
              - id: lead
                agent_ref: "local:../../../agents/orchestration/orchestrator"
                runtime: codex
                profile: default
                cwd: "."
                startup:
                  files:
                    - path: guidance/lead-first-move.md
                      required: true
          - id: dev
            members:
              - id: build
                agent_ref: "local:../../../agents/development/implementer"
                runtime: claude-code
                model: opus
                effort: high
                profile: default
                cwd: "."
              - id: qa
                agent_ref: "local:../../../agents/development/qa"
                runtime: codex
                profile: default
            edges:
              - kind: delegates_to
                from: build
                to: qa
          - id: review
            members:
              - id: r1
                agent_ref: "local:../../../agents/review/independent-reviewer"
                runtime: claude-code
                profile: default
        edges:
          - kind: delegates_to
            from: orch.lead
            to: dev.build
          - kind: delegates_to
            from: orch.lead
            to: dev.qa
          - kind: can_observe
            from: review.r1
            to: dev.qa
        """
    static let folder = "/lib/specs/rigs/launch/factory"

    func draft() throws -> RigDraft { try RigDraft(template: Self.template, folder: Self.folder) }

    func parsed(_ draft: RigDraft) throws -> Node {
        try #require(try Yams.compose(yaml: try draft.yaml()))
    }

    func member(_ root: Node, _ pod: String, _ id: String) -> Node? {
        root["pods"]?.sequence?.first { $0["id"]?.string == pod }?["members"]?.sequence?.first {
            $0["id"]?.string == id
        }
    }

    @Test func readsEverySeatWithItsRuntimeModelAndEffort() throws {
        let seats = try draft().seats
        #expect(seats.map(\.id) == ["orch.lead", "dev.build", "dev.qa", "review.r1"])
        let build = try #require(seats.first { $0.id == "dev.build" })
        #expect(build.runtime == "claude-code")
        #expect(build.model == "opus")
        #expect(build.effort == "high")
        #expect(try draft().name == "factory")
    }

    @Test func theNameOverridesTheTemplates() throws {
        var draft = try draft()
        draft.name = "payments"
        #expect(try parsed(draft)["name"]?.string == "payments")
    }

    @Test func aRuntimeModelAndEffortChangeLandOnTheSeat() throws {
        var draft = try draft()
        draft.seats[0].runtime = "claude-code"
        draft.seats[0].model = "sonnet"
        draft.seats[0].effort = "medium"
        // Role default: the model and effort are left out.
        draft.seats[1].model = nil
        draft.seats[1].effort = nil
        let root = try parsed(draft)
        let lead = try #require(member(root, "orch", "lead"))
        #expect(lead["runtime"]?.string == "claude-code")
        #expect(lead["model"]?.string == "sonnet")
        #expect(lead["effort"]?.string == "medium")
        #expect(lead["startup"]?["files"]?.sequence?.first?["path"]?.string == "guidance/lead-first-move.md")
        let keys = lead.mapping.map { Array($0.keys.compactMap(\.string)) }
        #expect(keys == ["id", "agent_ref", "runtime", "model", "effort", "profile", "cwd", "startup"])
        let build = try #require(member(root, "dev", "build"))
        #expect(build["model"] == nil)
        #expect(build["effort"] == nil)
        #expect(root["culture_file"]?.string == "CULTURE.md")
    }

    @Test func aNewRoleReplacesATemplateSeatsRoleAndKeepsTheRest() throws {
        var draft = try draft()
        draft.seats[0].notes = "Ask first."
        draft.useRole("/Users/me/.openrig/specs/migration-reviewer/", for: "orch.lead")
        let lead = try #require(draft.seats.first { $0.id == "orch.lead" })
        #expect(lead.agentRef == "path:/Users/me/.openrig/specs/migration-reviewer")
        #expect(lead.runtime == "codex")
        #expect(lead.notes == "Ask first.")
        #expect(draft.hasSeatEdits)
        let root = try parsed(draft)
        let written = try #require(member(root, "orch", "lead"))
        #expect(written["agent_ref"]?.string == "path:/Users/me/.openrig/specs/migration-reviewer")
        #expect(written["profile"]?.string == "default")
        // The template's startup file, then the notes.
        #expect(written["startup"]?["files"]?.sequence?.count == 2)
        // The other seats keep their template refs, resolved as before.
        let build = try #require(member(root, "dev", "build"))
        #expect(build["agent_ref"]?.string == "path:/lib/specs/agents/development/implementer")
        #expect(draft.addedEdges.isEmpty)
    }

    @Test func aTerminalSeatTakesNoRole() throws {
        var draft = try draft()
        draft.add(.terminal(pod: "dev", member: "shell"))
        draft.useRole("/roles/x", for: "dev.shell")
        #expect(draft.seats.first { $0.id == "dev.shell" }?.agentRef == "builtin:terminal")
    }

    @Test func removingASeatTakesItsEdgesWithIt() throws {
        var draft = try draft()
        draft.remove("dev.qa")
        let root = try parsed(draft)
        #expect(member(root, "dev", "qa") == nil)
        #expect(member(root, "dev", "build") != nil)
        let dev = root["pods"]?.sequence?.first { $0["id"]?.string == "dev" }
        #expect(dev?["edges"]?.sequence?.isEmpty == true)
        let edges = root["edges"]?.sequence?.map { "\($0["from"]?.string ?? "")>\($0["to"]?.string ?? "")" }
        #expect(edges == ["orch.lead>dev.build"])
    }

    @Test func seatEditsAreTheSeatsAgainstTheTemplates() throws {
        var draft = try draft()
        draft.name = "payments"
        draft.cwd = "/tmp/payments"
        #expect(!draft.hasSeatEdits, "the name and folder aren't seat edits")
        draft.seats[1].model = "sonnet"
        #expect(draft.hasSeatEdits)
        draft.seats[1].model = "opus"
        #expect(!draft.hasSeatEdits, "changed back")
        draft.remove("dev.qa")
        #expect(draft.hasSeatEdits)
    }

    @Test func seatNotesAndAddedSkillsAreWorkToLose() throws {
        var draft = try draft()
        draft.seats[0].notes = "Run the linter before every commit."
        #expect(draft.hasSeatEdits)
        #expect(NewRigWork.wouldLose(folder: nil, startFolder: nil, name: "", draft: draft))
        draft.seats[0].notes = ""
        #expect(!draft.hasSeatEdits, "notes cleared")
        draft.seats[0].addedSkills = [SkillChoice(id: "tdd", folder: URL(filePath: "/s/tdd"), source: .library)]
        #expect(draft.hasSeatEdits)
        #expect(NewRigWork.wouldLose(folder: nil, startFolder: nil, name: "", draft: draft))
    }

    @Test func closingLosesAChosenFolderATypedNameOrASeatEdit() throws {
        let lose = { NewRigWork.wouldLose(folder: $0, startFolder: $1, name: $2, draft: $3) }
        #expect(!lose(nil, nil, "", nil), "a fresh sheet")
        #expect(!lose(nil, nil, "", try draft()), "only a template picked")
        #expect(lose("/Users/a/Payments Service", nil, "payments-service", nil), "a folder chosen")
        #expect(lose(nil, nil, "payments", nil), "a name typed")
        let start = "/Users/a/Payments Service"
        #expect(!lose(start, start, "payments-service", try draft()), "opened with a folder, name as suggested")
        #expect(lose(start, start, "payments", nil), "the suggested name changed")
        var edited = try draft()
        edited.seats[0].effort = "low"
        #expect(lose(start, start, "payments-service", edited), "a seat changed")
    }

    @Test func removingAPodsLastSeatRemovesThePod() throws {
        var draft = try draft()
        draft.remove("review.r1")
        let root = try parsed(draft)
        #expect(root["pods"]?.sequence?.map { $0["id"]?.string } == ["orch", "dev"])
        #expect(root["edges"]?.sequence?.count == 2)
    }

    @Test func localRefsBecomeAbsolutePathRefs() throws {
        let root = try parsed(try draft())
        #expect(
            member(root, "dev", "build")?["agent_ref"]?.string == "path:/lib/specs/agents/development/implementer")
    }

    @Test func aTerminalSeatGetsTheTerminalTriple() throws {
        var draft = try draft()
        draft.seats[1].runtime = Runtime.terminal
        let build = try #require(member(try parsed(draft), "dev", "build"))
        #expect(build["agent_ref"]?.string == "builtin:terminal")
        #expect(build["runtime"]?.string == "terminal")
        #expect(build["profile"]?.string == "none")
        #expect(build["model"] == nil)
        #expect(build["effort"] == nil)
    }

    @Test func roleNameComesFromTheAgentSpec() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "rigdraft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let agent = root.appending(path: "agents/qa")
        try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true)
        try "name: qa-checker\nversion: \"1.0\"\n".write(
            to: agent.appending(path: "agent.yaml"), atomically: true, encoding: .utf8)
        let yaml = """
            name: t
            pods:
              - id: dev
                members:
                  - id: a
                    agent_ref: "local:agents/qa"
                    runtime: stub
                  - id: b
                    agent_ref: "local:agents/missing"
                    runtime: stub
            """
        let draft = try RigDraft(template: yaml, folder: root.path)
        #expect(draft.roleName(draft.seats[0]) == "qa-checker")
        #expect(draft.roleName(draft.seats[1]) == "missing")
    }

    /// A relative cwd resolves against the spec's library folder, so the saved spec names the project itself:
    /// `rig up <name>` later, with no --cwd, starts every seat there (person's second hand test, 2026-11-26).
    @Test func everySeatWorksInTheProjectFolder() throws {
        var draft = try RigDraft(template: Self.template, folder: Self.folder)
        draft.cwd = "/code/my app"
        draft.seats[1].runtime = Runtime.terminal
        let root = try parsed(draft)
        for (pod, id) in [("orch", "lead"), ("dev", "build"), ("dev", "qa"), ("review", "r1")] {
            #expect(member(root, pod, id)?["cwd"]?.string == "/code/my app", "\(pod).\(id)")
        }
        let qa = try #require(member(root, "dev", "qa")?.mapping)
        #expect(Array(qa.keys.compactMap(\.string)) == ["id", "agent_ref", "runtime", "profile", "cwd"])
    }

    /// A template's own relative cwd stays relative to the project, not lost (review of 8d88412).
    @Test func aRelativeCwdStaysInsideTheProject() {
        #expect(RigDraft.cwd(".", in: "/code/app") == "/code/app")
        #expect(RigDraft.cwd("docs", in: "/code/app") == "/code/app/docs")
        #expect(RigDraft.cwd(nil, in: "/code/app") == "/code/app")
        #expect(RigDraft.cwd("/srv/x", in: "/code/app") == "/srv/x")
        #expect(RigDraft.cwd("~/notes", in: "/code/app") == "~/notes")
    }

    @Test func withoutAProjectTheTemplatesCwdStays() throws {
        let draft = try RigDraft(template: Self.template, folder: Self.folder)
        let root = try parsed(draft)
        #expect(member(root, "orch", "lead")?["cwd"]?.string == ".")
        #expect(member(root, "dev", "qa")?["cwd"] == nil)
    }

    /// OpenRig's order: the member's model, else its profile's preference, else the agent spec's default.
    @Test func roleDefaultComesFromTheProfileThenTheDefaults() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "rigdraft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func agent(_ name: String, _ yaml: String) throws {
            let folder = root.appending(path: "agents/\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try yaml.write(to: folder.appending(path: "agent.yaml"), atomically: true, encoding: .utf8)
        }
        try agent(
            "both",
            """
            name: both
            defaults:
              runtime: claude-code
              model: opus-4-6
            profiles:
              default:
                preferences:
                  model: sonnet
              fast:
                uses: {}
            """)
        try agent("plain", "name: plain\ndefaults:\n  runtime: claude-code\n")
        let yaml = """
            name: t
            pods:
              - id: dev
                members:
                  - id: a
                    agent_ref: "local:agents/both"
                    runtime: claude-code
                  - id: b
                    agent_ref: "local:agents/both"
                    runtime: claude-code
                    profile: fast
                  - id: c
                    agent_ref: "local:agents/plain"
                    runtime: codex
                  - id: d
                    agent_ref: "builtin:terminal"
                    runtime: terminal
            """
        let draft = try RigDraft(template: yaml, folder: root.path)
        #expect(draft.seats.map { draft.roleDefault($0).model } == ["sonnet", "opus-4-6", nil, nil])
        // The role's model doesn't depend on the seat's runtime: OpenRig passes it on any runtime.
        var moved = draft
        moved.seats[0].runtime = "codex"
        #expect(moved.roleDefault(moved.seats[0]).model == "sonnet")
    }
}
