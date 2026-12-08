import Foundation
import Testing
import Yams

@testable import RigDomain

/// Blank rig and Add Seat (rig builder, slice 2).
@Suite struct AddSeatTests {
    /// Roles as folders, shaped like OpenRig's agent specs.
    static let roles = "/lib/specs/agents"
    static let orchestrator = roles + "/orchestration/orchestrator"
    static let implementer = roles + "/development/implementer"
    static let qa = roles + "/development/qa"

    /// Shaped like the shipped starter and research templates: same-pod and cross-pod edges.
    static func templates() throws -> [RigDraft] {
        let starter = """
            name: starter
            pods:
              - id: dev
                label: Project
                members:
                  - id: build
                    agent_ref: "local:../../../agents/development/implementer"
                    runtime: claude-code
                  - id: review
                    agent_ref: "local:../../../agents/development/qa"
                    runtime: codex
                edges:
                  - kind: delegates_to
                    from: build
                    to: review
            edges: []
            """
        let factory = """
            name: factory
            pods:
              - id: orch
                label: Orchestration
                members:
                  - id: lead
                    agent_ref: "local:../../../agents/orchestration/orchestrator"
                    runtime: claude-code
              - id: dev
                label: Development
                members:
                  - id: build
                    agent_ref: "local:../../../agents/development/implementer"
                    runtime: claude-code
                  - id: qa
                    agent_ref: "local:../../../agents/development/qa"
                    runtime: codex
            edges:
              - kind: delegates_to
                from: orch.lead
                to: dev.build
              - kind: delegates_to
                from: orch.lead
                to: dev.qa
            """
        return [
            try RigDraft(template: starter, folder: "/lib/specs/rigs/launch/starter"),
            try RigDraft(template: factory, folder: "/lib/specs/rigs/launch/factory"),
        ]
    }

    func parsed(_ draft: RigDraft) throws -> Node { try #require(try Yams.compose(yaml: try draft.yaml())) }

    func pod(_ root: Node, _ id: String) -> Node? { root["pods"]?.sequence?.first { $0["id"]?.string == id } }

    func role(_ folder: String, _ name: String) -> Role { Role(name: name, summary: "", folder: folder) }

    @Test func aBlankRigHasNoSeats() throws {
        var draft = RigDraft.blank()
        draft.name = "payments"
        #expect(draft.seats.isEmpty)
        #expect(draft.templateEdges.isEmpty)
        let root = try parsed(draft)
        #expect(root["name"]?.string == "payments")
        #expect(root["pods"]?.sequence?.isEmpty == true)
    }

    @Test func seatsAddedToABlankRigMakeAValidShape() throws {
        let rules = EdgeRules(learningFrom: try Self.templates())
        var draft = RigDraft.blank()
        draft.name = "payments"
        draft.cwd = "/code/payments"
        for (folder, name) in [(Self.orchestrator, "orchestrator"), (Self.implementer, "implementer")] {
            let (member, podID) = rules.suggestion(for: role(folder, name), taken: draft.takenMembers)
            let seat = RigDraft.Seat.added(pod: podID, member: member, role: folder, runtime: "claude-code")
            draft.add(seat, edges: rules.edges(for: seat, in: draft))
        }
        #expect(draft.seats.map(\.id) == ["orch.lead", "dev.build"])
        let root = try parsed(draft)
        let orch = try #require(pod(root, "orch"))
        #expect(orch["label"]?.string == "Orch", "OpenRig requires a pod label")
        let lead = try #require(orch["members"]?.sequence?.first)
        #expect(lead["agent_ref"]?.string == "path:" + Self.orchestrator)
        #expect(lead["profile"]?.string == "default")
        #expect(lead["runtime"]?.string == "claude-code")
        #expect(lead["cwd"]?.string == "/code/payments")
        // Across pods, so at rig level by logical id, as the factory template writes it.
        let edges = try #require(root["edges"]?.sequence)
        #expect(
            edges.map { [$0["kind"]?.string, $0["from"]?.string, $0["to"]?.string] } == [
                ["delegates_to", "orch.lead", "dev.build"]
            ])
    }

    @Test func aSeatAddedToATemplatePodJoinsItWithThePodsEdges() throws {
        let templates = try Self.templates()
        let rules = EdgeRules(learningFrom: templates)
        var draft = templates[0]
        let (member, podID) = rules.suggestion(for: role(Self.implementer, "implementer"), taken: draft.takenMembers)
        #expect((member, podID) == ("build2", "dev"), "build is taken")
        let seat = RigDraft.Seat.added(pod: podID, member: member, role: Self.implementer, runtime: "stub")
        draft.add(seat, edges: rules.edges(for: seat, in: draft))
        let dev = try #require(pod(try parsed(draft), "dev"))
        #expect(dev["members"]?.sequence?.map { $0["id"]?.string } == ["build", "review", "build2"])
        // Implementer → QA, in the pod by member id.
        #expect(
            dev["edges"]?.sequence?.map { [$0["from"]?.string, $0["to"]?.string] } == [
                ["build", "review"], ["build2", "review"],
            ])
    }

    @Test func aSeatInANewPodGetsItsEdgesAtRigLevel() throws {
        let templates = try Self.templates()
        let rules = EdgeRules(learningFrom: templates)
        var draft = templates[0]
        let seat = RigDraft.Seat.added(pod: "orch", member: "lead", role: Self.orchestrator, runtime: "stub")
        let edges = rules.edges(for: seat, in: draft)
        #expect(
            edges == [
                RigDraft.Edge(kind: "delegates_to", from: "orch.lead", to: "dev.build"),
                RigDraft.Edge(kind: "delegates_to", from: "orch.lead", to: "dev.review"),
            ], "the lead delegates to every implementer and QA seat")
        draft.add(seat, edges: edges)
        let root = try parsed(draft)
        #expect(root["pods"]?.sequence?.map { $0["id"]?.string } == ["dev", "orch"])
        #expect(root["edges"]?.sequence?.count == 2)
    }

    @Test func removingAnAddedSeatTakesItsEdges() throws {
        let templates = try Self.templates()
        let rules = EdgeRules(learningFrom: templates)
        var draft = templates[0]
        let seat = RigDraft.Seat.added(pod: "orch", member: "lead", role: Self.orchestrator, runtime: "stub")
        draft.add(seat, edges: rules.edges(for: seat, in: draft))
        draft.remove("orch.lead")
        #expect(draft.addedEdges.isEmpty)
        let root = try parsed(draft)
        #expect(root["pods"]?.sequence?.map { $0["id"]?.string } == ["dev"])
        #expect(root["edges"]?.sequence?.isEmpty == true)
    }

    @Test func seatNamesAreUniqueInTheRig() {
        #expect(SeatName.unique("build", taken: []) == "build")
        #expect(SeatName.unique("build", taken: ["build"]) == "build2")
        #expect(SeatName.unique("build", taken: ["build", "build2"]) == "build3")
        #expect(SeatName.unique("r1", taken: ["r1"]) == "r2")
        #expect(SeatName.from("Independent reviewer") == "independent-reviewer")
        for name in ["Rôle QA", "Révieweur", "Ревьюер", "日本 builder", "--Data · Ops--", "Straße"] {
            #expect(SeatName.problem(SeatName.from(name), taken: []) == nil, "\(name) → \(SeatName.from(name))")
        }
        #expect(SeatName.from("Rôle QA") == "role-qa")
        #expect(SeatName.from("Ревьюер") == "seat")
        #expect(SeatName.from("日本 builder") == "builder")
        #expect(SeatName.from("--Data · Ops--") == "data-ops")
        #expect(
            SeatName.problem("build", taken: ["build"])
                == "This rig already has a seat named build. Choose another name.")
        #expect(SeatName.problem("Build 2", taken: []) != nil)
        #expect(SeatName.problem("", taken: []) == "Name the seat.")
        #expect(SeatName.problem("build-2", taken: ["build"]) == nil)
        #expect(SeatName.podProblem("") == "Name the pod.")
        #expect(SeatName.podProblem("New Pod") != nil)
        #expect(SeatName.podProblem("review") == nil)
    }

    @Test func aRemovedTemplateSeatsNameIsFreeAgain() throws {
        let templates = try Self.templates()
        let rules = EdgeRules(learningFrom: templates)
        var draft = templates[0]
        draft.remove("dev.build")
        #expect(!draft.takenMembers.contains("build"))
        #expect(
            rules.suggestion(for: role(Self.implementer, "implementer"), taken: draft.takenMembers).member == "build")
        // Added back on another runtime: one new member, not the template's edited, and only the learned edge.
        let seat = RigDraft.Seat.added(pod: "dev", member: "build", role: Self.implementer, runtime: "stub")
        draft.add(seat, edges: rules.edges(for: seat, in: draft))
        let dev = try #require(pod(try parsed(draft), "dev"))
        let members = try #require(dev["members"]?.sequence)
        #expect(members.map { $0["id"]?.string } == ["review", "build"])
        #expect(members.last?["agent_ref"]?.string == "path:" + Self.implementer)
        #expect(members.last?["runtime"]?.string == "stub")
        #expect(dev["edges"]?.sequence?.map { [$0["from"]?.string, $0["to"]?.string] } == [["build", "review"]])
    }

    @Test func aRemovedTemplateSeatsRigEdgesStayGoneWhenItsNameIsReused() throws {
        var draft = try Self.templates()[1]
        draft.remove("dev.build")
        draft.add(.added(pod: "dev", member: "build", role: Self.qa, runtime: "stub"))
        let edges = try #require(try parsed(draft)["edges"]?.sequence)
        #expect(edges.map { $0["to"]?.string } == ["dev.qa"], "lead → build was the removed seat's")
    }

    @Test func edgesReadInPlainWords() {
        func words(_ kind: String, _ from: String = "orch.lead", _ to: String = "dev.build") -> String {
            RigDraft.Edge(kind: kind, from: from, to: to).plainWords
        }
        #expect(words("delegates_to") == "lead hands work to build")
        #expect(words("escalates_to", "dev.build", "orch.lead") == "build takes problems to lead")
        #expect(words("can_observe") == "lead can watch build")
        #expect(words("collaborates_with") == "lead works with build")
        #expect(words("reviews_for") == "lead reviews for build")
        #expect(words("delegates_to", "orch", "dev") == "orch hands work to dev", "a whole pod keeps its name")
    }

    @Test func aBlankRigWithASeatIsWorkToLose() {
        var draft = RigDraft.blank()
        #expect(!draft.hasSeatEdits)
        draft.add(.added(pod: "dev", member: "build", role: Self.implementer, runtime: "stub"))
        #expect(draft.hasSeatEdits)
        #expect(NewRigWork.wouldLose(folder: nil, startFolder: nil, name: "", draft: draft))
    }

    @Test func seatsSetAsideByTemplateOrBlankAreWorkToLose() throws {
        var blank = RigDraft.blank()
        blank.add(.added(pod: "dev", member: "build", role: Self.implementer, runtime: "stub"))
        let starter = try Self.templates()[0]
        #expect(!NewRigWork.wouldLose(folder: nil, startFolder: nil, name: "", draft: starter))
        #expect(NewRigWork.wouldLose(folder: nil, startFolder: nil, name: "", draft: starter, setAside: blank))
        #expect(!NewRigWork.wouldLose(folder: nil, startFolder: nil, name: "", draft: nil, setAside: .blank()))
    }

    @Test func aTerminalSeatHasNoRoleAndNoLinks() throws {
        let templates = try Self.templates()
        let rules = EdgeRules(learningFrom: templates)
        var draft = templates[1]
        let shell = RigDraft.Seat.terminal(pod: "dev", member: "shell")
        #expect(rules.edges(for: shell, in: draft).isEmpty)
        draft.add(shell)
        #expect(draft.roleName(shell) == Runtime.terminal)
        let member = try #require(pod(try parsed(draft), "dev")?["members"]?.sequence?.last)
        #expect(member["id"]?.string == "shell")
        #expect(member["agent_ref"]?.string == "builtin:terminal")
        #expect(member["runtime"]?.string == Runtime.terminal)
        #expect(member["profile"]?.string == "none")
    }

    @Test func undoingAReusedNameShowsTheTemplateSeatsRole() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "roles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["implementer", "reviewer"] {
            let folder = root.appending(path: "agents/\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "name: \(name)\nprofiles:\n  default: {}\n".write(
                to: folder.appending(path: "agent.yaml"), atomically: true, encoding: .utf8)
        }
        let yaml = """
            name: starter
            pods:
              - id: dev
                label: Project
                members:
                  - id: build
                    agent_ref: "local:agents/implementer"
                    runtime: claude-code
            """
        let before = try RigDraft(template: yaml, folder: root.path(percentEncoded: false))
        var after = before
        after.remove("dev.build")
        let reviewer = root.appending(path: "agents/reviewer").path(percentEncoded: false)
        after.add(.added(pod: "dev", member: "build", role: reviewer, runtime: "claude-code"))
        #expect(after.roleNames["dev.build"] == "reviewer")
        // An undo puts `before` back: its names come from its own seats, not from the added one's.
        #expect(before.roleNames["dev.build"] == "implementer")
    }

    @Test func pickingARoleKeepsATypedNameAndPod() {
        let form = AddSeatForm()
        let implementer = role(Self.implementer, "implementer")
        form.choose(.role(implementer), suggestion: ("build", "dev"), runtime: "claude-code", models: ModelChoices())
        #expect((form.member, form.pod) == ("build", "dev"))
        form.choose(.role(role(Self.qa, "qa")), suggestion: ("review", "dev"), runtime: "codex", models: ModelChoices())
        #expect(form.member == "review", "still the suggestion, so it follows the pick")
        form.member = "api-check"
        form.pod = "qa"
        form.choose(.role(implementer), suggestion: ("build", "dev"), runtime: "claude-code", models: ModelChoices())
        #expect((form.member, form.pod) == ("api-check", "qa"))
        #expect(form.runtime == "claude-code")
    }

    @Test func theFormMakesTheSeatItShows() throws {
        let form = AddSeatForm()
        #expect(form.problem(taken: []) == "Pick the role this seat plays, or Terminal.")
        #expect(form.seat == nil)
        form.choose(.terminal, suggestion: ("shell", "dev"), runtime: Runtime.terminal, models: ModelChoices())
        #expect(!form.runsAgent)
        #expect(form.seat == .terminal(pod: "dev", member: "shell"))
        #expect(form.problem(taken: ["shell"]) == "This rig already has a seat named shell. Choose another name.")
        let codex = ModelChoices(models: [.init(id: "gpt-5", label: "GPT-5", efforts: ["low", "high"])])
        form.choose(.role(role(Self.qa, "qa")), suggestion: ("review", "dev"), runtime: "codex", models: codex)
        #expect(form.member == "review")
        form.setModel("gpt-5", models: codex)
        form.effort = "high"
        #expect(try #require(form.seat).model == "gpt-5")
        form.typesModel = true
        #expect(form.problem(taken: []) == "Type a model ID, or pick a model.")
        form.typedModel = " gpt-5.1-codex "
        #expect(form.seat?.model == "gpt-5.1-codex")
        form.setRuntime("stub", models: ModelChoices())
        #expect(form.seat?.model == nil && form.seat?.effort == nil, "a stub seat runs no model")
    }

    @Test func edgeRulesWithOtherNamesDiffer() throws {
        let rules = EdgeRules(learningFrom: try Self.templates())
        var renamed = rules
        #expect(renamed == rules)
        renamed.names[Self.implementer] = ("make", "dev")
        #expect(renamed != rules, "same edges, another usual name")
    }

    @Test func aRoleWithoutUsualNamesIsNamedFromItself() {
        let rules = EdgeRules(learningFrom: [])
        let pick = rules.suggestion(for: role("/x/designer", "Product designer"), taken: [])
        #expect(pick.member == "product-designer")
        #expect(pick.pod == "dev")
    }

    @Test func rolesNeedADefaultProfile() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "roles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func spec(_ name: String, _ yaml: String) throws -> URL {
            let folder = root.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "agent.yaml")
            try yaml.write(to: file, atomically: true, encoding: .utf8)
            return file
        }
        let qa = try spec("qa", "name: qa\ndescription: QA agent\nprofiles:\n  default:\n    uses: {}\n")
        let shared = try spec("shared", "name: shared\nprofiles: {}\n")
        #expect(Role.load(agentSpec: qa)?.name == "qa")
        // A role read from its file matches the same role named by a template's ref (the probe of slice 2 found the
        // trailing "/" kept them apart, so every suggestion fell back).
        let folder = try #require(Role.load(agentSpec: qa)?.folder)
        #expect(!folder.hasSuffix("/"))
        let draft = try RigDraft(
            template: "name: t\npods:\n  - id: dev\n    members:\n      - id: check\n        agent_ref: \"local:qa\"\n",
            folder: root.path)
        #expect(draft.roleFolder(draft.seats[0]) == folder)
        // Reached through a symlink, as an nvm or Homebrew path can be, it is still the same role (review of cf2eff9).
        let link = root.appending(path: "linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let viaLink = try RigDraft(template: draft.template, folder: link.path)
        #expect(viaLink.roleFolder(viaLink.seats[0]) == folder)
        #expect(Role.load(agentSpec: qa)?.summary == "QA agent")
        #expect(Role.load(agentSpec: qa, summary: "From the library")?.summary == "From the library")
        #expect(Role.load(agentSpec: shared) == nil, "resources only, not a role")
    }
}
