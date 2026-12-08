import Foundation
import Observation
import RigClient
import RigDomain
import RigModel
import SwiftUI

/// Teach Rig, for Needs You: which rigs' seats lack the human-asks skill, the files that would change, and making them.
/// Everything goes through OpenRig's own commands and folders (PLAN.md, "Teach Rig").
@MainActor @Observable
final class TeachStore {
    /// Each rig's Claude Code and Codex seats, as `rig skill loadout --seat` reports them.
    private(set) var seats: [String: [TeachRig.SeatSkills]] = [:]
    /// Each rig's Claude Code and Codex seats whose loadout couldn't be read, so they aren't counted as taught.
    private(set) var unread: [String: [String]] = [:]
    var dismissed: Set<String> {
        didSet { UserDefaults.standard.set(Array(dismissed).sorted(), forKey: "teachDismissed") }
    }
    /// The last error or result line, for the sheet.
    var status: String?
    private(set) var working = false

    init() {
        dismissed = Set(UserDefaults.standard.stringArray(forKey: "teachDismissed") ?? [])
    }

    var lacking: [String: [String]] { seats.mapValues(TeachRig.lacking) }

    /// The app's own copy of the skill.
    static var bundledSkill: URL? { Bundle.main.resourceURL?.appending(path: "Skills/\(TeachRig.skill)") }

    /// Reads the seats of each rig that has an ask not in the format.
    func refresh(rigs names: [String], app: AppStore) async {
        guard let cli = app.actions.cli else { return }
        for name in names {
            guard let store = app.rigStore(named: name) else { continue }
            if store !== app.rig { await store.refresh() }
            var found: [TeachRig.SeatSkills] = []
            var failed: [String] = []
            for seat in store.graph?.seats ?? [] {
                guard let session = seat.sessionName, ["claude-code", "codex"].contains(seat.runtime ?? "") else {
                    continue
                }
                if let out = try? await cli.run(arguments: ["skill", "loadout", "--seat", session, "--json"]),
                    let report = try? JSONDecoder().decode(TeachRig.SeatSkills.self, from: Data(out.stdout.utf8))
                {
                    found.append(report)
                } else {
                    failed.append(session)
                }
            }
            seats[name] = found
            unread[name] = failed
        }
    }

    // MARK: The plan

    /// OpenRig's managed skill catalog (`skills.root`).
    func catalogRoot(_ cli: RigCLI) async -> String {
        let out = try? await cli.run(arguments: ["config", "get", "skills.root"])
        let root = out?.succeeded == true ? out?.stdout ?? "" : ""
        return root.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".openrig/skills").path : root
    }

    func catalogState(root: String) -> TeachRig.Catalog {
        let fm = FileManager.default
        let folder = URL(filePath: root).appending(path: TeachRig.skill)
        let have = try? Data(contentsOf: folder.appending(path: "SKILL.md"))
        let mine = Self.bundledSkill.flatMap { try? Data(contentsOf: $0.appending(path: "SKILL.md")) }
        let ours = have.map { $0 == mine || String(decoding: $0, as: UTF8.self).contains("owner: openrig-app") }
        // Apply deletes the folder before copying, so one the app didn't write stops the plan, in a repo or not.
        if fm.fileExists(atPath: folder.path), ours != true { return .differs(ours: false) }
        guard fm.fileExists(atPath: (root as NSString).appendingPathComponent(".git")) else { return .notARepo }
        guard let have else { return .without }
        return have == mine ? .current : .differs(ours: true)
    }

    func plan(for rig: String, root: String) -> TeachRig.Plan {
        let folders = TeachRig.projectFolders(seats[rig] ?? [])
        var projects: [String: String?] = [:]
        var unreadable: [String] = []
        for dir in folders {
            let file = URL(filePath: dir).appending(path: "project.yaml")
            if !FileManager.default.fileExists(atPath: file.path) {
                projects[dir] = .some(nil)
            } else if let text = try? String(contentsOf: file, encoding: .utf8) {
                projects[dir] = text
            } else {
                unreadable.append(dir)
            }
        }
        return TeachRig.plan(
            catalog: catalogState(root: root), catalogRoot: root, projects: projects, unreadable: unreadable)
    }

    // MARK: Making the changes

    /// Runs each step, stopping at the first that fails. True when all ran.
    func apply(_ plan: TeachRig.Plan, root: String) async -> Bool {
        working = true
        defer { working = false }
        do {
            for step in plan.steps {
                switch step {
                case .initCatalog(let dir):
                    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    try await git(dir, ["init", "--quiet"])
                case .commitSkill(let folder, let updating):
                    guard let source = Self.bundledSkill else { throw TeachError("The app has no copy of the skill.") }
                    let target = URL(filePath: folder)
                    try? FileManager.default.removeItem(at: target)
                    try FileManager.default.copyItem(at: source, to: target)
                    try await git(root, ["add", TeachRig.skill])
                    // Only the skill's folder: anything else the person staged in the catalog stays staged. After a
                    // run that stopped later, the skill is already committed and there's nothing to commit.
                    if try await git(root, ["diff", "--cached", "--quiet", "--", TeachRig.skill], allowFailure: true) {
                        break
                    }
                    let verb = updating ? "Update" : "Add"
                    try await git(
                        root,
                        ["commit", "--quiet", "-m", "\(verb) \(TeachRig.skill) (OpenRig app)", "--", TeachRig.skill])
                case .selectInProject(let path, _):
                    let url = URL(filePath: path)
                    let text = try? String(contentsOf: url, encoding: .utf8)
                    if let new = try TeachRig.projectYAML(selecting: text) {
                        try new.write(to: url, atomically: true, encoding: .utf8)
                    }
                }
            }
            status = "Done. The seats get the skill when the rig next starts from its spec."
            return true
        } catch {
            status = "Stopped: \(error.localizedDescription)"
            return false
        }
    }

    /// Runs git in `dir`. True when it exits 0; otherwise throws its error, or returns false with `allowFailure`.
    @discardableResult
    private func git(_ dir: String, _ arguments: [String], allowFailure: Bool = false) async throws -> Bool {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", dir] + arguments
        let err = Pipe()
        process.standardError = err
        process.standardOutput = Pipe()
        try process.run()
        await Task.detached { process.waitUntilExit() }.value
        guard process.terminationStatus == 0 else {
            if allowFailure { return false }
            let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw TeachError("git \(arguments.first ?? ""): \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return true
    }

    // MARK: The restart

    /// The rig's spec in the person's library: a rig spec of theirs named after the rig, as New Rig saves it.
    func savedSpec(for rig: String, cli: RigCLI) async -> String? {
        struct Entry: Decodable {
            var kind: String
            var name: String
            var sourceType: String
            var sourcePath: String
        }
        guard let out = try? await cli.run(arguments: ["specs", "ls", "--json"]),
            let entries = try? JSONDecoder().decode([Entry].self, from: Data(out.stdout.utf8))
        else { return nil }
        return entries.first { $0.kind == "rig" && $0.name == rig && $0.sourceType == "user_file" }?.sourcePath
    }

    /// `rig down <rig> --delete`, then `rig up <spec>`, then one line to each seat that now has the skill.
    func restart(_ rig: String, spec: String, app: AppStore) async {
        guard let cli = app.actions.cli else { return }
        working = true
        defer { working = false }
        for command in TeachRig.restartCommands(rig: rig, spec: spec, seats: seats[rig] ?? []) {
            let out = try? await cli.run(arguments: command)
            guard out?.succeeded == true else {
                status = "rig \(command.prefix(2).joined(separator: " ")) failed: \(out?.stderr ?? "no answer")"
                // After the delete, the rig is gone: say how to bring it back.
                if command.first == "up" {
                    status! += "\n\(rig) was removed. To start it again: rig \(command.joined(separator: " "))"
                }
                return
            }
        }
        await app.refreshNow()
        await refresh(rigs: [rig], app: app)
        for report in seats[rig] ?? [] where report.hasSkill {
            _ = try? await cli.run(arguments: [
                "send", report.seat.sessionName,
                "Your seat now has the human-asks skill: read it before you ask the person anything.",
            ])
        }
        let missing = lacking[rig] ?? []
        let unchecked = unread[rig] ?? []
        status =
            if !missing.isEmpty {
                "\(rig) started again, but OpenRig doesn't list the skill for \(missing.joined(separator: ", "))."
            } else if !unchecked.isEmpty {
                "\(rig) started again, but the app couldn't check the skill for \(unchecked.joined(separator: ", "))."
            } else {
                "\(rig) started again from its spec, and every supported seat (Claude Code and Codex) has the skill."
            }
    }
}

struct TeachError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// MARK: - Views

/// Under the Needs You list: one quiet line per rig whose decisions don't follow the format and whose seats lack the
/// skill.
struct TeachPrompts: View {
    let asks: [QItem]
    @Environment(AppStore.self) private var app
    @State private var teaching: String?

    /// Rigs with a decision that doesn't follow the format, whose seats are read. A dismissed rig isn't read again.
    private var flaggedRigs: [String] {
        Array(
            Set(
                asks.filter { !askGaps($0, me: app.me).followsFormat }.compactMap {
                    rigName(ofSession: askedBy($0, me: app.me))
                })
        ).filter { !app.teach.dismissed.contains($0) }.sorted()
    }

    var body: some View {
        let teach = app.teach
        let rigs = rigsToTeach(asks, me: app.me, lacking: teach.lacking, dismissed: teach.dismissed)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rigs, id: \.self) { rig in
                HStack(spacing: 6) {
                    Text("\(rig)'s decisions don't use the format.")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("Teach Rig") { teaching = rig }
                        .controlSize(.small)
                        .accessibilityLabel("Teach \(rig)")
                    Button {
                        teach.dismissed.insert(rig)
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Don't offer this for \(rig) again")
                    .accessibilityLabel("Dismiss Teach for \(rig)")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, rigs.isEmpty ? 0 : 8)
        // Read again every 30 s: the CLI may not be found yet at first, and seats gain the skill or join later.
        .task(id: flaggedRigs) {
            while !Task.isCancelled {
                await teach.refresh(rigs: flaggedRigs, app: app)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .sheet(item: Binding(get: { teaching.map({ TeachTarget(rig: $0) }) }, set: { teaching = $0?.rig })) { target in
            TeachSheet(rig: target.rig)
                .environment(app)
        }
    }
}

private struct TeachTarget: Identifiable {
    var rig: String
    var id: String { rig }
}

/// The files Teach Rig will create or change, a confirm, then the restart that loads the skill.
struct TeachSheet: View {
    let rig: String
    @Environment(AppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var root = ""
    @State private var plan: TeachRig.Plan?
    @State private var applied = false
    @State private var spec: String?
    @State private var confirmRestart = false
    /// The rig's own store, read here: another rig's from `rigStore(named:)` starts with no seats.
    @State private var store: RigStore?
    @State private var splitRelative = false

    var body: some View {
        let teach = app.teach
        VStack(alignment: .leading, spacing: 14) {
            Text("Teach \(rig) the decision format").font(.title3.bold())
            Text(
                "Adds the human-asks skill to OpenRig's skill catalog and selects it in each seat's project. "
                    + "Nothing changes for running seats: they get it when \(rig) next starts from its spec"
                    + (spec == nil && plan != nil
                        ? ". \(rig) has no saved spec in your library, so start it again yourself." : ".")
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if let plan {
                if !plan.problems.isEmpty {
                    ForEach(plan.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                } else if plan.steps.isEmpty {
                    Text("The catalog and every project are already set up.").foregroundStyle(.secondary)
                } else {
                    Text(applied ? "Made these changes:" : "This will:").font(.headline)
                    ForEach(Array(plan.steps.enumerated()), id: \.offset) { _, step in
                        StepRow(step: step, root: root)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
            if let status = teach.status { Text(status).font(.callout).textSelection(.enabled) }
            // Offered only with a saved spec to start from: without one, rig down --delete can't be undone here.
            if applied || plan?.steps.isEmpty == true, plan?.ready == true, spec != nil { restartSection }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(applied || plan?.steps.isEmpty == true ? "Done" : "Cancel", role: .cancel) { dismiss() }
                if !applied, let plan, plan.ready, !plan.steps.isEmpty {
                    Button("Make These Changes") {
                        Task { applied = await teach.apply(plan, root: root) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(teach.working)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .frame(minHeight: 320)
        .task {
            teach.status = nil
            guard let cli = app.actions.cli else { return }
            root = await teach.catalogRoot(cli)
            // The spec before the plan: the text above reads "no saved spec" once the plan is in.
            spec = await teach.savedSpec(for: rig, cli: cli)
            plan = teach.plan(for: rig, root: root)
            if let spec, Set((teach.seats[rig] ?? []).map(\.seat.cwd)).count > 1,
                let text = try? String(contentsOfFile: spec, encoding: .utf8)
            {
                splitRelative = TeachRig.specHasRelativeCwd(text)
            }
            if let fresh = app.rigStore(named: rig) {
                if fresh !== app.rig { await fresh.refresh() }
                store = fresh
            }
        }
        .confirmationDialog(
            "Restart \(rig) from its spec?", isPresented: $confirmRestart, titleVisibility: .visible
        ) {
            Button("Restart \(rig)", role: .destructive) {
                guard let spec else { return }
                Task {
                    // The seats again, just before: one may have started work since the sheet read them. A failed read
                    // keeps the old graph, so only a read that landed counts.
                    let before = store?.lastUpdated
                    await store?.refresh()
                    guard let store, store.error == nil, let read = store.lastUpdated, read != before else {
                        teach.status = "Not restarted: couldn't read \(rig)'s seats again. Try again."
                        return
                    }
                    if let block = TeachRig.restartBlock(
                        seats: store.graph?.seats, hasSpec: true, splitRelative: splitRelative)
                    {
                        teach.status = "Not restarted: \(block.message)"
                    } else {
                        await teach.restart(rig, spec: spec, app: app)
                    }
                }
            }
        } message: {
            Text(
                "Every seat in \(rig) starts a fresh conversation and loses what it was doing. This runs rig down "
                    + "\(rig) --delete, then rig up on its saved spec. OpenRig may take a snapshot, but a deleted rig "
                    + "can't be restored from it."
            )
        }
    }

    @ViewBuilder private var restartSection: some View {
        let block = TeachRig.restartBlock(
            seats: store?.graph?.seats, hasSpec: spec != nil, splitRelative: splitRelative)
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            Button("Restart \(rig) from Its Spec…") { confirmRestart = true }
                .disabled(block != nil || app.teach.working)
            if let block {
                Text(block.message).font(.caption).foregroundStyle(.secondary)
            } else if let spec {
                Text("Uses \(spec). Every seat starts a fresh conversation.").font(.caption).foregroundStyle(
                    .secondary)
            }
        }
    }
}

private struct StepRow: View {
    let step: TeachRig.Step
    let root: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private var title: String {
        switch step {
        case .initCatalog: "Set up OpenRig's skill catalog (a Git folder)"
        case .commitSkill(_, let updating):
            updating ? "Update the skill in the catalog, and commit it" : "Add the skill to the catalog, and commit it"
        case .selectInProject(_, let creating):
            creating ? "Create the project's project.yaml, selecting the skill" : "Select the skill in project.yaml"
        }
    }

    private var detail: String {
        switch step {
        case .initCatalog(let dir): "git -C \(dir) init"
        case .commitSkill(let folder, _): "\(folder)/SKILL.md · git commit in \(root)"
        case .selectInProject(let path, _): "\(path) · install.skills: human-asks"
        }
    }
}
