import AppKit
import Foundation
import Observation
import RigClient
import RigDomain
import RigModel

/// New Rig: pick a folder, a name and a template; tune the seats; review the spec, then save it to the library
/// and `rig up` it. Everything goes through the `rig` CLI, so a rig built here is the same as one built by hand.
@MainActor @Observable
final class NewRigStore {
    enum Step: Int, CaseIterable, Identifiable {
        case start, seats, review
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .start: "Start"
            case .seats: "Seats"
            case .review: "Review"
            }
        }
    }

    /// A library spec offered as a starting point.
    struct Template: Identifiable {
        var entry: SpecEntry
        var draft: RigDraft
        /// The spec file.
        var path: URL
        var id: SpecEntry.ID { entry.id }
    }

    /// `rig spec preflight --json`, plus the checks only the app can make (the name is free).
    struct Preflight: Equatable {
        var errors: [String] = []
        var warnings: [String] = []
        /// OpenRig's own words when the check itself failed, for a tooltip.
        var failure: String?
        var ready: Bool { errors.isEmpty }
    }

    static let noAnswer =
        "OpenRig couldn't check the spec. Check again, and if it still fails, see Settings › Connection."

    var step = Step.start {
        didSet {
            if step.rawValue > furthest.rawValue { furthest = step }
            if step != .seats {
                closeRole()
                adding = nil
                detailSeat = nil
            }
        }
    }
    /// Add Seat's fields while its panel shows in place of the Seats table. The footer becomes its action row.
    var adding: AddSeatForm?
    /// The furthest step reached: the rail keeps earlier steps ticked when the person goes back.
    private(set) var furthest = Step.start
    /// The project folder. Until the spec is saved, an untyped name follows it; after, the name is fixed.
    var folder: URL? {
        didSet {
            refreshDetail()
            guard let folder else { return }
            draft?.cwd = folder.path
            name = RigName.afterPicking(
                folder: folder.lastPathComponent, current: name, typed: nameEdited, saved: savedSpec != nil)
        }
    }
    var name = "" {
        didSet { draft?.name = name }
    }
    /// Once the person types a name, picking another folder leaves it alone.
    var nameEdited = false
    private(set) var templates: [Template] = []
    private(set) var loadError: String?
    private(set) var loading = true
    private(set) var pickedID: Template.ID?
    /// "Blank Rig": no template, every seat added.
    private(set) var startsBlank = false
    /// The other side of Template | Blank Rig, kept while the person tries this one, so switching back loses nothing.
    private(set) var setAside: SetAside?
    /// The roles a seat can take, from the library's agent specs.
    private(set) var roleLibrary: [Role] = []
    private(set) var rolesLoading = true
    /// Why the roles couldn't be read, for Try Again.
    private(set) var rolesError: String?
    /// Edges and names for added seats, learned from the templates.
    private(set) var edgeRules = EdgeRules(learningFrom: [])
    var draft: RigDraft? {
        didSet {
            // An undo can take away the seat whose detail shows, or make it a terminal, which has no detail.
            if let id = detailSeat {
                let shown = draft?.seats.first { $0.id == id }
                if shown == nil || shown?.runtime == Runtime.terminal { detailSeat = nil }
            }
            refreshDetail()
            // Read from the seats on every change, undo included, so a reused name never keeps another seat's role.
            let seats = { (draft: RigDraft?) in
                draft?.seats.map { "\($0.id) \($0.agentRef ?? "") \($0.profile ?? "")" }
            }
            guard seats(draft) != seats(oldValue) else { return }
            roles = draft?.roleNames ?? [:]
            roleDefaults = draft?.roleDefaults ?? [:]
        }
    }
    /// Each runtime's models and effort levels, read from its own CLI.
    private(set) var choices: [String: ModelChoices] = [:]
    private(set) var roles: [RigDraft.Seat.ID: String] = [:]
    /// What each seat's role sets when the spec names no model, from its agent spec.
    private(set) var roleDefaults: [RigDraft.Seat.ID: RoleDefault] = [:]
    /// The sheet's undo manager, set by the sheet: draft edits become Edit › Undo items.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// The folder New Rig opened with (the DEBUG hook's), so it doesn't count as the person's work.
    private let startFolder: URL?

    private(set) var yaml = ""
    private(set) var preflight: Preflight?
    /// The spec folder as it will be added: the template's files plus the new rig.yaml.
    private(set) var staged: URL?
    /// Set once `rig specs add` succeeded, so a retried launch doesn't add it twice.
    private(set) var savedSpec: URL?

    static let actionKey = "newrig"

    private let client: DaemonHTTP
    private let actions: ActionStore
    private let openRigHome: URL
    private let existingRigs: Set<String>
    /// The shell's PATH folders. AppStore reads them after launch, so they can arrive after the sheet opened: the
    /// model lists are then read again, for runtimes found only on that PATH.
    var shellPath: [String] {
        didSet {
            guard shellPath != oldValue else { return }
            // The scan first: the model reads can take seconds.
            scanHarnesses()
            Task { await loadChoices() }
        }
    }
    /// Called with the rig's name once `rig up` has started it.
    private let launched: (String) async -> Void
    /// The kernel rig's state, read live from the app's rig list.
    @ObservationIgnored private let kernelState: () -> DraftingKernel
    /// Starts the kernel rig (its sidebar Start), for New role.
    @ObservationIgnored let startKernel: () async -> Void
    /// Why the last Start Kernel failed, in OpenRig's words; nil otherwise.
    @ObservationIgnored private let kernelStartFailure: () -> String?

    init(
        client: DaemonHTTP, actions: ActionStore, openRigHome: URL, existingRigs: Set<String>, shellPath: [String],
        folder: URL? = nil, kernel: @escaping () -> DraftingKernel = { .missing },
        startKernel: @escaping () async -> Void = {}, kernelStartError: @escaping () -> String? = { nil },
        launched: @escaping (String) async -> Void
    ) {
        self.kernelStartFailure = kernelStartError
        self.kernelState = kernel
        self.startKernel = startKernel
        self.client = client
        self.actions = actions
        self.openRigHome = openRigHome
        self.existingRigs = existingRigs
        self.shellPath = shellPath
        self.launched = launched
        startFolder = folder
        self.folder = folder
        name = folder.map { RigName.suggested($0.lastPathComponent) } ?? ""
        actions.clear(Self.actionKey)
    }

    var picked: Template? { templates.first { $0.id == pickedID } }
    var specsRoot: URL { openRigHome.appending(path: "specs") }
    /// Where `rig specs add` puts the folder.
    var destination: URL { specsRoot.appending(path: name) }

    /// Cancel would lose something the person did here.
    var hasWork: Bool {
        NewRigWork.wouldLose(
            folder: folder?.path, startFolder: startFolder?.path, name: name, draft: draft, setAside: setAside?.draft)
    }

    /// Removes the staged folder and this sheet's undo items, which would otherwise outlive it in the window's menu.
    func close() {
        closeRole()
        discardStaging()
        undoManager?.removeAllActions(withTarget: self)
    }

    // MARK: Undo

    /// A template (or blank rig) and its seats.
    struct SetAside: Equatable {
        var pickedID: Template.ID?
        var draft: RigDraft?
    }

    /// What an undo restores: the template (or blank rig), the seats, and the other side's.
    private struct Choice: Equatable {
        var pickedID: Template.ID?
        var startsBlank: Bool
        var draft: RigDraft?
        var setAside: SetAside?
    }

    private var choice: Choice {
        Choice(pickedID: pickedID, startsBlank: startsBlank, draft: draft, setAside: setAside)
    }

    /// Runs `change`, and if it changed the template or a seat, registers its undo under `action` ("Remove Seat").
    private func undoable(_ action: String, _ change: () -> Void) {
        let before = choice
        change()
        if before != choice { register(before, action) }
    }

    private func register(_ state: Choice, _ action: String) {
        typing.end()
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { $0.restore(state, action) }
        undoManager.setActionName(action)
    }

    /// Puts `state` back, registers the redo, and shows the step where the change is.
    private func restore(_ state: Choice, _ action: String) {
        let current = choice
        apply(state)
        register(current, action)
        // New role stays open on Seats rather than lose its draft.
        let sameTemplate = state.pickedID == current.pickedID && state.startsBlank == current.startsBlank
        step = sameTemplate || makingRole != nil ? .seats : .start
    }

    private func apply(_ state: Choice) {
        let newTemplate = state.pickedID != pickedID || state.startsBlank != startsBlank
        pickedID = state.pickedID
        startsBlank = state.startsBlank
        setAside = state.setAside
        draft = state.draft
        draft?.name = name
        draft?.cwd = folder?.path
        // New seats haven't been seen yet, so Seats and Review are no longer finished.
        if newTemplate, draft != nil { furthest = step }
    }

    // MARK: Start

    func load() async {
        await loadTemplates()
        await loadChoices()
        await loadHarnesses()
    }

    func loadTemplates() async {
        loading = true
        defer { loading = false }
        do {
            // A managed app starts services, and the built-in kernel says it is a preview of the running kernel,
            // not a team to start: neither is a starting point for a new rig.
            let entries = try await client.rigSpecs().filter {
                $0.hasServices != true && !($0.isBuiltin && $0.name == "kernel")
            }
            let client = client
            let reviews = await withTaskGroup(of: (SpecEntry.ID, SpecReview?).self) { group in
                for entry in entries { group.addTask { (entry.id, try? await client.specReview(id: entry.id)) } }
                var found: [SpecEntry.ID: SpecReview] = [:]
                for await (id, review) in group { found[id] = review }
                return found
            }
            templates = entries.compactMap { entry in
                guard let review = reviews[entry.id] ?? nil else { return nil }
                let path = URL(filePath: review.sourcePath)
                guard let draft = try? RigDraft(template: review.raw, folder: path.deletingLastPathComponent().path)
                else { return nil }
                return Template(entry: entry, draft: draft, path: path)
            }
            // The suggested first rig, then built-in in the library's order, then the person's own.
            .sorted { Self.rank($0) < Self.rank($1) }
            edgeRules = EdgeRules(learningFrom: templates.map(\.draft))
            loadError = templates.isEmpty ? "No rig specs in the library." : nil
        } catch {
            loadError = error.userMessage
        }
        await loadRoles()
    }

    /// Agent specs with a default profile, by name.
    func loadRoles() async {
        rolesLoading = true
        defer { rolesLoading = false }
        do {
            let entries = try await client.agentSpecs()
            roleLibrary = entries.compactMap { Role.load(agentSpec: URL(filePath: $0.sourcePath), summary: $0.summary) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            // OpenRig's shared resources, which the built-in roles import and a new role imports too.
            sharedRoleFolder =
                entries.first { $0.isBuiltin && $0.name == "shared" }
                .map { URL(filePath: $0.sourcePath).deletingLastPathComponent().resolvingSymlinksInPath() }
            rolesError = nil
        } catch {
            // The message says only Terminal is offered, so no stale roles either, and no new role: it imports the
            // shared folder this read gives.
            roleLibrary = []
            sharedRoleFolder = nil
            rolesError = error.userMessage
        }
    }

    // MARK: New role

    /// New role's panel, in place of the Seats table (and of Add Seat or a seat's detail, which it goes back to).
    private(set) var makingRole: NewRoleStore?
    /// OpenRig's shared agent spec folder (its skill pool), once the library is read.
    private(set) var sharedRoleFolder: URL?
    /// The managed skill catalog `rig skill loadout` reads.
    var skillCatalog: URL { openRigHome.appending(path: "skills") }
    /// The folders already in the person's spec library: a new role can't take one's name.
    var specFolderNames: Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: specsRoot.path)) ?? [])
    }
    /// The kernel rig, whose lead drafts new roles.
    var kernel: DraftingKernel { kernelState() }
    var kernelStartError: String? { kernelStartFailure() }

    /// Why "Make a new role…" is off, for its tooltip; nil when it can open.
    var newRoleUnavailable: String? {
        if sharedRoleFolder == nil {
            return rolesLoading ? "Reading OpenRig's roles…" : "OpenRig's roles couldn't be read. Try Again above."
        }
        return kernel.unavailable
    }

    /// Opens New role from Add Seat (its search becomes the request) or from a seat's detail (Save gives it that seat).
    func makeRole() {
        guard makingRole == nil, newRoleUnavailable == nil else { return }
        let purpose: NewRoleStore.Purpose =
            if adding == nil, let id = detailSeat { .seat(id) } else { .addSeat }
        notesFocused = false
        filterFocused = false
        makingRole = NewRoleStore(rig: self, actions: actions, purpose: purpose, line: adding?.search ?? "")
    }

    /// Closes New role, withdrawing an open request. Back to Add Seat or the seat's detail.
    func closeRole() {
        makingRole?.discard()
        makingRole = nil
    }

    /// New role's All Seats: closes it and the Add Seat or seat detail it came from.
    func roleToAllSeats() {
        closeRole()
        adding = nil
        detailSeat = nil
    }

    /// Saves the role, then picks it in Add Seat (keeping what was typed there) or gives it to the detail's seat.
    func saveRole() async {
        guard let making = makingRole, let role = await making.save(), makingRole === making else { return }
        switch making.purpose {
        case .addSeat:
            if let form = adding {
                choose(.role(role), in: form)
                // The list shows the new role, picked.
                form.search = role.name
            }
            announce("\(role.name) is picked in Add Seat.")
        case .seat(let id):
            if let seat = seat(id) {
                undoable("Change Role") { draft?.useRole(role.folder, for: id) }
                announce("The \(seat.member) seat now has the \(role.name) role.")
            }
        }
        closeRole()
    }

    /// The role just saved at `saved` (its folder, or its agent.yaml), once the library lists it.
    func addedRole(at saved: URL) async -> Role? {
        let folder = saved.pathExtension.isEmpty ? saved : saved.deletingLastPathComponent()
        let want = Role.plain(folder.resolvingSymlinksInPath().path(percentEncoded: false))
        for attempt in 0..<5 {
            await loadRoles()
            if let role = roleLibrary.first(where: { $0.folder == want }) { return role }
            if attempt < 4 { try? await Task.sleep(for: .milliseconds(400)) }
        }
        return nil
    }

    /// The built-in template offered as a good first rig.
    static let suggested = "starter"

    func isSuggested(_ template: Template) -> Bool { template.entry.isBuiltin && template.entry.name == Self.suggested }

    private static func rank(_ template: Template) -> Int {
        template.entry.isBuiltin ? (template.entry.name == suggested ? 0 : 1) : 2
    }

    /// The picked template's seats replace the draft's. Picking the template already picked changes nothing.
    func pick(_ template: Template) {
        guard template.id != pickedID || startsBlank else { return }
        undoable("Choose Template") {
            apply(
                Choice(
                    pickedID: template.id, startsBlank: false, draft: Self.debugRuntime(template.draft),
                    setAside: setAside))
        }
    }

    /// OPENRIG_DEBUG_NEWRIG_RUNTIME=stub puts every agent seat on that runtime, since a pop-up menu can't be chosen
    /// from in a background copy.
    private static func debugRuntime(_ draft: RigDraft) -> RigDraft {
        var draft = draft
        #if DEBUG
            if let runtime = ProcessInfo.processInfo.environment["OPENRIG_DEBUG_NEWRIG_RUNTIME"] {
                for i in draft.seats.indices where !draft.seats[i].isTerminal { draft.seats[i].runtime = runtime }
            }
        #endif
        return draft
    }

    /// Template | Blank Rig. The side left is set aside and the other comes back as it was left; a first blank rig
    /// starts empty, and a first Template has none picked.
    func startBlank(_ blank: Bool) {
        guard blank != startsBlank, !isSaved else { return }
        let back = setAside ?? SetAside(pickedID: nil, draft: blank ? .blank() : nil)
        undoable(blank ? "Start Blank Rig" : "Start from Template") {
            apply(
                Choice(
                    pickedID: back.pickedID, startsBlank: blank, draft: back.draft,
                    setAside: SetAside(pickedID: pickedID, draft: draft)))
        }
    }

    /// Says what the other side of Template | Blank Rig keeps, when it holds work.
    var setAsideNote: String? {
        guard let kept = setAside?.draft, kept.hasSeatEdits else { return nil }
        if startsBlank, let template = templates.first(where: { $0.id == setAside?.pickedID }) {
            return "Your changes to \(template.entry.name) are kept. Choose Template to use them."
        }
        let count = kept.seats.count
        guard !startsBlank else { return nil }
        return count == 1
            ? "Your blank rig's seat is kept. Choose Blank Rig to use it."
            : "Your blank rig's \(count) seats are kept. Choose Blank Rig to use them."
    }

    /// What's wrong with a typed name, shown under the field. Nil for an empty one: the footer asks for it.
    var nameProblem: String? {
        if name.isEmpty { return nil }
        if let problem = RigName.problem(name) { return problem }
        if existingRigs.contains(name) { return "A rig named \(name) already exists. Choose another name." }
        if specExists { return "Your library already has a spec named \(name). Choose another name." }
        return nil
    }

    /// The library already holds a spec folder by this name, so `rig specs add` would refuse it.
    var specExists: Bool {
        !isSaved && !name.isEmpty && FileManager.default.fileExists(atPath: destination.path)
    }

    /// What's missing before Continue, said under the button. Nil when Start is complete.
    var startProblem: String? {
        if folder == nil { return "Choose the project folder." }
        if name.isEmpty { return "Name the rig." }
        if nameProblem != nil { return "Fix the rig name to continue." }
        if picked == nil, !startsBlank { return "Pick a template or a blank rig." }
        return nil
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "The folder the rig's seats work in"
        // A sheet on the New Rig window, so other windows stay usable.
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { self.folder = url }
        }
    }

    // MARK: Seats

    private func loadChoices() async {
        async let claude = Self.output(of: "claude", ["--help"], shellPath: shellPath)
        async let codex = Self.output(of: "codex", ["debug", "models"], shellPath: shellPath)
        if let help = await claude {
            choices["claude-code"] = ModelChoices.claude(help: String(decoding: help, as: UTF8.self))
        }
        if let catalog = await codex { choices["codex"] = ModelChoices.codex(catalog: catalog) }
    }

    private nonisolated static func output(of tool: String, _ arguments: [String], shellPath: [String]) async -> Data? {
        let paths = ToolLocator.searchPaths(
            for: tool, shellPath: shellPath, fallback: ["/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)"])
        guard let found = ToolLocator.resolve(override: nil, searchPaths: paths) else { return nil }
        return await ToolLocator.output(of: found.url, arguments: arguments, path: shellPath, timeout: .seconds(10))
    }

    /// A community harness that isn't installed is passed nothing.
    func choices(for runtime: String) -> ModelChoices {
        choices[runtime]
            ?? (Runtime.isCommunity(runtime) ? ModelChoices(takesModel: false, takesEffort: false) : ModelChoices())
    }

    /// The installed community harness presets, usable or not. An older daemon without the route has none.
    private(set) var harnesses: [CommunityHarness] = []
    /// The folder the daemon reads presets from, for the Runtime field's help.
    private(set) var harnessFolder: String?
    /// How each usable preset takes startup files, from its file.
    private var deliveries: [String: StartupDelivery] = [:]

    /// How a seat's runtime takes startup files. A community harness whose preset wasn't read is `unknown`.
    func delivery(for runtime: String) -> StartupDelivery {
        Runtime.isCommunity(runtime) ? deliveries[runtime] ?? .unknown : .builtIn
    }

    /// Reads each usable preset's file for what OpenRig passes it: the daemon's list leaves that out.
    func loadHarnesses() async {
        guard let found = try? await client.communityHarnesses() else { return }
        harnessFolder = found.dir
        harnesses = found.harnesses.filter { Runtime.isCommunity($0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // A preset removed or broken since the last read keeps no model list.
        for runtime in choices.keys where Runtime.isCommunity(runtime) { choices[runtime] = nil }
        deliveries = [:]
        for harness in harnesses where harness.usable {
            // A remote daemon's path names its own file: without it, Model and Effort stay off.
            let yaml = daemonIsLocal ? try? String(contentsOf: URL(filePath: harness.path), encoding: .utf8) : nil
            choices[harness.name] = ModelChoices.preset(yaml: yaml ?? "")
            deliveries[harness.name] = StartupDelivery.preset(yaml: yaml)
        }
        scanHarnesses()
        refreshGuidance()
    }

    /// The daemon runs on this Mac, so the preset paths it names are files here.
    private var daemonIsLocal: Bool { PairingCode.Reach.Kind.loopback.accepts(client.baseURL.host() ?? "") }

    /// Coding harnesses on the shell's PATH that no installed preset covers. Left empty when the daemon's preset list
    /// couldn't be read, as such a daemon may not run community harnesses at all.
    private(set) var needingPresets: [KnownHarness] = []
    /// Each found tool's path as found on the PATH, links kept, so a preset keeps working after an upgrade.
    private var foundTools: [String: String] = [:]
    /// Why the last Add Preset failed; nil otherwise.
    private(set) var presetFailure: String?

    private func scanHarnesses() {
        guard harnessFolder != nil else { return }
        foundTools = [:]
        for tool in KnownHarness.all.map(\.tool) {
            let paths = ToolLocator.searchPaths(
                for: tool, shellPath: shellPath, fallback: ["/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)"])
            if let found = ToolLocator.resolve(override: nil, searchPaths: paths) { foundTools[tool] = found.url.path }
        }
        needingPresets = KnownHarness.needingPresets(found: Set(foundTools.keys), installed: harnesses)
    }

    /// The preset Add Preset would write for `harness`, and where; nil when New Rig can't write one. Only for a
    /// daemon on this Mac, as the file goes in the folder that daemon reads.
    func presetFile(for harness: KnownHarness) -> (url: URL, yaml: String)? {
        guard daemonIsLocal, let harnessFolder,
            let path = foundTools[harness.tool], let yaml = harness.preset(path: path)
        else { return nil }
        return (URL(filePath: harnessFolder).appending(path: "\(harness.name).yaml"), yaml)
    }

    /// Writes the preset, never over an existing file, then reads the daemon's list again so the harness is offered.
    func addPreset(for harness: KnownHarness) async {
        guard let file = presetFile(for: harness) else { return }
        do {
            try FileManager.default.createDirectory(
                at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.yaml.utf8).write(to: file.url, options: .withoutOverwriting)
            presetFailure = nil
        } catch {
            presetFailure = "Couldn't write \(file.url.lastPathComponent): \(error.localizedDescription)"
        }
        await loadHarnesses()
    }

    /// The daemon's example presets, beside its assets; nil when none of `needingPresets` has one here.
    var examplePresets: URL? {
        guard needingPresets.contains(where: \.hasExample),
            let docs = assets?.deletingLastPathComponent().appending(path: "docs/reference/community-harness-examples"),
            FileManager.default.fileExists(atPath: docs.path)
        else { return nil }
        return docs
    }

    /// "agy and opencode", for the captions.
    var needingPresetsList: String {
        ListFormatter.localizedString(byJoining: needingPresets.map(\.name))
    }

    /// The runtimes an agent seat can take: OpenRig's own, then the usable community harnesses.
    var agentRuntimes: [String] {
        Runtime.offered.filter { $0 != Runtime.terminal } + harnesses.filter(\.usable).map(\.name)
    }

    /// The preset folder as the captions name it ("~/.openrig/community-harnesses").
    var harnessFolderShown: String {
        harnessFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "OpenRig's folder"
    }

    /// Where the pop-up's community harnesses come from, and which installed presets it leaves out.
    var harnessHelp: String {
        var text = "Community harnesses are listed after OpenRig's own: add one as a preset in \(harnessFolderShown)."
        if !needingPresets.isEmpty {
            text += " Found on your PATH without a preset: \(needingPresetsList)."
        }
        let unusable = harnesses.filter { !$0.usable }.map(\.name)
        if !unusable.isEmpty {
            text +=
                " Not listed, as their presets can't be used: \(unusable.joined(separator: ", ")). "
                + "rig community-harness list says why."
        }
        return text
    }

    static func noModelHelp(_ runtime: String) -> String {
        "OpenRig doesn't pass a model to \(runtime): its preset doesn't take one. Set the model in \(runtime)'s own "
            + "settings."
    }

    static func noEffortHelp(_ runtime: String) -> String {
        "OpenRig doesn't pass an effort level to a community harness. Set it in \(runtime)'s own settings."
    }

    /// A seat's runtime pop-up: `current` stays listed when it isn't offered (stub outside DEBUG, or a preset that
    /// isn't installed).
    func runtimes(keeping current: String) -> [String] {
        agentRuntimes.contains(current) ? agentRuntimes : agentRuntimes + [current]
    }

    /// Runtime changes keep a model only when the new runtime lists it.
    func setRuntime(_ runtime: String, for id: RigDraft.Seat.ID) {
        guard let i = draft?.seats.firstIndex(where: { $0.id == id }) else { return }
        undoable("Change Runtime") { changeRuntime(runtime, at: i) }
    }

    private func changeRuntime(_ runtime: String, at i: Int) {
        draft?.seats[i].runtime = runtime
        let listed = choices(for: runtime)
        if let model = draft?.seats[i].model, !listed.models.contains(where: { $0.id == model }) {
            draft?.seats[i].model = nil
        }
        if let effort = draft?.seats[i].effort, !listed.efforts(for: draft?.seats[i].model).contains(effort) {
            draft?.seats[i].effort = nil
        }
    }

    /// A model change drops an effort the new model doesn't accept.
    func setModel(_ model: String?, for id: RigDraft.Seat.ID) {
        guard let i = draft?.seats.firstIndex(where: { $0.id == id }), let seat = draft?.seats[i] else { return }
        undoable("Change Model") {
            draft?.seats[i].model = model
            if let effort = seat.effort, !choices(for: seat.runtime).efforts(for: model).contains(effort) {
                draft?.seats[i].effort = nil
            }
        }
    }

    func setEffort(_ effort: String?, for id: RigDraft.Seat.ID) {
        guard let i = draft?.seats.firstIndex(where: { $0.id == id }) else { return }
        undoable("Change Effort") { draft?.seats[i].effort = effort }
    }

    func remove(_ id: RigDraft.Seat.ID) {
        let member = seat(id)?.member
        undoable("Remove Seat") { draft?.remove(id) }
        if detailSeat == id { detailSeat = nil }
        if let member { announce("Removed the \(member) seat. Undo puts it back.") }
    }

    // MARK: Seat detail

    /// The seat whose detail shows in place of the Seats table. The footer becomes the detail's.
    var detailSeat: RigDraft.Seat.ID? {
        didSet {
            typing.end()
            notesFocused = false
            filterFocused = false
            refreshDetail()
        }
    }
    /// The notes editor has focus: Return and Esc are its own, not the footer's Done or All Seats.
    var notesFocused = false {
        didSet { if !notesFocused { typing.end() } }
    }
    /// The skill filter has focus: Return and Esc are its own.
    var filterFocused = false
    var detailTyping: Bool { notesFocused || filterFocused }
    @ObservationIgnored private var typing = TypingBurst()

    func seat(_ id: RigDraft.Seat.ID) -> RigDraft.Seat? { draft?.seats.first { $0.id == id } }

    /// OpenRig's `daemon/assets`, found beside a built-in template.
    var assets: URL? { templates.lazy.compactMap { RigDraft.assets(besideShippedSpec: $0.path.path) }.first }

    /// What the open detail reads from disk.
    struct DetailReads {
        /// The seat, role, runtime and folder they were read for.
        var key: String
        var guidance: [GuidanceLayer]
        var roleSkills: [String]
        /// The role skills' descriptions, by id.
        var summaries: [String: String]
        /// Every skill Add Skill can offer, the seat's added ones included.
        var choices: [SkillChoice]
        /// Each shared file's first lines.
        var previews: [URL: FilePreview]
    }

    /// Read when the detail opens and when its seat's role, runtime or the folder change (an undo included), not on
    /// each keystroke.
    private(set) var detailReads: DetailReads?

    /// `force` reads the skill folders again, for when the Add Skill list opens.
    func refreshDetail(force: Bool = false) {
        guard let id = detailSeat, let seat = seat(id), let draft else {
            if detailReads != nil { detailReads = nil }
            return
        }
        let key = [seat.id, seat.runtime, seat.agentRef ?? "", seat.profile ?? "", folder?.path ?? ""]
            .joined(separator: "\u{0}")
        guard force || key != detailReads?.key else { return }
        let guidance = draft.guidance(for: seat, project: folder, assets: assets, delivery: delivery(for: seat.runtime))
        detailReads = DetailReads(
            key: key, guidance: guidance, roleSkills: draft.roleSkills(seat), summaries: draft.roleSkillSummaries(seat),
            choices: draft.skillChoices(for: seat, project: folder, catalog: openRigHome.appending(path: "skills")),
            previews: Self.previews(guidance))
    }

    /// Reads the layers (a file made in Finder shows) and their previews again, but not the skill folders: cheap
    /// enough for each return to the app.
    func refreshGuidance() {
        guard detailReads != nil, let id = detailSeat, let seat = seat(id), let draft else { return }
        let guidance = draft.guidance(for: seat, project: folder, assets: assets, delivery: delivery(for: seat.runtime))
        detailReads?.guidance = guidance
        detailReads?.previews = Self.previews(guidance)
    }

    private static func previews(_ guidance: [GuidanceLayer]) -> [URL: FilePreview] {
        let files = guidance.filter { !$0.isEditable }.flatMap(\.files)
        return Dictionary(files.map { ($0.url, FilePreview.read($0.url)) }) { first, _ in first }
    }

    /// One undo per burst of typing, named "Typing" as Mac apps do. A pause of a second, focus leaving the notes, the
    /// detail closing, or any other edit, undo or redo ends the burst.
    func setNotes(_ notes: String, for id: RigDraft.Seat.ID) {
        guard let i = draft?.seats.firstIndex(where: { $0.id == id }), draft?.seats[i].notes != notes else { return }
        let now = Date.now
        if typing.joins(id, at: now) {
            draft?.seats[i].notes = notes
            return
        }
        undoable("Typing") { draft?.seats[i].notes = notes }
        // register() ended the burst; this change starts the next one.
        _ = typing.joins(id, at: now)
    }

    func addSkill(_ skill: SkillChoice, to id: RigDraft.Seat.ID) {
        guard let i = draft?.seats.firstIndex(where: { $0.id == id }),
            draft?.seats[i].addedSkills.contains(where: { $0.id == skill.id }) == false
        else { return }
        undoable("Add Skill") { draft?.seats[i].addedSkills.append(skill) }
        if let member = draft?.seats[i].member { announce("Added \(skill.id) for the \(member) seat") }
    }

    func removeSkill(_ skillID: SkillChoice.ID, from id: RigDraft.Seat.ID) {
        guard let i = draft?.seats.firstIndex(where: { $0.id == id }),
            draft?.seats[i].addedSkills.contains(where: { $0.id == skillID }) == true
        else { return }
        undoable("Remove Skill") { draft?.seats[i].addedSkills.removeAll { $0.id == skillID } }
        announce("Removed \(skillID)")
    }

    /// Picks a row of Add Seat's role list: the usual name and pod, and the role's own runtime.
    func choose(_ pick: AddSeatForm.Pick, in form: AddSeatForm) {
        let taken = draft?.takenMembers ?? []
        switch pick {
        case .terminal:
            let pod = draft?.pods.first ?? "dev"
            form.choose(
                pick, suggestion: (SeatName.unique("shell", taken: taken), pod), runtime: Runtime.terminal,
                models: ModelChoices())
        case .role(let role):
            let suggestion = edgeRules.suggestion(for: role, taken: taken)
            let seat = RigDraft.Seat.added(
                pod: suggestion.pod, member: suggestion.member, role: role.folder, runtime: "")
            let usual = draft?.roleDefault(seat).runtime ?? "claude-code"
            let runtime = agentRuntimes.contains(usual) ? usual : "claude-code"
            form.choose(pick, suggestion: suggestion, runtime: runtime, models: choices(for: runtime))
        }
    }

    /// What stops Add Seat, for the footer.
    func problem(adding form: AddSeatForm) -> String? { form.problem(taken: draft?.takenMembers ?? []) }

    /// The links the form's seat would get, by its name ("this seat" while it has none); nil before a pick.
    func links(adding form: AddSeatForm) -> [RigDraft.Edge]? {
        guard form.pick != nil, let draft else { return nil }
        guard let role = form.role else { return [] }
        let member = form.member.isEmpty ? "this seat" : form.member
        let seat = RigDraft.Seat.added(pod: form.pod, member: member, role: role.folder, runtime: form.runtime)
        return edgeRules.edges(for: seat, in: draft)
    }

    /// Adds the form's seat with the edges its role has in the templates, and closes the panel.
    func add(_ form: AddSeatForm) {
        guard problem(adding: form) == nil, let seat = form.seat, let current = draft else { return }
        undoable("Add Seat") { draft?.add(seat, edges: edgeRules.edges(for: seat, in: current)) }
        adding = nil
        announce("Added the \(seat.member) seat")
    }

    var seatsProblem: String? { draft?.seats.isEmpty == false ? nil : "Add at least one seat to continue." }

    /// What stops `step` from moving on; nil for Review, which Launch Rig checks.
    func problem(at step: Step) -> String? {
        switch step {
        case .start: startProblem
        case .seats: seatsProblem
        case .review: nil
        }
    }

    /// Back to any step, or forward to one reached before when every step on the way is complete.
    func canGo(to target: Step) -> Bool {
        guard target != step, !isLaunching, adding == nil, makingRole == nil, target.rawValue <= furthest.rawValue
        else { return false }
        return target.rawValue < step.rawValue
            || Step.allCases[step.rawValue..<target.rawValue].allSatisfy { problem(at: $0) == nil }
    }

    /// Shows `target`; arriving at Review checks the spec again.
    func go(to target: Step) {
        step = target
        if target == .review { Task { await review() } }
    }

    // MARK: Review

    /// Writes the spec to a staged folder and runs preflight on it: what Launch runs is what was checked. The
    /// library changes only at Launch, also after a save (`SpecLaunch`).
    func review() async {
        guard let draft else { return }
        let template = picked
        let revision = check.begin(draft)
        preflight = nil
        do {
            yaml = try draft.yaml()
            staged = try stage(yaml, from: template)
            // Seat notes and added skills: member startup files beside rig.yaml.
            if let staged { try draft.writeSeatFiles(into: staged) }
        } catch let failure as SeatFileFailure {
            finish(Preflight(errors: [failure.message]), revision)
            return
        } catch {
            finish(Preflight(errors: ["Couldn't write the spec: \(error.localizedDescription)"]), revision)
            return
        }
        var result = Preflight()
        if savedSpec == nil, FileManager.default.fileExists(atPath: destination.path) {
            result.errors.append(
                "Your library already has a spec named \(name). Go back to Start and choose another name.")
        }
        guard let cli = actions.cli, let plan = launchPlan else {
            result.errors.append(
                "OpenRig's rig command wasn't found. Pick it in Settings › Connection, then check again.")
            finish(result, revision)
            return
        }
        // `rig up --plan` runs the launch's own preflight. The spec carries the project folder as each seat's cwd,
        // so no --cwd: what is checked is what a later `rig up <name>` gets.
        let args = ["up", plan.checked + "/rig.yaml", "--plan", "--json"]
        do {
            let out = try await cli.run(arguments: args)
            if let report = try? JSONDecoder().decode(PreflightReport.self, from: Data(out.stdout.utf8)) {
                result.errors += report.errors
                result.warnings += report.warnings
            } else {
                result.errors.append(Self.noAnswer)
                let said = [out.stderr, out.stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                result.failure = "rig up --plan: " + (said.first { !$0.isEmpty } ?? "no output (exit \(out.status))")
            }
        } catch {
            result.errors.append(Self.noAnswer)
            result.failure = "rig up --plan: \(error.localizedDescription)"
        }
        finish(result, revision)
    }

    /// The latest check and the draft it wrote: an older check that finishes late is dropped.
    private var check = LatestCheck<RigDraft>()

    /// Preflight passed for the draft as it is now.
    var canLaunch: Bool { preflight?.ready == true && check.covers(draft) && !isLaunching }

    /// Shows the result and says it, as it arrives some time after Continue. Drops a check a newer one replaced.
    private func finish(_ result: Preflight, _ revision: Int) {
        guard check.accepts(revision) else { return }
        preflight = result
        if result.ready {
            let warnings = notes(result.warnings).count
            let passed = warnings == 0 ? "Preflight passed" : "Preflight passed with \(Self.warnings(warnings))"
            announce("\(passed). Launch Rig is available.")
        } else {
            announce(Self.toFix(notes(result.errors).count), urgent: true)
        }
    }

    static func toFix(_ count: Int) -> String { "\(count) thing\(count == 1 ? "" : "s") to fix before launch" }
    static func warnings(_ count: Int) -> String { count == 1 ? "1 warning" : "\(count) warnings" }

    private var launchPlan: SpecLaunch? {
        guard let staged else { return nil }
        // Read from disk, as `RigDraft.replaceSavedSpec` will, so the shown commands match what Launch does.
        let fm = FileManager.default
        let has = { (folder: URL?, name: String) in folder.map { fm.fileExists(atPath: $0.appending(path: name).path) }
        }
        return SpecLaunch(
            staged: staged.path, saved: savedSpec?.path, library: destination.path,
            copiedFolders: RigDraft.seatFolders.filter { has(staged, $0) == true },
            removedFolders: RigDraft.seatFolders.filter { has(savedSpec, $0) == true && has(staged, $0) != true })
    }

    /// After a save, the spec's name and folder are fixed: Start can't change the name or the template.
    var isSaved: Bool { savedSpec != nil }

    /// Removes the staged folder, for Cancel or once the rig is launched.
    func discardStaging() {
        if let staged { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        staged = nil
    }

    /// Preflight's messages, one row per thing, naming the seats each is about.
    func notes(_ messages: [String]) -> [PreflightNote] {
        PreflightNote.group(messages, seats: draft?.seats.map(\.id) ?? [])
    }

    private struct PreflightReport: Decodable {
        var errors: [String]
        var warnings: [String]
    }

    /// A fresh folder named after the rig, holding the template folder's files (its culture and guidance, which
    /// relative paths name) and the new rig.yaml. A template that is a lone file at the top of the person's library
    /// gets only its rig.yaml: its folder is the whole library.
    private func stage(_ yaml: String, from template: Template?) throws -> URL {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appending(path: "OpenRig-NewRig-\(UUID().uuidString)")
        let folder = parent.appending(path: name)
        let source = template?.path.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        if let source, source.standardizedFileURL != specsRoot.standardizedFileURL {
            try fm.copyItem(at: source, to: folder)
            for file in try fm.contentsOfDirectory(atPath: folder.path)
            where file.hasSuffix(".yaml") || file.hasSuffix(".yml") {
                if file.hasPrefix("rig.") { try fm.removeItem(at: folder.appending(path: file)) }
            }
        } else {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try yaml.write(to: folder.appending(path: "rig.yaml"), atomically: true, encoding: .utf8)
        if let old = staged { try? fm.removeItem(at: old.deletingLastPathComponent()) }
        return folder
    }

    /// The commands Launch runs, with full paths: a quoted "~" wouldn't expand if pasted into a shell.
    var commands: [String] {
        launchPlan?.userCommands()
            ?? SpecLaunch(staged: destination.path, library: destination.path).steps().map(\.userCommand)
    }

    var isLaunching: Bool { actions.isRunning(Self.actionKey) }

    /// `rig specs add` the first time; after that, the checked rig.yaml over the saved one. Then `rig up` on the saved
    /// spec. True once the rig is starting. The staged folder stays, so a retry has what was checked.
    func launch() async -> Bool {
        guard folder != nil, canLaunch, var plan = launchPlan else { return false }
        if plan.saved == nil {
            guard
                let added = await actions.result(
                    of: .addSpec(folder: plan.staged), key: Self.actionKey,
                    success: "Saved the \(name) rig to your library")
            else { return false }
            struct Added: Decodable { var path: String? }
            let path = (try? JSONDecoder().decode(Added.self, from: Data(added.stdout.utf8)))?.path
            savedSpec = path.map { URL(filePath: $0) } ?? destination
            // The template is fixed now, so an undo can't go back to another one.
            undoManager?.removeAllActions(withTarget: self)
            plan.saved = savedSpec?.path
        } else if let update = plan.update {
            do {
                try RigDraft.replaceSavedSpec(
                    URL(filePath: update.to).deletingLastPathComponent(),
                    from: URL(filePath: update.from).deletingLastPathComponent())
            } catch {
                actions.fail(
                    "Couldn't update the \(name) rig in your library: \(error.localizedDescription) It's unchanged; "
                        + "Launch Rig tries again.", key: Self.actionKey)
                return false
            }
        }
        for step in plan.steps() {
            guard await actions.perform(step, key: Self.actionKey, success: "Starting the \(name) rig's seats") else {
                return false
            }
        }
        await launched(name)
        return true
    }
}
extension NewRigStore: Identifiable {}
