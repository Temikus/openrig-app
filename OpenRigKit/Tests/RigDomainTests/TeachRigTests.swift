import Foundation
import RigModel
import Testing
import Yams

@testable import RigDomain

@Suite struct TeachRigTests {
    let root = "/Users/me/.openrig/skills"

    @Test func aFirstTeachSetsUpTheCatalogAndEachProject() {
        let plan = TeachRig.plan(
            catalog: .notARepo, catalogRoot: root,
            projects: ["/code/api": nil, "/code/web": "schema: openrig.project/v0alpha1\nkind: project\n"])
        #expect(plan.ready)
        #expect(
            plan.steps == [
                .initCatalog(root), .commitSkill(folder: root + "/human-asks", updating: false),
                .selectInProject(path: "/code/api/project.yaml", creating: true),
                .selectInProject(path: "/code/web/project.yaml", creating: false),
            ])
    }

    @Test func aCatalogAlreadySetUpNeedsLess() {
        let selected = "kind: project\ninstall:\n  skills:\n    - human-asks\n"
        #expect(TeachRig.plan(catalog: .current, catalogRoot: root, projects: ["/p": selected]).steps.isEmpty)
        #expect(
            TeachRig.plan(catalog: .without, catalogRoot: root, projects: [:]).steps == [
                .commitSkill(folder: root + "/human-asks", updating: false)
            ])
        #expect(
            TeachRig.plan(catalog: .differs(ours: true), catalogRoot: root, projects: [:]).steps == [
                .commitSkill(folder: root + "/human-asks", updating: true)
            ], "the app's earlier version is updated")
        let foreign = TeachRig.plan(catalog: .differs(ours: false), catalogRoot: root, projects: [:])
        #expect(!foreign.ready && foreign.steps.isEmpty, "someone else's human-asks is never overwritten")
    }

    @Test func projectYAMLKeepsEveryOtherKey() throws {
        let text =
            "schema: openrig.project/v0alpha1\nkind: project\ninstall:\n  intent: SPEC.md\n  skills:\n    - other\n"
        let out = try #require(try TeachRig.projectYAML(selecting: text))
        let node = try #require(try Yams.compose(yaml: out))
        #expect(node["install"]?["intent"]?.string == "SPEC.md")
        #expect(node["install"]?["skills"]?.sequence?.compactMap(\.string) == ["other", "human-asks"])
        #expect(node["kind"]?.string == "project")
        let fresh = try #require(try TeachRig.projectYAML(selecting: nil))
        #expect(try Yams.compose(yaml: fresh)?["install"]?["skills"]?.sequence?.compactMap(\.string) == ["human-asks"])
        #expect(try TeachRig.projectYAML(selecting: out) == nil, "already selected: nothing to write")
    }

    @Test func aProjectYAMLWithCommentsIsLeftToThePerson() {
        let text = "# our project\nkind: project\n"
        #expect(TeachRig.projectChange(text) == .byHand("it has comments, which rewriting it would lose."))
        let plan = TeachRig.plan(catalog: .current, catalogRoot: root, projects: ["/p": text])
        #expect(!plan.ready && plan.steps.isEmpty)
        #expect(TeachRig.projectChange("- a list\n") == .byHand("it isn't a YAML mapping."))
        #expect(
            TeachRig.projectChange("kind: project  # ours\n")
                == .byHand("it has comments, which rewriting it would lose."))
    }

    @Test func aProjectYAMLOfAnotherShapeOrUnreadableIsLeftToThePerson() {
        #expect(TeachRig.projectChange("install: SPEC.md\n") == .byHand("its install isn't a mapping."))
        #expect(TeachRig.projectChange("install:\n  skills: other\n") == .byHand("its install.skills isn't a list."))
        let plan = TeachRig.plan(catalog: .current, catalogRoot: root, projects: [:], unreadable: ["/p"])
        #expect(!plan.ready && plan.steps.isEmpty, "an unreadable file is never replaced")
    }

    @Test func lackingSeatsAreClaudeAndCodexSeatsWithoutTheSkill() throws {
        let json = """
            {"seat":{"nodeId":"n","rigId":"r","logicalId":"dev.a","runtime":"claude-code","sessionName":"dev-a@r",
            "cwd":"/code/api"},"storage":"/s","skills":[{"id":"human-asks","trigger":"t","path":"/p"}]}
            """
        let taught = try JSONDecoder().decode(TeachRig.SeatSkills.self, from: Data(json.utf8))
        #expect(taught.hasSkill && taught.seat.cwd == "/code/api")
        let seats = [
            taught, TeachRig.SeatSkills(session: "dev-b@r", runtime: "codex", cwd: "/code/web", skills: ["other"]),
            TeachRig.SeatSkills(session: "dev-c@r", runtime: "terminal", cwd: "/code/web", skills: []),
        ]
        #expect(TeachRig.lacking(seats) == ["dev-b@r"], "a terminal seat has no skills of its own")
        #expect(TeachRig.projectFolders(seats) == ["/code/api", "/code/web"])
    }

    @Test func worktreeSeatsShareTheirProjectRootsProjectYAML() {
        func seat(_ name: String, _ cwd: String) -> TeachRig.SeatSkills {
            TeachRig.SeatSkills(session: "\(name)@r", runtime: "claude-code", cwd: cwd, skills: [])
        }
        let seats = [
            seat("lead", "/code/app"), seat("b1", "/code/app/.claude/worktrees/b1"), seat("ui", "/code/app/ui"),
            seat("b2", "/code/other/.claude/worktrees/b2"),
        ]
        #expect(TeachRig.projectFolders(seats) == ["/code/app", "/code/other"])
    }

    @Test func theRestartWaitsForIdleSeatsWithNoOpenWork() {
        func seat(_ name: String, _ state: ActivityState = .idle, work: WorkCounts = WorkCounts()) -> Seat {
            var s = Seat(id: name, logicalId: "dev.\(name)", sessionName: "dev-\(name)@r", work: work)
            s.activity = AgentActivity(state: state)
            return s
        }
        #expect(TeachRig.restartBlock(seats: [seat("a")], hasSpec: false) == .noSpec)
        #expect(TeachRig.restartBlock(seats: [seat("a"), seat("b", .running)], hasSpec: true) == .working(["dev-b"]))
        #expect(TeachRig.restartBlock(seats: [seat("a", .needsInput)], hasSpec: true) == .working(["dev-a"]))
        #expect(
            TeachRig.restartBlock(seats: [seat("a", work: WorkCounts(blocked: 1))], hasSpec: true)
                == .openWork(["dev-a"]))
        #expect(TeachRig.restartBlock(seats: [seat("a"), seat("b")], hasSpec: true) == nil)
        var unread = seat("c")
        unread.activity = nil
        var stale = seat("d")
        stale.activity = AgentActivity(state: .idle, stale: true)
        #expect(
            TeachRig.restartBlock(seats: [seat("a"), unread, stale], hasSpec: true) == .working(["dev-c", "dev-d"]),
            "no reading, or a stale one, might be mid-turn")
        #expect(TeachRig.RestartBlock.working(["a", "b", "c"]).message == "Wait until a, b and c are idle.")
        // Seats not read yet might be busy: no restart until they are (review on 168f48c).
        #expect(TeachRig.restartBlock(seats: nil, hasSpec: true) == .checking)
        #expect(TeachRig.restartBlock(seats: nil, hasSpec: false) == .noSpec)
        #expect(TeachRig.restartBlock(seats: [seat("a")], hasSpec: true, splitRelative: true) == .splitFolders)
    }

    @Test func aRelativeCwdIsFound() {
        #expect(TeachRig.specHasRelativeCwd("pods:\n  - id: dev\n    members:\n      - id: a\n        cwd: \".\"\n"))
        #expect(TeachRig.specHasRelativeCwd("pods:\n  - id: dev\n    members:\n      - id: a\n"), "none is the root")
        #expect(!TeachRig.specHasRelativeCwd("pods:\n  - id: dev\n    members:\n      - id: a\n        cwd: /code\n"))
        #expect(TeachRig.specHasRelativeCwd("pods: [\n"), "a spec that doesn't parse refuses the restart")
    }

    @Test func theRestartDeletesThenStartsFromTheSpec() {
        let seats = [
            TeachRig.SeatSkills(session: "dev-a@r", runtime: "claude-code", cwd: "/code/api", skills: []),
            TeachRig.SeatSkills(session: "dev-b@r", runtime: "codex", cwd: "/code/api", skills: []),
        ]
        #expect(
            TeachRig.restartCommands(rig: "r", spec: "/specs/r/rig.yaml", seats: seats) == [
                ["down", "r", "--delete"], ["up", "/specs/r/rig.yaml", "--cwd", "/code/api", "--yes"],
            ])
        let split = seats + [TeachRig.SeatSkills(session: "dev-c@r", runtime: "codex", cwd: "/code/web", skills: [])]
        #expect(TeachRig.restartCommands(rig: "r", spec: "/s", seats: split)[1] == ["up", "/s", "--yes"])
    }
}
