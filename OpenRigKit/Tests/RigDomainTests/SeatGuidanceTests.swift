import Foundation
import Testing
import Yams

@testable import RigDomain

/// A copy of the shipped layout: a template under daemon/specs/rigs, its roles under daemon/specs/agents importing
/// the shared skill pool, OpenRig's assets, and a project with its own CLAUDE.md and a skill. A class, so each test's
/// tree is removed when it ends.
@Suite final class SeatGuidanceTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "seatguidance-\(UUID().uuidString)")
    var specs: URL { root.appending(path: "cli/daemon/specs") }
    var templateFolder: URL { specs.appending(path: "rigs/launch/starter") }
    var project: URL { root.appending(path: "project") }

    static let template = """
        version: "0.2"
        name: starter
        culture_file: CULTURE.md
        pods:
          - id: dev
            label: Project
            startup:
              files:
                - path: guidance/pod.md
            members:
              - id: build
                agent_ref: "local:../../../agents/development/implementer"
                runtime: claude-code
                profile: default
                cwd: "."
                startup:
                  files:
                    - path: guidance/lead-first-move.md
                      delivery_hint: send_text
                      required: true
              - id: review
                agent_ref: "local:../../../agents/development/implementer"
                runtime: codex
                profile: default
                cwd: "."
        edges: []
        """

    deinit { try? FileManager.default.removeItem(at: root) }

    init() throws {
        func write(_ path: String, _ text: String, in base: URL) throws {
            let url = base.appending(path: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write("rig.yaml", Self.template, in: templateFolder)
        try write("CULTURE.md", "# Culture\n", in: templateFolder)
        try write("guidance/pod.md", "pod\n", in: templateFolder)
        try write("guidance/lead-first-move.md", "first\n", in: templateFolder)
        try write(
            "agents/development/implementer/agent.yaml",
            """
            name: implementer
            description: Implementation agent
            imports:
              - ref: local:../../shared
            profiles:
              default:
                uses:
                  skills: [systematic-debugging, shared:development-team]
            startup:
              files:
                - path: guidance/role.md
                  orientation: role
                  delivery_hint: send_text
            """, in: specs)
        try write("agents/development/implementer/guidance/role.md", "# Role\n", in: specs)
        try write(
            "agents/shared/agent.yaml",
            """
            name: shared
            resources:
              skills:
                - id: test-driven-development
                  path: skills/process/test-driven-development
                - id: systematic-debugging
                  path: skills/process/systematic-debugging
                - id: development-team
                  path: skills/pods/development-team
            """, in: specs)
        for skill in ["process/test-driven-development", "process/systematic-debugging", "pods/development-team"] {
            try write(
                "agents/shared/skills/\(skill)/SKILL.md", "---\nname: x\ndescription: Does \(skill)\n---\n# Skill\n",
                in: specs)
        }
        try write("agents/shared/skills/process/test-driven-development/references/a.md", "ref\n", in: specs)
        try write("cli/daemon/assets/guidance/CULTURE-default.md", "default\n", in: root)
        try write("CLAUDE.md", "# Project\n", in: project)
        try write(".claude/skills/house-style/SKILL.md", "---\ndescription: House style\n---\n", in: project)
    }

    func draft() throws -> RigDraft { try RigDraft(template: Self.template, folder: templateFolder.path) }
    var assets: URL? { RigDraft.assets(besideShippedSpec: templateFolder.appending(path: "rig.yaml").path) }

    @Test func layersFollowOpenRigsStartupOrder() throws {
        let draft = try draft()
        let build = try #require(draft.seats.first { $0.member == "build" })
        let layers = draft.guidance(for: build, project: project, assets: assets)
        #expect(layers.map(\.kind) == [.project, .role, .culture, .pod, .seat, .notes, .openRig])
        #expect(layers.filter(\.isEditable).map(\.kind) == [.notes])
        let byKind = Dictionary(uniqueKeysWithValues: layers.map { ($0.kind, $0) })
        #expect(byKind[.project]?.files.map(\.path) == ["CLAUDE.md"])
        #expect(byKind[.role]?.files.map(\.delivery) == [.sent], "the role file is sent, so pod-mates keep their own")
        #expect(byKind[.role]?.what == "Shared by every implementer seat")
        #expect(byKind[.role]?.fileSummary == "guidance/role.md")
        #expect(byKind[.role]?.about == "Implementation agent")
        #expect(
            byKind[.culture]?.files.map(\.path) == ["CULTURE-default.md", "CULTURE.md"], "OpenRig's, then the rig's")
        #expect(byKind[.culture]?.files.map(\.delivery) == [.merged(into: "CLAUDE.md"), .merged(into: "CLAUDE.md")])
        #expect(byKind[.culture]?.files.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) } == true)
        #expect(byKind[.pod]?.files.map(\.delivery) == [.merged(into: "CLAUDE.md")])
        #expect(byKind[.seat]?.files.map(\.path) == ["guidance/lead-first-move.md"])
        #expect(byKind[.notes]?.files.map(\.delivery) == [.sent])
        #expect(byKind[.openRig]?.files.first?.url.path.hasSuffix("daemon/assets/guidance/openrig-start.md") == true)
        #expect(
            byKind[.openRig]?.files.map(\.delivery) == Array(repeating: .merged(into: "CLAUDE.md"), count: 4),
            "resolveStartup merges OpenRig's start files")
    }

    @Test func aCodexSeatMergesIntoAgentsMd() throws {
        let draft = try draft()
        let review = try #require(draft.seats.first { $0.member == "review" })
        let layers = draft.guidance(for: review, project: project, assets: nil)
        #expect(layers.map(\.kind) == [.project, .role, .culture, .pod, .notes], "no member files; no assets known")
        #expect(layers[0].files.isEmpty && layers[0].missing?.hasPrefix("No AGENTS.md in this project yet.") == true)
        #expect(layers[2].files.map(\.delivery) == [.merged(into: "AGENTS.md")])
    }

    /// A community harness gets no merges or skills; text files go into its first message, after the first only with
    /// `first_input`. A pi-rpc preset runs through Pi's adapter, as a built-in runtime.
    @Test func aCommunitySeatSaysWhatReachesIt() throws {
        var draft = try draft()
        draft.seats[0].runtime = "agy"
        draft.seats[0].notes = "Own the API."
        let build = draft.seats[0]
        func deliveries(_ delivery: StartupDelivery) -> [GuidanceLayer.Kind: [GuidanceFile.Delivery]] {
            let layers = draft.guidance(for: build, project: project, assets: assets, delivery: delivery)
            return Dictionary(uniqueKeysWithValues: layers.map { ($0.kind, $0.files.map(\.delivery)) })
        }
        let all = deliveries(.firstInput)
        #expect(all[.role] == [.firstMessage])
        #expect(all[.culture] == [.notPlaced, .notPlaced])
        #expect(all[.pod] == [.notPlaced], "an auto Markdown file is a merge")
        #expect(all[.seat] == [.firstMessage])
        #expect(all[.notes] == [.firstMessage])
        #expect(all[.openRig] == Array(repeating: .notPlaced, count: 4), "OpenRig's start files are merges")

        let first = deliveries(.firstFileOnly)
        #expect(first[.role] == [.firstMessage])
        #expect(first[.seat] == [.notDelivered])
        #expect(first[.notes] == [.notDelivered])
        #expect(deliveries(.unknown)[.notes] == [.firstMessageIfAllowed])

        // Nothing is sent for no notes or an empty file; the notes' detail still says where notes would go.
        var bare = build
        bare.notes = " \n"
        try Data().write(to: templateFolder.appending(path: "guidance/lead-first-move.md"))
        let empty = draft.guidance(for: bare, project: project, assets: assets, delivery: .firstInput)
        #expect(empty.first { $0.kind == .seat }?.files.map(\.delivery) == [.nothingToSend])
        let notesLayer = try #require(empty.first { $0.kind == .notes })
        #expect(notesLayer.files.map(\.delivery) == [.nothingToSend])
        #expect(notesLayer.detail?.hasPrefix("No notes yet, so nothing is sent. Notes written here go in") == true)
        let unsent = draft.guidance(for: bare, project: project, assets: assets, delivery: .firstFileOnly)
        #expect(unsent.first { $0.kind == .notes }?.files.map(\.delivery) == [.notDelivered], "would not be sent")
        try "first\n".write(
            to: templateFolder.appending(path: "guidance/lead-first-move.md"), atomically: true, encoding: .utf8)

        let layers = draft.guidance(for: build, project: project, assets: assets, delivery: .firstFileOnly)
        let projectLayer = try #require(layers.first)
        #expect(projectLayer.missing?.contains("doesn't create one") == true)
        #expect(layers.allSatisfy { !"\($0.detail ?? "") \($0.missing ?? "")".contains("added to") })
        #expect(layers.first { $0.kind == .notes }?.detail?.hasPrefix("Not delivered") == true)

        // The role file fills all but 7 bytes; lead-first-move ("first\n", 2 + 6 bytes) is one byte over, and the
        // notes after it are left out too, as the daemon keeps declared order.
        let role = specs.appending(path: "agents/development/implementer/guidance/role.md")
        try Data(repeating: 0x61, count: RigDraft.firstInputRoom - 2 - 7).write(to: role)
        draft.seats[0].notes = "x"
        let full = draft.guidance(for: draft.seats[0], project: project, assets: assets, delivery: .firstInput)
        let byKind = Dictionary(uniqueKeysWithValues: full.map { ($0.kind, $0) })
        #expect(byKind[.role]?.files.map(\.delivery) == [.firstMessage])
        #expect(byKind[.seat]?.files.map(\.delivery) == [.overBudget])
        #expect(byKind[.notes]?.files.map(\.delivery) == [.overBudget])
        #expect(byKind[.notes]?.detail?.contains("fill the build seat's first message") == true)
        try Data(repeating: 0x61, count: RigDraft.firstInputRoom - 2 - 8).write(to: role)
        let fits = draft.guidance(for: draft.seats[0], project: project, assets: assets, delivery: .firstInput)
        #expect(fits.first { $0.kind == .seat }?.files.map(\.delivery) == [.firstMessage], "exactly full fits")

        #expect(StartupDelivery.preset(yaml: "name: agy\ncommand: agy\nfirst_input: true\n") == .firstInput)
        #expect(StartupDelivery.preset(yaml: "name: agy\ncommand: agy\n") == .firstFileOnly)
        #expect(StartupDelivery.preset(yaml: "name: omo\ncommand: omo\nprotocol: pi-rpc\n") == .builtIn)
        #expect(StartupDelivery.preset(yaml: nil) == .unknown)
    }

    @Test func autoDeliveryIsResolvedAsOpenRigDoes() {
        #expect(RigDraft.delivery("auto", path: "guidance/role.md", orientation: nil, into: "C") == .sent)
        #expect(RigDraft.delivery("auto", path: "x/notes.md", orientation: "role", into: "C") == .sent)
        #expect(RigDraft.delivery("auto", path: "skills/a/SKILL.md", orientation: nil, into: "C") == .skill)
        #expect(RigDraft.delivery("auto", path: "CULTURE.md", orientation: nil, into: "C") == .merged(into: "C"))
        #expect(RigDraft.delivery("auto", path: "boot.txt", orientation: nil, into: "C") == .sent)
        #expect(
            RigDraft.delivery("guidance_merge", path: "boot.txt", orientation: nil, into: "C") == .merged(into: "C"))
        #expect(
            RigDraft.assets(besideShippedSpec: "/x/cli/daemon/specs/rigs/a/rig.yaml")?.path == "/x/cli/daemon/assets")
        #expect(RigDraft.assets(besideShippedSpec: "/Users/me/.openrig/specs/rig.yaml") == nil)
    }

    @Test func skillChoicesComeFromTheRolesPoolsAndTheProject() throws {
        let draft = try draft()
        let build = try #require(draft.seats.first { $0.member == "build" })
        #expect(draft.roleSkills(build) == ["systematic-debugging", "development-team"])
        let choices = draft.skillChoices(for: build, project: project, catalog: root.appending(path: "no-catalog"))
        #expect(choices.map(\.id) == ["test-driven-development", "house-style"], "the role's own are left out")
        #expect(choices.map(\.source) == [.openRig, .project])
        #expect(choices.first?.summary == "Does process/test-driven-development")
    }

    /// A pool names a skill by its declared id, which can differ from its folder; the role's `uses.skills` uses it.
    @Test func aPoolSkillIsNamedByItsDeclaredID() throws {
        try """
        name: shared
        resources:
          skills:
            - id: test-driven-development
              path: skills/process/test-driven-development
            - id: debugging
              path: skills/process/systematic-debugging
            - id: development-team
              path: skills/pods/development-team
        """.write(to: specs.appending(path: "agents/shared/agent.yaml"), atomically: true, encoding: .utf8)
        let role = specs.appending(path: "agents/development/implementer/agent.yaml")
        try String(contentsOf: role, encoding: .utf8)
            .replacingOccurrences(of: "[systematic-debugging,", with: "[debugging,")
            .write(to: role, atomically: true, encoding: .utf8)
        let draft = try draft()
        let build = try #require(draft.seats.first { $0.member == "build" })
        #expect(draft.roleSkills(build) == ["debugging", "development-team"])
        let choices = draft.skillChoices(for: build, project: nil, catalog: nil)
        #expect(choices.map(\.id) == ["test-driven-development"], "the role's own debugging isn't offered again")
        #expect(draft.roleSkillSummaries(build)["debugging"] == "Does process/systematic-debugging")
    }

    /// A pool's id becomes a folder name, so only one safe name is taken; anything else falls back to the skill's
    /// folder. A skill whose name isn't safe ("my skill", a folder's) isn't written, so a save never keeps what a
    /// reload can't read back.
    @Test(arguments: ["../x", "a/b", "..", "", "my skill"])
    func anUnsafeSkillIDIsNotAPath(_ id: String) throws {
        let dir = specs.appending(path: "agents/shared/skills/process/test-driven-development")
        #expect(!RigDraft.isSafeName(id))
        #expect(RigDraft.skill(at: dir, source: .openRig, id: id)?.id == "test-driven-development")
        var draft = try draft()
        #expect(RigDraft.skillPath(id, for: draft.seats[0]) == nil)
        draft.seats[0].addedSkills = [SkillChoice(id: id, folder: dir, source: .openRig)]
        #expect(draft.seatFiles.isEmpty)
        let unsafe = root.appending(path: "unsafe")
        #expect {
            try draft.writeSeatFiles(into: unsafe)
        } throws: { error in
            (error as? SeatFileFailure)?.message.contains("a skill's name can only use letters, digits") == true
        }
        #expect(!FileManager.default.fileExists(atPath: unsafe.path), "nothing written")
        let spec = try #require(try Yams.compose(yaml: draft.yaml()))
        let files = spec["pods"]?[0]?["members"]?[0]?["startup"]?["files"]?.sequence ?? []
        #expect(files.map { $0["path"]?.string } == ["guidance/lead-first-move.md"])
    }

    @Test func aSafeSkillIDIsTheFolderName() throws {
        let dir = specs.appending(path: "agents/shared/skills/process/test-driven-development")
        #expect(RigDraft.isSafeName("tdd_2.v-1"))
        #expect(RigDraft.skill(at: dir, source: .openRig, id: "tdd")?.id == "tdd")
        let seat = try draft().seats[0]
        #expect(RigDraft.skillPath("tdd", for: seat) == "seat-skills/dev.build/tdd")
    }

    @Test func notesAndAddedSkillsGoToThatSeatOnly() throws {
        var draft = try draft()
        let tdd = try #require(
            draft.skillChoices(for: draft.seats[0], project: nil, catalog: nil).first {
                $0.id == "test-driven-development"
            })
        draft.seats[0].notes = "  You own the API.  \n"
        draft.seats[0].addedSkills = [tdd]
        let spec = try #require(try Yams.compose(yaml: draft.yaml()))
        let members = try #require(spec["pods"]?[0]?["members"]?.sequence)
        let files = try #require(members[0]["startup"]?["files"]?.sequence)
        #expect(
            files.map { $0["path"]?.string } == [
                "guidance/lead-first-move.md", "seat-notes/dev.build.md",
                "seat-skills/dev.build/test-driven-development/SKILL.md",
            ])
        #expect(files.map { $0["delivery_hint"]?.string } == ["send_text", "send_text", "skill_install"])
        #expect(files[1]["required"]?.bool == true)
        #expect(members[1]["startup"] == nil, "the other seat is unchanged")
        #expect(try draft.yaml().contains("required: true"))

        #expect(
            draft.seatFiles == [
                "seat-notes/dev.build.md": .text("You own the API.\n"),
                "seat-skills/dev.build/test-driven-development": .folder(tdd.folder),
            ])
        let out = root(appending: "out")
        try FileManager.default.createDirectory(
            at: out.appending(path: "seat-skills/stale"), withIntermediateDirectories: true)
        try draft.writeSeatFiles(into: out)
        #expect(
            try String(contentsOf: out.appending(path: "seat-notes/dev.build.md"), encoding: .utf8)
                == "You own the API.\n")
        let copied = out.appending(path: "seat-skills/dev.build/test-driven-development")
        #expect(FileManager.default.fileExists(atPath: copied.appending(path: "SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: copied.appending(path: "references/a.md").path))
        #expect(
            !FileManager.default.fileExists(atPath: out.appending(path: "seat-skills/stale").path), "a removed one goes"
        )
    }

    /// A spec New Rig saved, picked as a template: its notes and skills are the draft's again, written once.
    @Test func aSavedSpecsNotesAndSkillsComeBackOnce() throws {
        var first = try draft()
        let tdd = try #require(
            first.skillChoices(for: first.seats[0], project: nil, catalog: nil).first {
                $0.id == "test-driven-development"
            })
        first.seats[0].notes = "Own the API."
        first.seats[0].addedSkills = [tdd]
        let saved = root.appending(path: "library/pay")
        try first.writeSeatFiles(into: saved)
        let again = try RigDraft(template: try first.yaml(), folder: saved.path)
        #expect(again.seats[0].notes == "Own the API.")
        #expect(again.seats[0].addedSkills.map(\.id) == ["test-driven-development"])
        #expect(again.seats[0].addedSkills.first?.source == .rigSpec)
        #expect(again.seats[0].addedSkills.first?.summary == "Does process/test-driven-development")
        #expect(again.seats[1].notes.isEmpty && again.seats[1].addedSkills.isEmpty)
        #expect(!again.hasSeatEdits, "as saved")
        func paths(_ draft: RigDraft) throws -> [String?] {
            let spec = try #require(try Yams.compose(yaml: draft.yaml()))
            return (spec["pods"]?[0]?["members"]?[0]?["startup"]?["files"]?.sequence ?? []).map { $0["path"]?.string }
        }
        #expect(
            try paths(again) == [
                "guidance/lead-first-move.md", "seat-notes/dev.build.md",
                "seat-skills/dev.build/test-driven-development/SKILL.md",
            ])
        var cleared = again
        cleared.seats[0].notes = ""
        cleared.seats[0].addedSkills = []
        #expect(try paths(cleared) == ["guidance/lead-first-move.md"], "removed ones go")
        let layers = again.guidance(for: again.seats[0], project: project, assets: nil)
        #expect(layers.first { $0.kind == .seat }?.files.map(\.path) == ["guidance/lead-first-move.md"])
        let restaged = root.appending(path: "restaged")
        try again.writeSeatFiles(into: restaged)
        #expect(
            FileManager.default.fileExists(
                atPath: restaged.appending(path: "seat-skills/dev.build/test-driven-development/SKILL.md").path))
    }

    @Test func aPreviewReadsABoundedPrefix() throws {
        let fm = FileManager.default
        let dir = root.appending(path: "previews")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(FilePreview.read(dir.appending(path: "none.md")) == .missing)
        let long = dir.appending(path: "long.md")
        try (1...40).map { "line \($0)" }.joined(separator: "\n").write(to: long, atomically: true, encoding: .utf8)
        #expect(FilePreview.read(long, lines: 2) == .text("line 1\nline 2"))
        #expect(FilePreview.read(long, bytes: 9) == .text("line 1\nli"), "only the first bytes are read")
        #expect(FilePreview.read(long, lines: -1) == .text(""), "a negative limit reads nothing")
        #expect(FilePreview.read(long, bytes: -1) == .text(""))
        #expect(FilePreview.read(long, lines: 0, bytes: 0) == .text(""))
        let binary = dir.appending(path: "logo.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE, 0x00, 0xC3]).write(to: binary)
        #expect(FilePreview.read(binary) == .notText)
        #expect(FilePreview.read(binary).exists, "there, so it can still be opened")
        let accented = dir.appending(path: "café.md")
        try "café".write(to: accented, atomically: true, encoding: .utf8)
        #expect(FilePreview.read(accented, bytes: 4) == .text("caf"), "a cut through é drops it")
        let empty = dir.appending(path: "empty.md")
        try Data().write(to: empty)
        #expect(FilePreview.read(empty) == .text(""))
    }

    /// A read that fails (a disk error, a file revoked while open) isn't shown as an empty file.
    @Test func aFailedReadIsNotAnEmptyFile() throws {
        let file = root.appending(path: "previews-failed/notes.md")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "Notes.".write(to: file, atomically: true, encoding: .utf8)
        #expect(FilePreview.read(file, lines: 12, bytes: 64) { _, _ in throw CocoaError(.fileReadUnknown) } == .notText)
        #expect(FilePreview.read(file, lines: 12, bytes: 64) { _, _ in nil } == .text(""), "nil is the end")
    }

    /// A saved spec's seat file paths are untrusted: one that leaves the seat's own notes file or skills folder,
    /// by "../", an absolute path or a link, isn't read as notes or a skill and stays an ordinary startup file.
    @Test func seatFilesThatLeaveTheirFolderAreIgnored() throws {
        let fm = FileManager.default
        let saved = root.appending(path: "library/evil")
        try fm.createDirectory(at: saved.appending(path: "seat-notes"), withIntermediateDirectories: true)
        try fm.createDirectory(at: saved.appending(path: "seat-skills/dev.build"), withIntermediateDirectories: true)
        try fm.createDirectory(at: saved.appending(path: "seat-skills/dev.review"), withIntermediateDirectories: true)
        let outside = root.appending(path: "outside.md")
        try "secret\n".write(to: outside, atomically: true, encoding: .utf8)
        try "secret\n".write(to: saved.appending(path: "outside.md"), atomically: true, encoding: .utf8)
        // build's notes link outside; review's skill folder links to the project's skill.
        try fm.createSymbolicLink(
            at: saved.appending(path: "seat-notes/dev.build.md"), withDestinationURL: outside)
        try fm.createSymbolicLink(
            at: saved.appending(path: "seat-skills/dev.review/house"),
            withDestinationURL: project.appending(path: ".claude/skills/house-style"))
        let entries = [
            "seat-notes/../outside.md", outside.path, "seat-notes/dev.build.md",
            "seat-skills/dev.build/../../outside.md/SKILL.md",
        ]
        let yaml = """
            version: "0.2"
            name: evil
            pods:
              - id: dev
                label: Dev
                members:
                  - id: build
                    agent_ref: "builtin:terminal"
                    runtime: stub
                    startup:
                      files:
            \(entries.map { "              - path: \"\($0)\"" }.joined(separator: "\n"))
                  - id: review
                    agent_ref: "builtin:terminal"
                    runtime: stub
                    startup:
                      files:
                        - path: seat-skills/dev.review/house/SKILL.md
            edges: []
            """
        let draft = try RigDraft(template: yaml, folder: saved.path)
        #expect(draft.seats.map(\.notes) == ["", ""])
        #expect(draft.seats.map(\.addedSkills.count) == [0, 0])
        let spec = try #require(try Yams.compose(yaml: draft.yaml()))
        let members = try #require(spec["pods"]?[0]?["members"]?.sequence)
        #expect(members[0]["startup"]?["files"]?.sequence?.map { $0["path"]?.string } == entries, "kept as written")
        #expect(members[1]["startup"]?["files"]?.sequence?.count == 1)
    }

    @Test func blankNotesAddNothing() throws {
        var draft = try draft()
        draft.seats[1].notes = " \n "
        #expect(draft.seatFiles.isEmpty)
        let spec = try #require(try Yams.compose(yaml: draft.yaml()))
        #expect(spec["pods"]?[0]?["members"]?[1]?["startup"] == nil)
    }

    /// A project's skill is often a relative link into another folder; the spec gets the files, not the link.
    @Test func aLinkedSkillIsCopiedAsItsTarget() throws {
        let fm = FileManager.default
        let real = root.appending(path: "packages/real")
        try fm.createDirectory(at: real.appending(path: "linked"), withIntermediateDirectories: true)
        try "---\ndescription: Linked\n---\n".write(
            to: real.appending(path: "linked/SKILL.md"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: real.appending(path: "inner"), withIntermediateDirectories: true)
        try "inner\n".write(to: real.appending(path: "shared.md"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            atPath: real.appending(path: "inner/SKILL.md").path, withDestinationPath: "../shared.md")
        let skills = project.appending(path: ".claude/skills")
        try fm.createSymbolicLink(
            atPath: skills.appending(path: "linked").path, withDestinationPath: "../../../packages/real/linked")
        try fm.createSymbolicLink(
            atPath: skills.appending(path: "inner").path, withDestinationPath: "../../../packages/real/inner")

        var draft = try draft()
        let choices = draft.skillChoices(for: draft.seats[0], project: project, catalog: nil)
        draft.seats[0].addedSkills = choices.filter { ["linked", "inner"].contains($0.id) }
        #expect(draft.seats[0].addedSkills.count == 2)
        let out = root.appending(path: "linked-out")
        try draft.writeSeatFiles(into: out)
        for (id, text) in [("linked", "---\ndescription: Linked\n---\n"), ("inner", "inner\n")] {
            let file = out.appending(path: "seat-skills/dev.build/\(id)/SKILL.md")
            #expect((try? fm.destinationOfSymbolicLink(atPath: file.deletingLastPathComponent().path)) == nil)
            #expect((try? fm.destinationOfSymbolicLink(atPath: file.path)) == nil)
            #expect(try String(contentsOf: file, encoding: .utf8) == text)
        }
    }

    /// Two seats adding different skills that share a name each keep their own.
    @Test func sameNamedSkillsOnTwoSeatsDontCollide() throws {
        var draft = try draft()
        let mine = SkillChoice(
            id: "house", folder: project.appending(path: ".claude/skills/house-style"), source: .project)
        let theirs = SkillChoice(
            id: "house",
            folder: specs.appending(path: "agents/shared/skills/process/systematic-debugging"), source: .library)
        draft.seats[0].addedSkills = [mine]
        draft.seats[1].addedSkills = [theirs]
        #expect(Set(draft.seatFiles.keys) == ["seat-skills/dev.build/house", "seat-skills/dev.review/house"])
        let out = root.appending(path: "same-out")
        try draft.writeSeatFiles(into: out)
        let a = try String(contentsOf: out.appending(path: "seat-skills/dev.build/house/SKILL.md"), encoding: .utf8)
        let b = try String(contentsOf: out.appending(path: "seat-skills/dev.review/house/SKILL.md"), encoding: .utf8)
        #expect(a.contains("House style") && b.contains("systematic-debugging"))
    }

    @Test func aRowSaysWhatTheDetailAdds() throws {
        var seat = try #require(try draft().seats.first)
        #expect(seat.extras == nil)
        seat.notes = " \n"
        #expect(seat.extras == nil, "blank notes aren't notes")
        seat.notes = "Own the API."
        #expect(seat.extras == "has notes")
        let skill = SkillChoice(id: "a", folder: URL(filePath: "/s/a"), source: .library)
        seat.addedSkills = [skill]
        #expect(seat.extras == "has notes · +1 skill")
        seat.notes = ""
        seat.addedSkills = [skill, SkillChoice(id: "b", folder: URL(filePath: "/s/b"), source: .library)]
        #expect(seat.extras == "+2 skills")
        seat.runtime = Runtime.terminal
        #expect(seat.extras == "+2 skills (unused on Terminal)")
    }

    /// A seat switched to Terminal keeps its notes and skills, but the spec doesn't ask for files a shell won't read.
    /// A seat switched to Terminal keeps its notes and skills in the spec, for switching back; OpenRig delivers no
    /// files to a shell. Saved and read back, they're still the seat's.
    @Test func aTerminalSeatKeepsItsNotesAndSkillsInTheSpec() throws {
        var draft = try draft()
        let tdd = try #require(
            draft.skillChoices(for: draft.seats[0], project: nil, catalog: nil).first {
                $0.id == "test-driven-development"
            })
        draft.seats[0].notes = "Own the API."
        draft.seats[0].addedSkills = [tdd]
        draft.seats[0].runtime = Runtime.terminal
        #expect(
            Set(draft.seatFiles.keys) == ["seat-notes/dev.build.md", "seat-skills/dev.build/test-driven-development"])
        let spec = try #require(try Yams.compose(yaml: draft.yaml()))
        let member = try #require(spec["pods"]?[0]?["members"]?[0])
        #expect(member["runtime"]?.string == Runtime.terminal)
        #expect(
            member["startup"]?["files"]?.sequence?.map { $0["path"]?.string } == [
                "guidance/lead-first-move.md", "seat-notes/dev.build.md",
                "seat-skills/dev.build/test-driven-development/SKILL.md",
            ])
        let saved = root.appending(path: "library/shell")
        try draft.writeSeatFiles(into: saved)
        let again = try RigDraft(template: try draft.yaml(), folder: saved.path)
        #expect(again.seats[0].runtime == Runtime.terminal)
        #expect(again.seats[0].notes == "Own the API.")
        #expect(again.seats[0].addedSkills.map(\.id) == ["test-driven-development"])
    }

    @Test func aSkillFolderThatWentAwaySaysWhichAndWhatToDo() throws {
        var draft = try draft()
        draft.seats[0].addedSkills = [
            SkillChoice(id: "gone", folder: root.appending(path: "nowhere/gone"), source: .project)
        ]
        #expect {
            try draft.writeSeatFiles(into: root.appending(path: "gone-out"))
        } throws: { error in
            guard let failure = error as? SeatFileFailure else { return false }
            return failure.seat == "build" && failure.skill == "gone"
                && failure.message.hasPrefix("Couldn't copy the gone skill for build: ")
                && failure.message.hasSuffix("or remove the skill in build's detail, then Check Again.")
        }
    }

    /// OpenRig's installed files are shown, not opened for editing; the project's and the library's are the person's.
    @Test func openRigsInstalledFilesAreMarked() throws {
        let draft = try draft()
        let build = try #require(draft.seats.first { $0.member == "build" })
        let layers = draft.guidance(for: build, project: project, assets: assets)
        let byKind = Dictionary(uniqueKeysWithValues: layers.map { ($0.kind, $0) })
        #expect(byKind[.project]?.files.map(\.isOpenRigs) == [false])
        #expect(byKind[.role]?.files.map(\.isOpenRigs) == [true])
        #expect(byKind[.culture]?.files.map(\.isOpenRigs) == [true, true], "a built-in template's culture too")
        #expect(byKind[.openRig]?.files.allSatisfy(\.isOpenRigs) == true)
        let source = URL(filePath: "/code/openrig")
        #expect(!GuidanceFile.isShipped(source.appending(path: "packages/daemon/specs/a.md"), project: source))
        #expect(!GuidanceFile.isShipped(URL(filePath: "/Users/a/.openrig/specs/mine/rig.yaml"), project: nil))
        let cellar = URL(filePath: "/opt/homebrew/Cellar/openrig/1/daemon/assets/x.md")
        #expect(GuidanceFile.isShipped(cellar, project: nil))
    }

    @Test func aCollapsedLayerNamesItsFiles() throws {
        let draft = try draft()
        let review = try #require(draft.seats.first { $0.member == "review" })
        let layers = draft.guidance(for: review, project: project, assets: nil)
        #expect(layers[0].fileSummary == "none yet", "no AGENTS.md in the project")
        var two = layers[2]
        two.files = [
            GuidanceFile(path: "a.md", url: URL(filePath: "/a.md"), delivery: .sent),
            GuidanceFile(path: "b.md", url: URL(filePath: "/b.md"), delivery: .sent),
        ]
        #expect(two.fileSummary == "a.md +1")
    }

    @Test func roleSkillsSayWhatTheyDo() throws {
        let draft = try draft()
        let build = try #require(draft.seats.first { $0.member == "build" })
        #expect(
            draft.roleSkillSummaries(build) == [
                "systematic-debugging": "Does process/systematic-debugging",
                "development-team": "Does pods/development-team",
            ])
    }

    @Test func typingJoinsABurstUntilAOneSecondPause() {
        var burst = TypingBurst()
        // Just before midnight, so the burst crosses into the next day.
        let start = Date(timeIntervalSince1970: 1_796_083_199.5)
        let steps: [(String, TimeInterval, Bool, String)] = [
            ("dev.build", 0, false, "the first change starts a burst"),
            ("dev.build", 0.999, true, "across midnight"),
            ("dev.build", 1.999, false, "a pause of exactly 1 s starts a new one"),
            ("dev.review", 2.1, false, "another seat's notes"),
            ("dev.review", 2.0, false, "a clock that went back"),
        ]
        for (key, offset, joins, why) in steps {
            let joined = burst.joins(key, at: start + offset)
            #expect(joined == joins, Comment(rawValue: why))
        }
        burst.end()
        let afterEnd = burst.joins("dev.review", at: start + 2.05)
        #expect(!afterEnd, "after focus left")
    }

    /// A post-save launch puts the checked notes and skills over the saved spec's; one removed since goes.
    /// A spec saved with "Old." notes and a skill, and a staged copy checked since with "New." notes and none.
    private func savedAndStaged() throws -> (saved: URL, staged: URL) {
        var draft = try draft()
        let saved = root.appending(path: "saved")
        draft.seats[0].notes = "Old."
        draft.seats[0].addedSkills = [
            SkillChoice(id: "house", folder: project.appending(path: ".claude/skills/house-style"), source: .project)
        ]
        try draft.writeSeatFiles(into: saved)
        try "old: true\n".write(to: saved.appending(path: "rig.yaml"), atomically: true, encoding: .utf8)
        draft.seats[0].notes = "New."
        draft.seats[0].addedSkills = []
        let staged = root.appending(path: "staged")
        try draft.writeSeatFiles(into: staged)
        try "new: true\n".write(to: staged.appending(path: "rig.yaml"), atomically: true, encoding: .utf8)
        return (saved, staged)
    }

    /// A post-save launch puts the checked rig.yaml, notes and skills over the saved spec's; one removed since goes.
    @Test func aLaunchAfterTheSaveReplacesTheSpecAndItsSeatFiles() throws {
        let fm = FileManager.default
        let (saved, staged) = try savedAndStaged()
        try RigDraft.replaceSavedSpec(saved, from: staged)
        #expect(try String(contentsOf: saved.appending(path: "rig.yaml"), encoding: .utf8) == "new: true\n")
        #expect(try String(contentsOf: saved.appending(path: "seat-notes/dev.build.md"), encoding: .utf8) == "New.\n")
        #expect(!fm.fileExists(atPath: saved.appending(path: "seat-skills").path))
        #expect(try fm.contentsOfDirectory(atPath: saved.path).sorted() == ["rig.yaml", "seat-notes"], "no leftovers")
    }

    /// The saved spec as it was before a failed replace: rig.yaml and seat files together, and no leftovers.
    private func expectUnchanged(_ saved: URL) throws {
        let fm = FileManager.default
        #expect(try String(contentsOf: saved.appending(path: "rig.yaml"), encoding: .utf8) == "old: true\n")
        #expect(try String(contentsOf: saved.appending(path: "seat-notes/dev.build.md"), encoding: .utf8) == "Old.\n")
        #expect(fm.fileExists(atPath: saved.appending(path: "seat-skills/dev.build/house/SKILL.md").path))
        #expect(
            try fm.contentsOfDirectory(atPath: saved.path).sorted() == ["rig.yaml", "seat-notes", "seat-skills"],
            "no leftovers")
    }

    struct Injected: Error {}

    /// A copy that fails (the seat notes, after rig.yaml) leaves the saved spec as it was.
    @Test func aFailedCopyLeavesTheSavedSpecWhole() throws {
        let (saved, staged) = try savedAndStaged()
        #expect(throws: Injected.self) {
            try RigDraft.replaceSavedSpec(
                saved, from: staged,
                copy: { from, to in
                    if from.lastPathComponent == "seat-notes" { throw Injected() }
                    try FileManager.default.copyItem(at: from, to: to)
                },
                move: { try FileManager.default.moveItem(at: $0, to: $1) })
        }
        try expectUnchanged(saved)
    }

    /// A swap that fails part way (moving the new seat notes in, after rig.yaml went in) puts the old ones back.
    @Test func aFailedSwapPutsTheOldSpecBack() throws {
        let (saved, staged) = try savedAndStaged()
        #expect(throws: Injected.self) {
            try RigDraft.replaceSavedSpec(
                saved, from: staged, copy: { try FileManager.default.copyItem(at: $0, to: $1) },
                move: { from, to in
                    if to.lastPathComponent == "seat-notes" { throw Injected() }
                    try FileManager.default.moveItem(at: from, to: to)
                })
        }
        try expectUnchanged(saved)
    }

    private func root(appending path: String) -> URL { root.appending(path: path) }
}
