import Foundation
import RigModel
import Testing
import Yams

@testable import RigDomain

@Suite struct CommunityHarnessTests {
    @Test func anyRuntimeTheDaemonDoesNotShipIsACommunityHarness() {
        #expect(Runtime.isCommunity("agy"))
        #expect(Runtime.isCommunity("opencode"))
        for builtIn in ["claude-code", "codex", "pi", "omp", "omp-tui", "stub", "terminal"] {
            #expect(!Runtime.isCommunity(builtIn), "\(builtIn)")
        }
        #expect(!Runtime.isCommunity(""))
    }

    /// Shaped like the daemon's agy-plain example (rig 0.7.30), trimmed.
    @Test func aPresetThatDoesNotPassTheModelTakesNone() {
        let choices = ModelChoices.preset(
            yaml: """
                format: 1
                name: agy-plain
                command: openrig-agy-launch --model gemini-4-neon-high
                maintainer: Your name or team
                passes_model: false
                """)
        #expect(!choices.takesModel)
        #expect(!choices.takesEffort)
        #expect(choices.models.isEmpty)
    }

    @Test func passesModelDefaultsToFalse() {
        #expect(!ModelChoices.preset(yaml: "format: 1\nname: agy\n").takesModel)
    }

    @Test func aPresetThatPassesTheModelListsItsCatalog() {
        let choices = ModelChoices.preset(
            yaml: """
                format: 1
                name: cursor
                passes_model: true
                model_catalog:
                  runtime_version: "1.2.3"
                  models:
                    - id: example/model-a
                      effort_levels: [low, high]
                    - id: example/model-b
                """)
        #expect(choices.takesModel)
        #expect(choices.models.map(\.id) == ["example/model-a", "example/model-b"])
        #expect(choices.models.map(\.label) == ["example/model-a", "example/model-b"])
        // OpenRig passes no effort to a preset, so the catalog's levels aren't offered.
        #expect(!choices.takesEffort)
        #expect(choices.efforts(for: "example/model-a").isEmpty)
    }

    @Test func aPresetWithoutACatalogStillTakesATypedModel() {
        let choices = ModelChoices.preset(yaml: "format: 1\nname: cursor\npasses_model: true\n")
        #expect(choices.takesModel)
        #expect(choices.models.isEmpty)
    }

    @Test func anUnreadablePresetTakesNothing() {
        let choices = ModelChoices.preset(yaml: "passes_model: [")
        #expect(!choices.takesModel && !choices.takesEffort)
    }

    @Test func aHarnessThatTakesNoModelIgnoresTheRolesModel() {
        let none = ModelChoices(takesModel: false, takesEffort: false)
        #expect(none.roleDefault(model: "opus", runtime: "agy") == "agy default", "OpenRig doesn't pass it on")
        #expect(none.roleDefault(model: nil, runtime: "agy") == "agy default")
        let takes = ModelChoices(takesEffort: false)
        #expect(takes.roleDefault(model: "opus", runtime: "cursor") == "opus (role's model)")
    }

    @Test func addSeatWritesOnlyWhatTheHarnessTakes() throws {
        let form = AddSeatForm()
        let role = Role(name: "Implementer", summary: "", folder: "/specs/impl")
        let claude = ModelChoices(
            models: [.init(id: "opus", label: "Opus")], efforts: ["low", "high"])
        form.choose(.role(role), suggestion: ("build", "dev"), runtime: "claude-code", models: claude)
        form.setModel("opus", models: claude)
        form.effort = "high"
        #expect(form.picksModel && form.picksEffort)

        form.setRuntime("agy", models: ModelChoices(takesModel: false, takesEffort: false))
        #expect(!form.picksModel && !form.picksEffort)
        form.typesModel = true
        form.typedModel = "gemini-4-neon-high"
        #expect(form.problem(taken: []) == nil, "a model it can't pass isn't asked for")
        let seat = try #require(form.seat)
        #expect(seat.runtime == "agy")
        #expect(seat.model == nil && seat.effort == nil)

        form.setRuntime("cursor", models: ModelChoices(takesEffort: false))
        #expect(form.picksModel && !form.picksEffort)
        #expect(form.seat?.model == "gemini-4-neon-high", "the typed model is passed on")
    }
}

@Suite struct HarnessScanTests {
    func preset(_ name: String, _ command: String) -> CommunityHarness {
        CommunityHarness(name: name, command: command)
    }

    @Test func aToolFoundWithoutAPresetNeedsOne() {
        let needing = KnownHarness.needingPresets(found: ["agy", "opencode", "claude"], installed: [])
        #expect(needing.map(\.name) == ["agy", "opencode"], "in the known list's order; built-ins aren't known")
        #expect(needing.first?.hasExample == true)
        #expect(needing.last?.hasExample == false)
    }

    @Test func aToolNotFoundIsNotListed() {
        #expect(KnownHarness.needingPresets(found: [], installed: []).isEmpty)
    }

    /// agy's two examples (rig 0.7.30): the plain one is named agy-plain, the runner's command names agy's path.
    @Test func aPresetCoversItsHarnessByNameOrCommand() {
        let found: Set = ["agy", "cursor-agent"]
        #expect(KnownHarness.needingPresets(found: found, installed: [preset("agy", "x")]).map(\.name) == ["cursor"])
        #expect(
            KnownHarness.needingPresets(found: found, installed: [preset("agy-plain", "openrig-agy-launch")])
                .map(\.name) == ["cursor"])
        let runner = preset(
            "gemini-agent", "/usr/bin/node /opt/openrig-agy-runner.mjs --agy /opt/homebrew/bin/agy --model m")
        #expect(KnownHarness.needingPresets(found: found, installed: [runner]).map(\.name) == ["cursor"])
        #expect(
            KnownHarness.needingPresets(found: found, installed: [preset("cursor", "openrig-cursor-launch")])
                .map(\.name) == ["agy"])
    }

    @Test func anUnusablePresetStillCoversItsHarness() {
        let broken = CommunityHarness(name: "opencode", usable: false, problem: "command must be a non-empty string")
        #expect(KnownHarness.needingPresets(found: ["opencode"], installed: [broken]).isEmpty)
    }

    @Test func aSimilarNameDoesNotCover() {
        #expect(
            KnownHarness.needingPresets(found: ["amp"], installed: [preset("ampere", "ampere")]).map(\.name)
                == ["amp"])
    }
}

/// A preset New Rig writes, against the daemon's rules (rig 0.7.30, `community-harness-presets.js`).
@Suite struct HarnessPresetTests {
    func harness(_ name: String) throws -> KnownHarness { try #require(KnownHarness.all.first { $0.name == name }) }

    @Test func openCodesPresetMeetsTheDaemonsRules() throws {
        let yaml = try #require(try harness("opencode").preset(path: "/opt/homebrew/bin/opencode"))
        let preset = try #require(try Yams.load(yaml: yaml) as? [String: Any])
        let fields: Set = [
            "format", "name", "command", "maintainer", "limits", "launch_result", "names_conversation", "resume",
            "startup_assisted", "first_input", "runner", "passes_model", "launch_wrapper", "activity_hooks", "protocol",
            "model_catalog",
        ]
        #expect(Set(preset.keys).isSubset(of: fields))
        #expect(preset["format"] as? Int == 1)
        #expect(preset["name"] as? String == "opencode", "must match the file name")
        #expect(preset["command"] as? String == "/opt/homebrew/bin/opencode --standalone")
        #expect((preset["maintainer"] as? String)?.isEmpty == false)
        let limits = try #require(preset["limits"] as? [String])
        #expect(limits.count == 3 && limits.allSatisfy { !$0.isEmpty })
        #expect(preset["resume"] == nil, "launch-only: no conversation id to reopen")
        #expect(ModelChoices.preset(yaml: yaml) == ModelChoices(takesModel: false, takesEffort: false))
    }

    /// The daemon types the command into the pane's shell, and refuses shell syntax.
    @Test func aPathTheShellWouldSplitOrReadGetsNoPreset() throws {
        let opencode = try harness("opencode")
        for path in [
            "/Users/me/my tools/opencode", "/opt/$HOME/opencode", "/opt/a;b/opencode", "opencode", "/opt/é/opencode",
        ] {
            #expect(opencode.preset(path: path) == nil, "\(path)")
        }
        #expect(opencode.presetCommand(path: "/Users/me/.local/bin/open-code_2+x") != nil)
    }

    @Test func aLimitWithQuotesOrBreaksStaysOneString() throws {
        let limit = "say \"hi\": a \\ b\nnext\tline"
        let yaml = "limits:\n  - \(KnownHarness.quoted(limit))\n"
        let loaded = try #require(try Yams.load(yaml: yaml) as? [String: [String]])
        #expect(loaded["limits"] == [limit])
    }

    @Test func onlyATestedHarnessGetsAPreset() throws {
        #expect(try harness("opencode").writesPreset)
        #expect(try harness("agy").writesPreset)
        #expect(try harness("amp").preset(path: "/opt/homebrew/bin/amp") == nil)
    }

    /// agy runs on the person's own sign-in: its preset is the bare command.
    @Test func agysPresetIsTheBareCommand() throws {
        let yaml = try #require(try harness("agy").preset(path: "/opt/homebrew/bin/agy"))
        let preset = try #require(try Yams.load(yaml: yaml) as? [String: Any])
        #expect(preset["name"] as? String == "agy")
        #expect(preset["command"] as? String == "/opt/homebrew/bin/agy")
        #expect((preset["limits"] as? [String])?.count == 4)
    }
}
