import Foundation
import RigModel
import Testing
import Yams

@testable import RigDomain

/// New role (rig builder, slice 4): reading the kernel lead's draft, checking it, and building the agent spec.
@Suite struct RoleDraftTests {
    final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "roledraft-\(UUID().uuidString)")
        deinit { try? FileManager.default.removeItem(at: url) }

        func write(_ path: String, _ text: String) throws {
            let file = url.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    static let agent = """
        name: migration-reviewer
        description: Checks every schema migration is reversible and safe on live data.
        defaults:
          runtime: codex
          model: gpt-5.5
          effort: high
        """
    static let guidance = "# Role: Migration reviewer\n\nReview each migration before it merges.\n"
    static let skills = """
        [{"id": "systematic-debugging", "why": "Finds the cause first"},
         {"id": "postgres-locks", "why": "Matches database"},
         {"id": "systematic-debugging", "why": "again"}]
        """

    /// A shared pool and a project skill, as `availableSkills` finds them.
    static func pool(_ folder: Folder) throws -> (shared: URL, project: URL, available: [SkillChoice]) {
        try folder.write(
            "shared/agent.yaml",
            "name: shared\nresources:\n  skills:\n    - id: systematic-debugging\n      path: skills/systematic-debugging\n"
        )
        try folder.write("shared/skills/systematic-debugging/SKILL.md", "---\ndescription: Debug it\n---\n")
        try folder.write("project/.claude/skills/migration-safety/SKILL.md", "---\ndescription: Ours\n---\n")
        let shared = folder.url.appending(path: "shared")
        let project = folder.url.appending(path: "project")
        return (shared, project, RoleDraft.availableSkills(shared: shared, project: project, catalog: nil))
    }

    @Test func aGoodDraftReadsBack() throws {
        let folder = Folder()
        try folder.write(RoleDraft.Files.agent, Self.agent)
        try folder.write(RoleDraft.Files.guidance, Self.guidance)
        try folder.write(RoleDraft.Files.skills, Self.skills)
        let draft = try RoleDraft.read(from: folder.url)
        #expect(draft.name == "migration-reviewer")
        #expect(draft.summary == "Checks every schema migration is reversible and safe on live data.")
        #expect(draft.guidance == Self.guidance)
        #expect(draft.runtime == "codex")
        #expect(draft.model == "gpt-5.5")
        #expect(draft.effort == "high")
        #expect(draft.skills.map(\.id) == ["systematic-debugging", "postgres-locks"], "a repeat is dropped")
        #expect(draft.problems(roles: ["qa"], taken: []).isEmpty)
    }

    @Test func aMissingOrMalformedFileIsAFailure() throws {
        let folder = Folder()
        try folder.write(RoleDraft.Files.agent, Self.agent)
        try folder.write(RoleDraft.Files.guidance, Self.guidance)
        #expect(throws: RoleDraft.Failure.missing(RoleDraft.Files.skills)) { try RoleDraft.read(from: folder.url) }
        try folder.write(RoleDraft.Files.skills, "{\"id\": 1}")
        #expect(throws: RoleDraft.Failure.self) { try RoleDraft.read(from: folder.url) }
        try folder.write(RoleDraft.Files.skills, "[]")
        try folder.write(RoleDraft.Files.agent, "just a line")
        #expect(throws: RoleDraft.Failure.self) { try RoleDraft.read(from: folder.url) }
    }

    @Test func anUnknownRuntimeFallsBackAndEmptyValuesAreLeftOut() throws {
        let folder = Folder()
        try folder.write(RoleDraft.Files.agent, "name: x\ndescription: y\ndefaults:\n  runtime: stub\n  model: \" \"\n")
        try folder.write(RoleDraft.Files.guidance, "g")
        try folder.write(RoleDraft.Files.skills, "[]")
        let draft = try RoleDraft.read(from: folder.url)
        #expect(draft.runtime == "claude-code", "a role defaults to an agent runtime, not the test stub")
        #expect(draft.model == nil)
    }

    @Test func aSkillWithAnUnsafeIdIsNeitherOfferedNorWritten() throws {
        let folder = Folder()
        try folder.write(
            "shared/agent.yaml",
            "name: shared\nresources:\n  skills:\n    - id: tdd\n      path: skills/test-driven\n")
        try folder.write("shared/skills/test-driven/SKILL.md", "---\ndescription: Tests first\n---\n")
        try folder.write("project/.claude/skills/my skill/SKILL.md", "---\ndescription: Spaced\n---\n")
        let shared = folder.url.appending(path: "shared")
        let available = RoleDraft.availableSkills(
            shared: shared, project: folder.url.appending(path: "project"), catalog: nil)
        // The pool's declared id, not its folder's name.
        #expect(available.map(\.id) == ["tdd"])
        let draft = RoleDraft(
            name: "r", summary: "s", guidance: "g", skills: [.init(id: "tdd", why: ""), .init(id: "my skill", why: "")])
        #expect(draft.unknownSkills(available: available) == ["my skill"])
        // Even offered, an unsafe id is never a folder or a profile entry.
        var withUnsafe = draft
        withUnsafe.addSkill("../escape")
        let unsafe = SkillChoice(id: "../escape", folder: shared, source: .project)
        let files = withUnsafe.files(shared: shared, available: available + [unsafe])
        #expect(files.keys.allSatisfy { !$0.contains("..") && !$0.contains("my skill") })
        guard case .text(let yaml)? = files[RoleDraft.Files.agent] else { Issue.record("no agent.yaml"); return }
        #expect(!yaml.contains("escape"))
    }

    @Test func writingRefusesAPathOutsideTheFolder() throws {
        let folder = Folder()
        let inside = folder.url.appending(path: "role")
        #expect(throws: (any Error).self) {
            try SeatFile.write(["../outside.md": .text("x")], into: inside)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.url.appending(path: "outside.md").path))
    }

    @Test func unknownSkillsAreFlaggedAndNeverWritten() throws {
        let folder = Folder()
        let pool = try Self.pool(folder)
        var draft = RoleDraft(
            name: "migration-reviewer", summary: "s", guidance: "g",
            skills: [
                .init(id: "systematic-debugging", why: ""), .init(id: "postgres-locks", why: ""),
                .init(id: "migration-safety", why: ""),
            ])
        #expect(draft.unknownSkills(available: pool.available) == ["postgres-locks"])
        let files = draft.files(shared: pool.shared, available: pool.available)
        guard case .text(let yaml)? = files[RoleDraft.Files.agent] else { Issue.record("no agent.yaml"); return }
        let spec = try #require(try Yams.compose(yaml: yaml))
        let uses = spec["profiles"]?["default"]?["uses"]
        #expect(uses?["skills"]?.sequence?.compactMap(\.string) == ["systematic-debugging", "migration-safety"])
        // A project skill travels with the role: copied into it and declared as its own resource.
        #expect(
            files["skills/migration-safety"] == .folder(pool.project.appending(path: ".claude/skills/migration-safety"))
        )
        #expect(files["skills/systematic-debugging"] == nil, "the shared pool's comes through the import")
        #expect(spec["resources"]?["skills"]?.sequence?.first?["path"]?.string == "skills/migration-safety")
        // Unticked: left out.
        draft.skills[2].on = false
        let unticked = draft.files(shared: pool.shared, available: pool.available)
        #expect(unticked["skills/migration-safety"] == nil)
    }

    @Test func theSpecHasTheBuiltInRolesShape() throws {
        let folder = Folder()
        let pool = try Self.pool(folder)
        let draft = RoleDraft(
            name: "migration-reviewer", summary: "Checks migrations.", guidance: "# Role", runtime: "codex",
            model: "gpt-5.5", effort: "high")
        guard case .text(let yaml)? = draft.files(shared: pool.shared, available: [])[RoleDraft.Files.agent]
        else { Issue.record("no agent.yaml"); return }
        let spec = try #require(try Yams.compose(yaml: yaml))
        #expect(spec["name"]?.string == "migration-reviewer")
        #expect(spec["version"]?.string == "1.0")
        #expect(spec["description"]?.string == "Checks migrations.")
        #expect(spec["defaults"]?["runtime"]?.string == "codex")
        #expect(spec["defaults"]?["model"]?.string == "gpt-5.5")
        #expect(spec["imports"]?.sequence?.first?["ref"]?.string == "path:" + pool.shared.path(percentEncoded: false))
        // A folder URL's path ends in "/": the import is written without it, as the built-in roles' are (seen live).
        let asFolder = URL(filePath: pool.shared.path(percentEncoded: false), directoryHint: .isDirectory)
        guard case .text(let folderYAML)? = draft.files(shared: asFolder, available: [])[RoleDraft.Files.agent]
        else { Issue.record("no agent.yaml"); return }
        #expect(!folderYAML.contains("shared/\n"), "no trailing slash on the import")
        #expect(spec["profiles"]?["default"]?["uses"]?["plugins"]?.sequence?.first?.string == "shared:openrig-core")
        let startup = try #require(spec["startup"]?["files"]?.sequence?.first)
        #expect(startup["path"]?.string == RoleDraft.Files.guidance)
        #expect(startup["orientation"]?.string == "role")
        // What it writes reads back as the same draft, so Draft Again and a saved role agree.
        try draft.write(into: folder.url.appending(path: "out"), shared: pool.shared, available: [])
        try folder.write("out/" + RoleDraft.Files.skills, "[]")
        let back = try RoleDraft.read(from: folder.url.appending(path: "out"))
        #expect(back.name == draft.name && back.summary == draft.summary && back.model == draft.model)
        #expect(back.guidance == "# Role\n")
    }

    @Test func onlyACleanValidReportLetsSaveGoOn() {
        #expect(RoleDraft.validation(stdout: #"{"valid":true,"errors":[]}"#, status: 0) == .valid)
        #expect(
            RoleDraft.validation(stdout: #"{"valid":false,"errors":["name is required"]}"#, status: 1)
                == .invalid(["name is required"]))
        #expect(RoleDraft.validation(stdout: #"{"valid":true}"#, status: 1) == .noAnswer)
        #expect(RoleDraft.validation(stdout: #"{"valid":false}"#, status: 1) == .noAnswer)
        #expect(RoleDraft.validation(stdout: "Daemon not running", status: 1) == .noAnswer)
        #expect(RoleDraft.validation(stdout: "", status: 0) == .noAnswer)
    }

    @Test func badNamesAndClashesAreRefused() {
        #expect(RoleDraft.nameProblem("", roles: [], taken: []) == "Name the role.")
        #expect(RoleDraft.nameProblem("Migration Reviewer", roles: [], taken: []) != nil)
        #expect(RoleDraft.nameProblem("migration_reviewer", roles: [], taken: []) != nil)
        #expect(
            RoleDraft.nameProblem("qa", roles: ["qa"], taken: [])
                == "A role named qa already exists. Pick another name.")
        #expect(RoleDraft.nameProblem("payments", roles: [], taken: ["payments"])?.contains("folder") == true)
        #expect(RoleDraft.nameProblem("migration-reviewer", roles: ["qa"], taken: ["payments"]) == nil)
        let draft = RoleDraft(name: "qa", summary: " ", guidance: "")
        #expect(
            draft.problems(roles: ["qa"], taken: []) == [
                "A role named qa already exists. Pick another name.", "Add a summary.", "Add the guidance.",
            ])
    }

    @Test func theAskNamesTheFilesAndTheRealSkills() throws {
        let folder = Folder()
        let pool = try Self.pool(folder)
        let ask = RoleDraft.ask(
            line: "Reviews database migrations", project: "/code/app", folder: "/tmp/x", skills: pool.available)
        for needle in [
            "Reviews database migrations", "/code/app", "/tmp/x", "agent.yaml", "guidance/role.md", "skills.json",
            "READY", "- systematic-debugging (OpenRig): Debug it", "- migration-safety (Project): Ours",
        ] {
            #expect(ask.contains(needle), "\(needle)")
        }
    }
}

/// The ask to the kernel's lead (review and QA of ffde632: an open ask was dropped without being closed).
@Suite struct RoleAskTests {
    @Test func anOpenAskIsWithdrawnOnce() {
        var ask = RoleAsk(row: "qitem-1")
        #expect(ask.withdraw() == "qitem-1", "Draft Again or the sheet closing closes it")
        #expect(ask.withdraw() == nil, "a second withdraw closes nothing")
    }

    @Test func aRequestMadeAfterCancelIsHandedBackToClose() {
        // Cancel ran while `rig queue create` was still running, so it found no row to withdraw.
        var ask = RoleAsk()
        #expect(ask.withdraw() == nil)
        #expect(ask.adopt(RoleAsk(row: "q-late"), canceled: true) == "q-late")
        #expect(ask.row == nil, "a canceled request is never followed")
        #expect(ask.adopt(RoleAsk(row: "q-1"), canceled: false) == nil)
        #expect(ask.row == "q-1")
    }

    @Test func anAnsweredAskHasNothingToWithdraw() {
        var ask = RoleAsk(row: "qitem-1")
        ask.answered()
        #expect(ask.withdraw() == nil)
        var none = RoleAsk()
        #expect(none.withdraw() == nil)
    }

    @Test func theRowComesFromCreatesJSON() {
        #expect(
            RoleAsk.created(from: #"{"qitemId":"qitem-20261126-abc","state":"pending"}"#)?.row == "qitem-20261126-abc")
        #expect(RoleAsk.created(from: "Created qitem-1") == nil, "no JSON id: the sheet says it can't follow the ask")
    }

    @Test func anyStateButOpenIsClosed() {
        for open in ["pending", "in-progress", "blocked"] { #expect(!RoleAsk.isClosed(state: open)) }
        for closed in ["done", "handed-off", "canceled"] { #expect(RoleAsk.isClosed(state: closed)) }
    }

    @Test func aPickedSkillIsAddedTickedOnce() {
        var draft = RoleDraft(
            name: "r", summary: "s", guidance: "g", skills: [.init(id: "tdd", why: "Tests first", on: false)])
        draft.addSkill("tdd")
        draft.addSkill("postgres-locks")
        draft.addSkill("postgres-locks")
        #expect(draft.skills.map(\.id) == ["tdd", "postgres-locks"])
        #expect(draft.skills.allSatisfy { $0.on })
        #expect(draft.skills[0].why == "Tests first")
    }

    @Test func aRuntimeChangeKeepsOnlyWhatItLists() {
        let codex = ModelChoices(
            models: [.init(id: "gpt-5.5", label: "GPT-5.5", efforts: ["low", "high"])], efforts: ["low", "high"])
        let claude = ModelChoices(models: [.init(id: "opus", label: "Opus")], efforts: ["low", "high", "xhigh"])
        var draft = RoleDraft(
            name: "r", summary: "s", guidance: "g", runtime: "codex", model: "gpt-5.5", effort: "high")
        draft.setRuntime("claude-code", models: claude)
        #expect(draft.runtime == "claude-code")
        #expect(draft.model == nil)
        #expect(draft.effort == "high")
        draft.setModel("opus", models: claude)
        draft.effort = "xhigh"
        draft.setRuntime("codex", models: codex)
        #expect(draft.model == nil)
        #expect(draft.effort == nil)
        draft.effort = "hgih"
        draft.setModel("gpt-5.5", models: codex)
        #expect(draft.effort == nil)
    }

    @Test func theRequestSaysWhereItIsInPlainWords() {
        #expect(RoleAsk.progress(state: nil) == "sending the request to the kernel's lead")
        #expect(RoleAsk.progress(state: "pending") == "waiting for the kernel's lead to pick it up")
        #expect(RoleAsk.progress(state: "in-progress") == "picked up by the kernel's lead")
        #expect(RoleAsk.progress(state: "done") == "the kernel's lead closed the request")
        #expect(
            RoleAsk.refusal("Too vague") == "The kernel's lead didn't draft the role: Too vague. Change the request "
                + "and Draft Again.")
        #expect(RoleAsk.refusal("Too vague!").contains("Too vague! Change"))
        #expect(RoleAsk.refusal(" ").hasPrefix("The kernel's lead didn't draft the role. Change"))
        #expect(RoleAsk.elapsed(5) == "0:05")
        #expect(RoleAsk.elapsed(80) == "1:20")
        #expect(RoleAsk.elapsed(600) == "10:00")
        #expect(RoleAsk.elapsed(-3) == "0:00")
    }

    @Test func theKernelSaysWhetherDraftingCanStart() {
        let running = RigSummary(id: "k", name: "kernel", status: .running, nodeCount: 3, runningCount: 3)
        let stopped = RigSummary(id: "k", name: "kernel", status: .stopped, nodeCount: 3, runningCount: 0)
        #expect(DraftingKernel(running, starting: false) == .running)
        #expect(DraftingKernel(stopped, starting: false) == .stopped)
        #expect(DraftingKernel(stopped, starting: true) == .starting)
        #expect(DraftingKernel(nil, starting: false) == .missing)
        var archived = stopped
        archived.isArchived = true
        #expect(DraftingKernel(archived, starting: false) == .missing)
        #expect(DraftingKernel.running.notice == nil && DraftingKernel.running.unavailable == nil)
        #expect(DraftingKernel.stopped.notice == "Drafting needs the kernel rig running.")
        // A stopped kernel keeps the link: the panel is where it can be started.
        #expect(DraftingKernel.stopped.unavailable == nil)
        #expect(DraftingKernel.missing.unavailable != nil)
    }
}
