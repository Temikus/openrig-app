import Foundation
import Observation
import RigClient
import RigDomain

/// New role: one line from the person, a draft from the kernel's lead, then a role saved to the library.
///
/// The request is a queue row to the kernel's lead (work, so it survives a restart), naming a folder this store owns
/// and the files to write there (`RoleDraft.ask`). The store watches that folder for `READY` and checks the row's
/// state every few seconds, so a refusal shows too. It never reads the lead's screen.
@MainActor @Observable
final class NewRoleStore {
    enum Phase: Equatable {
        case idle
        case drafting
        case drafted
        case failed(Failure)
        case saving
    }

    /// A failure in plain words with what to do next; `detail` holds OpenRig's own words, for a tooltip.
    struct Failure: Equatable {
        var message: String
        var detail: String?
    }

    /// What Save does with the role: pick it in Add Seat, or give it to the seat whose detail opened New role.
    enum Purpose: Equatable {
        case addSeat
        case seat(RigDraft.Seat.ID)
    }

    /// The kernel's lead: it pilots the person's intent and designs topology (`openrig-architect`).
    static let drafter = "advisor-lead@kernel"
    static let actionKey = "newrole"
    /// How long a draft may take before the panel says it didn't come.
    static let patience: Duration = .seconds(600)

    let purpose: Purpose
    var line: String
    var draft: RoleDraft?
    /// The draft as it came back, to tell whether the person has edited it.
    private var received: RoleDraft?
    /// Counts drafts that came back: role.md's editor starts afresh, its undo steps gone, for each.
    private(set) var draftNumber = 0
    private(set) var phase = Phase.idle
    /// When the current request went out, for the elapsed time.
    private(set) var started: Date?
    /// The request row's state at the last check; nil before the first.
    private(set) var askState: String?
    private var requests = RoleRequests()
    /// Every `queue create` and close, one at a time.
    private let queue = OneAtATime()
    /// The skills a role can name, found once.
    private(set) var available: [SkillChoice] = []
    private(set) var saveError: Failure?
    /// The role.md editor has focus: Return and Esc are its own.
    var guidanceFocused = false
    /// The skill filter has focus: Return and Esc are its own.
    var filterFocused = false
    /// The request field has focus: Return drafts the first time and never saves.
    var requestFocused = false
    /// Where `rig specs add` put the role, once it did: Save only looks for it in the list after that.
    private(set) var saved: URL?

    private let rig: NewRigStore
    private let actions: ActionStore
    private var folder: URL?
    private var waiting: Task<Void, Never>?

    init(rig: NewRigStore, actions: ActionStore, purpose: Purpose, line: String = "") {
        self.rig = rig
        self.actions = actions
        self.purpose = purpose
        self.line = line
        if let shared = rig.sharedRoleFolder {
            available = RoleDraft.availableSkills(shared: shared, project: rig.folder, catalog: rig.skillCatalog)
        }
        actions.clear(Self.actionKey)
    }

    var unknownSkills: Set<String> { Set(draft?.unknownSkills(available: available) ?? []) }

    var problems: [String] {
        guard let draft else { return [] }
        return draft.problems(roles: Set(rig.roleLibrary.map(\.name)), taken: rig.specFolderNames)
    }

    /// The person changed the draft since it came back: Draft Again and Cancel ask first.
    var isEdited: Bool { draft != nil && draft != received }

    /// Cancel would lose a draft not yet saved, or a request still being drafted or open.
    var hasWork: Bool { (draft != nil && saved == nil) || phase == .drafting || requestOpen }

    /// A request is still open in the lead's queue, also after the panel stopped waiting for it (a timeout).
    var requestOpen: Bool { requests.row != nil }

    /// A request is being sent: Draft Again waits for it. After Cancel, the row it makes is then withdrawn.
    var sending: Bool { requests.creating }

    /// The footer's Return goes to a field instead of Save.
    var ownsReturn: Bool { guidanceFocused || filterFocused || requestFocused }
    /// The footer's Esc goes to a field instead of Cancel.
    var ownsEscape: Bool { guidanceFocused || filterFocused }

    /// Where the role will be saved, for the panel to say.
    var savedPath: String? {
        draft.map { rig.specsRoot.appending(path: $0.name).path(percentEncoded: false) }
    }

    /// The seat Save gives the role to, while it is still in the rig.
    var seat: RigDraft.Seat? {
        if case .seat(let id) = purpose { rig.seat(id) } else { nil }
    }

    /// The draft's name, or "the role" while it has none.
    var name: String {
        guard let name = draft?.name, !name.isEmpty else { return "the role" }
        return name
    }

    /// The primary button's title. After a save the role is only being looked for again.
    var saveTitle: String {
        if saved != nil { return "Try Again" }
        if let seat { return "Save and Give to the \(seat.member) Seat" }
        return "Save Role"
    }

    /// What Save does, for the footer while nothing else needs saying.
    var saveText: String {
        if let seat { return "Saves \(name) to your library and gives it to the \(seat.member) seat." }
        if case .seat = purpose { return "Saves \(name) to your library. Its seat is no longer in this rig." }
        return "Saves \(name) to your library and picks it in Add Seat."
    }

    /// What the seat keeps when it takes the role, for the Defaults caption: they apply to seats added later.
    var seatKeeps: String? {
        guard let seat else { return nil }
        var parts = [Runtime.label(seat.runtime)]
        if let model = seat.model { parts.append(model) }
        if let effort = seat.effort { parts.append(ModelChoices.effortLabel(effort)) }
        return "For seats added later. The \(seat.member) seat keeps \(parts.joined(separator: " · "))"
            + (seat.model == nil ? " and takes this role's model." : ".")
    }

    /// "Draft Role" until a draft came back or a try failed; then "Draft Again".
    var draftTitle: String {
        if draft != nil { return "Draft Again" }
        if case .failed = phase { return "Draft Again" }
        return "Draft Role"
    }

    /// A prepared draft stands in for the kernel's lead (DEBUG), so the kernel isn't needed.
    var needsKernel: Bool { Self.cannedDraft == nil }

    /// Why Draft Role can't run now; nil when it can.
    var draftBlocker: String? {
        if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Say what the role should do." }
        if sending { return "Sending the request to the kernel's lead…" }
        if needsKernel, let notice = rig.kernel.notice { return notice }
        return nil
    }

    // MARK: Drafting

    func draftRole() {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draftBlocker == nil, phase != .drafting, let closes = requests.draft(creates: needsKernel) else { return }
        stopWaiting()
        closes.forEach(withdraw)
        phase = .drafting
        saveError = nil
        started = .now
        askState = nil
        waiting = Task { await self.run(line) }
    }

    /// Cancel Draft: withdraws the request and keeps any earlier draft.
    func cancel() {
        requests.withdraw().forEach(withdraw)
        stopWaiting()
        if phase == .drafting { phase = draft == nil ? .idle : .drafted }
    }

    /// Removes the drafting folder, for when the panel closes, and withdraws a request still open: its folder is gone.
    func discard() {
        requests.withdraw().forEach(withdraw)
        stopWaiting()
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    /// Closes `row` as canceled once earlier queue work is done, so it doesn't sit in the kernel lead's queue.
    private func withdraw(_ row: String) {
        let actions = actions
        queue.add {
            let ok = await actions.perform(
                .close(id: row, reason: .canceled, target: nil, resolution: "The person withdrew the request."),
                key: Self.actionKey, success: "Withdrew the request to the kernel's lead")
            self.requests.closed(row, ok: ok)
        }
    }

    private enum Sent {
        case row(String?)
        case withdrawn
        case notClosed(detail: String?)
        case failed(detail: String?)
    }

    /// Runs on `queue`. It keeps going after Cancel, so a row it makes is closed, not left open.
    private func create(_ line: String, body: String) async -> Sent {
        switch requests.startCreate() {
        case .withdrawn: return .withdrawn
        case .notClosed: return .notClosed(detail: failedSaying())
        case .send: break
        }
        let result = await actions.result(
            of: .create(
                destination: Self.drafter, summary: "Draft a role for New Rig: \(line.prefix(80))", body: body,
                priority: .routine),
            key: Self.actionKey, success: "Sent the request to the kernel's lead")
        let made = result.flatMap { RoleAsk.created(from: $0.stdout) }
        if let late = requests.created(made) {
            withdraw(late)
            return .withdrawn
        }
        return result == nil ? .failed(detail: failedSaying()) : .row(made)
    }

    /// OpenRig's words for the last queue operation that failed.
    private func failedSaying() -> String? {
        if case .failed(let said)? = actions.status[Self.actionKey] { said } else { nil }
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
    }

    private func fail(_ message: String, detail: String? = nil) {
        phase = .failed(Failure(message: message, detail: detail))
        announce(message, urgent: true)
    }

    private func run(_ line: String) async {
        let fm = FileManager.default
        if let folder { try? fm.removeItem(at: folder) }
        let folder = fm.temporaryDirectory.appending(path: "OpenRig-NewRole-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            fail(
                "Couldn't make a folder for the draft. Check the disk has space, then Draft Again.",
                detail: error.localizedDescription)
            return
        }
        self.folder = folder
        let (wakes, wake) = AsyncStream<Void>.makeStream()
        let watcher = Self.watch(folder, wake: wake)
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                wake.yield()
            }
        }
        defer {
            watcher?.cancel()
            ticker.cancel()
            wake.finish()
        }
        if let canned = Self.cannedDraft {
            // DEBUG: a prepared folder stands in for the kernel's lead, so a test costs no tokens.
            askState = "in-progress"
            Task {
                try? await Task.sleep(for: .seconds(1))
                for name in (try? fm.contentsOfDirectory(atPath: canned.path)) ?? [] {
                    try? fm.copyItem(at: canned.appending(path: name), to: folder.appending(path: name))
                }
            }
        } else {
            let body = RoleDraft.ask(
                line: line, project: (rig.folder ?? folder).path(percentEncoded: false),
                folder: folder.path(percentEncoded: false), skills: available)
            let sent = await queue.add { await self.create(line, body: body) }.value
            if Task.isCancelled { return }
            let made: String?
            switch sent {
            case .withdrawn: return
            case .notClosed(let detail):
                fail(
                    "Couldn't withdraw the earlier request, so no new one was sent. Draft Again to try again.",
                    detail: detail)
                return
            case .failed(let detail):
                // The footer shows this failure in plain words, not OpenRig's.
                actions.clear(Self.actionKey)
                fail(
                    "Couldn't send the request to the kernel's lead. Check the kernel rig is running, then Draft "
                        + "Again.", detail: detail.map { "rig queue create: \($0)" })
                return
            case .row(let row): made = row
            }
            guard made != nil else {
                // Without the row's id, Cancel can't withdraw it and a refusal can't show: say so now.
                fail(
                    "The request reached the kernel's lead, but this panel can't follow it. Draft Again to send one it "
                        + "can follow. The first stays on the kernel rig's Queue board.",
                    detail: "rig queue create didn't return the row's id. The row is in \(Self.drafter)'s queue.")
                return
            }
            if let closed = await checkRow() {
                failClosed(closed)
                return
            }
        }
        let deadline = ContinuousClock.now + Self.patience
        for await _ in wakes {
            if Task.isCancelled { return }
            if fm.fileExists(atPath: folder.appending(path: RoleDraft.Files.ready).path) {
                do {
                    let read = try RoleDraft.read(from: folder)
                    draft = read
                    received = read
                    draftNumber += 1
                    // The old editor goes without resigning focus.
                    guidanceFocused = false
                    phase = .drafted
                    announce("Draft ready: \(read.name.isEmpty ? "unnamed role" : read.name)")
                } catch {
                    fail(
                        "The draft came back incomplete: \(error.message) Draft Again.",
                        detail: folder.path(percentEncoded: false))
                }
                requests.answered()
                return
            }
            if let closed = await checkRow() {
                failClosed(closed)
                return
            }
            if ContinuousClock.now > deadline {
                fail(
                    "No draft came back in \(Int(Self.patience.components.seconds / 60)) minutes. The request is still "
                        + "in the kernel's lead's queue. Draft Again sends a new one and withdraws the old one.",
                    detail: "The request is open in \(Self.drafter)'s queue.")
                return
            }
        }
    }

    private func failClosed(_ resolution: String?) {
        requests.answered()
        fail(RoleAsk.refusal(resolution))
    }

    /// Reads the row's state for the progress line. Returns its resolution (or nil inside) once it closed without
    /// READY; nil while it is open or can't be read.
    private func checkRow() async -> String?? {
        guard let rowID = requests.row, let cli = actions.cli,
            let out = try? await cli.run(arguments: ["queue", "show", rowID, "--json"]),
            // Cancel or Draft Again came meanwhile: this check is for a request no longer followed.
            !Task.isCancelled
        else { return nil }
        struct Row: Decodable {
            var state: String
            var resolution: String?
        }
        guard let row = try? JSONDecoder().decode(Row.self, from: Data(out.stdout.utf8)) else { return nil }
        askState = row.state
        // Any closed state counts (done, handed off): only an open row is still being drafted.
        return RoleAsk.isClosed(state: row.state) ? .some(row.resolution) : nil
    }

    /// Wakes on every change in `folder` (a file written, renamed or removed).
    private nonisolated static func watch(_ folder: URL, wake: AsyncStream<Void>.Continuation)
        -> DispatchSourceFileSystemObject?
    {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: .main)
        source.setEventHandler { wake.yield() }
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }

    private static var cannedDraft: URL? {
        #if DEBUG
            ProcessInfo.processInfo.environment["OPENRIG_DEBUG_NEWROLE_DRAFT"].map { URL(filePath: $0) }
        #else
            nil
        #endif
    }

    // MARK: Saving

    /// Checks the role with OpenRig (`rig agent validate`) and saves it to the person's library (`rig specs add`).
    /// Returns the role once the library lists it. Once saved, a second call only looks for it again.
    func save() async -> Role? {
        guard let draft else { return nil }
        if let saved { return await find(saved, draft.name) }
        guard let cli = actions.cli else { return nil }
        // A failed read of the roles clears the shared folder a new role imports; read them again first. The name is
        // checked after, against the roles that read finds.
        if rig.sharedRoleFolder == nil { await rig.loadRoles() }
        if let problem = problems.first {
            // The footer shows it, and Save stays off until it is fixed.
            announce(problem, urgent: true)
            return nil
        }
        guard let shared = rig.sharedRoleFolder else {
            return failSave(
                "OpenRig's roles couldn't be read, so the role can't be saved yet. Save again; if it fails again, check "
                    + "Settings › Connection.",
                detail: rig.rolesError)
        }
        phase = .saving
        saveError = nil
        defer { if phase == .saving { phase = .drafted } }
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appending(path: "OpenRig-NewRole-save-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: parent) }
        let staged = parent.appending(path: draft.name)
        do {
            try draft.write(into: staged, shared: shared, available: available)
        } catch {
            return failSave(
                "Couldn't write the role's files. Check the disk has space, then save again.",
                detail: error.localizedDescription)
        }
        let spec = staged.appending(path: RoleDraft.Files.agent).path(percentEncoded: false)
        // Nothing is added to the library unless OpenRig checked the role and said it is valid.
        let command = "rig agent validate \(spec) --json"
        let out: CLIResult
        do {
            out = try await cli.run(arguments: ["agent", "validate", spec, "--json"])
        } catch {
            return failSave(
                "OpenRig couldn't check the role, so it wasn't saved. Save again; if it fails again, check Settings › "
                    + "Connection.", detail: "\(command): \(error.localizedDescription)")
        }
        switch RoleDraft.validation(stdout: out.stdout, status: out.status) {
        case .valid: break
        case .invalid(let errors):
            return failSave(
                "OpenRig found a problem in the role: \(errors.joined(separator: "; ")). Fix it above, then save "
                    + "again.", detail: command)
        case .noAnswer:
            let said = [out.stderr, out.stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            return failSave(
                "OpenRig couldn't check the role, so it wasn't saved. Save again; if it fails again, check Settings › "
                    + "Connection.",
                detail: "\(command): " + (said.first { !$0.isEmpty } ?? "no output (exit \(out.status))"))
        }
        guard
            let added = await actions.result(
                of: .addSpec(folder: staged.path(percentEncoded: false)), key: Self.actionKey,
                success: "Saved the \(draft.name) role to your library")
        else {
            var detail = "rig specs add"
            if case .failed(let said)? = actions.status[Self.actionKey] { detail += ": \(said)" }
            actions.clear(Self.actionKey)
            return failSave(
                "Couldn't save the role to your library. Try again; if it fails again, check Settings › Connection.",
                detail: detail)
        }
        struct Added: Decodable { var path: String? }
        let path = (try? JSONDecoder().decode(Added.self, from: Data(added.stdout.utf8)))?.path
        let saved = URL(filePath: path ?? rig.specsRoot.appending(path: draft.name).path)
        self.saved = saved
        return await find(saved, draft.name)
    }

    /// The saved role, once the library lists it. Until then the footer offers Try Again, and the panel All Seats.
    private func find(_ saved: URL, _ name: String) async -> Role? {
        phase = .saving
        saveError = nil
        defer { if phase == .saving { phase = .drafted } }
        if let role = await rig.addedRole(at: saved) { return role }
        let next =
            if let seat {
                "Try Again to give it to the \(seat.member) seat. All Seats keeps it in your library only."
            } else {
                "Try Again, or go back to All Seats and pick it in Add Seat later."
            }
        return failSave(
            "\(name) is in your library, but the role list hasn't caught up. " + next,
            detail: saved.path(percentEncoded: false))
    }

    private func failSave(_ message: String, detail: String?) -> Role? {
        saveError = Failure(message: message, detail: detail)
        announce(message, urgent: true)
        return nil
    }
}
