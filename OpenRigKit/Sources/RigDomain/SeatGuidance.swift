import Foundation
import Yams

/// What a seat reads when it starts, layer by layer, and the skills it gets: the New Rig seat detail.
///
/// The layers follow OpenRig's own assembly (`resolveStartup` in the daemon, and the startup guide's layering model):
/// the role (agent spec, then its profile), culture (OpenRig's default, then the rig's `culture_file`), the rig's,
/// the pod's and the member's startup files, then OpenRig's own start files. The project's instruction file comes
/// first: the harness reads it when it starts, with OpenRig's merged layers inside it, before any file is sent.
public struct GuidanceLayer: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        case project, role, culture, rig, pod, seat, notes, openRig
    }

    public var kind: Kind
    public var name: String
    /// A few words for the collapsed header: who shares it.
    public var what: String
    public var files: [GuidanceFile]
    /// The rest of the explanation, shown open.
    public var detail: String? = nil
    /// What to say when `files` is empty, and what happens then.
    public var missing: String? = nil
    /// The role's own description, for the Role layer.
    public var about: String? = nil

    public var id: Kind { kind }
    /// Only seat notes are edited here; every other layer is a file other seats or rigs share.
    public var isEditable: Bool { kind == .notes }

    /// The header's file column: "guidance/role.md +1", or "none yet".
    public var fileSummary: String {
        guard let first = files.first else { return "none yet" }
        return files.count > 1 ? "\(first.path) +\(files.count - 1)" : first.path
    }
}

/// One startup file, where it comes from and how it reaches the seat.
public struct GuidanceFile: Sendable, Equatable {
    public enum Delivery: Sendable, Equatable {
        /// Typed into the seat's terminal once it is ready (`send_text`).
        case sent
        /// Merged as a managed block into the named instruction file (`guidance_merge`).
        case merged(into: String)
        /// Installed into the seat's skills (`skill_install`).
        case skill
        /// The project's own file, read by the harness.
        case readByHarness
        /// The project's own file, which a community harness may or may not read.
        case leftToHarness
        /// A community harness's merge or skill, which OpenRig skips.
        case notPlaced
        /// A community harness's text file, typed into its first message at launch.
        case firstMessage
        /// A community harness's text file after the first, when its preset has no `first_input`.
        case notDelivered
        /// A community harness's later text file, when its preset couldn't be read.
        case firstMessageIfAllowed
        /// A community harness's text file left out of its first message, which holds 100 KiB.
        case overBudget
        /// A community harness's text file that is empty or missing, so nothing of it is sent.
        case nothingToSend
    }

    /// As the spec names it.
    public var path: String
    public var url: URL
    public var delivery: Delivery
    /// Installed with OpenRig, so an update replaces it: shown, not opened for editing.
    public var isOpenRigs = false

    public init(path: String, url: URL, delivery: Delivery) {
        self.path = path
        self.url = url
        self.delivery = delivery
    }

    /// Under OpenRig's shipped `daemon/specs` or `daemon/assets`. A project that is OpenRig's own source keeps its
    /// files; the library (`~/.openrig`) has no `daemon` folder.
    public static func isShipped(_ url: URL, project: URL?) -> Bool {
        let path = url.standardizedFileURL.path
        if let project, path.hasPrefix(project.standardizedFileURL.path + "/") { return false }
        return path.contains("/daemon/specs/") || path.contains("/daemon/assets/")
    }

    public var deliveryLabel: String {
        switch delivery {
        case .sent: "sent to the seat when it starts"
        case .merged(let file): "added to \(file)"
        case .skill: "installed as a skill"
        case .readByHarness: "read by the runtime first"
        case .leftToHarness: "read only if the runtime looks for it"
        case .notPlaced: "not placed"
        case .firstMessage: "in its first message"
        case .notDelivered: "not delivered"
        case .firstMessageIfAllowed: "in its first message, if its preset allows"
        case .overBudget: "not delivered: its first message is full"
        case .nothingToSend: "nothing to send: empty or missing"
        }
    }
}

/// How OpenRig delivers startup files to a seat's runtime. A community harness gets no merges or skills, only text
/// files in its first message (the daemon's `CommunityHarnessRuntimeAdapter`), unless its preset speaks `pi-rpc`.
public enum StartupDelivery: Sendable, Equatable {
    /// A built-in runtime, or a `pi-rpc` preset, which runs through Pi's adapter.
    case builtIn
    /// `first_input: true`: every text file goes into the first message, up to 100 KiB.
    case firstInput
    /// No `first_input`: only the first text file goes into the first message.
    case firstFileOnly
    /// A community harness whose preset couldn't be read.
    case unknown

    /// A community harness's delivery, from its preset file. Nil text (no readable file) is `unknown`.
    public static func preset(yaml: String?) -> StartupDelivery {
        guard let yaml, let preset = (try? Yams.compose(yaml: yaml))?.mapping else { return .unknown }
        if preset["protocol"]?.string == "pi-rpc" { return .builtIn }
        return preset["first_input"]?.bool == true ? .firstInput : .firstFileOnly
    }
}

/// A startup file's first lines, read from a bounded prefix so a large file costs little.
public enum FilePreview: Sendable, Equatable {
    case text(String)
    /// There, but not UTF-8 text, or it couldn't be read.
    case notText
    case missing

    public var exists: Bool { self != .missing }

    public static func read(_ url: URL, lines: Int = 12, bytes: Int = 16_384) -> FilePreview {
        read(url, lines: lines, bytes: bytes) { try $0.read(upToCount: $1) }
    }

    /// `prefix` reads up to that many bytes, nil at the end: a seam for tests to fail the read.
    static func read(
        _ url: URL, lines: Int, bytes: Int, prefix: (FileHandle, Int) throws -> Data?
    ) -> FilePreview {
        let lines = max(0, lines)
        let bytes = max(0, bytes)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return FileManager.default.fileExists(atPath: url.path) ? .notText : .missing
        }
        defer { try? handle.close() }
        var data: Data
        do { data = try prefix(handle, bytes) ?? Data() } catch { return .notText }
        // The cut may split a character: drop its few bytes.
        var text = String(data: data, encoding: .utf8)
        while text == nil, !data.isEmpty, data.count > max(0, bytes - 4) {
            data.removeLast()
            text = String(data: data, encoding: .utf8)
        }
        guard let text else { return .notText }
        let first = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(lines)
        return .text(first.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// A skill the person can add to one seat.
public struct SkillChoice: Sendable, Equatable, Hashable, Identifiable {
    public enum Source: String, Sendable {
        /// An agent spec's skill pool the role imports (OpenRig's shared skills, for the built-in roles).
        case openRig = "OpenRig"
        case project = "Project"
        /// The managed skill catalog `rig skill loadout` reads (`~/.openrig/skills`).
        case library = "Your skills"
        /// Already beside rig.yaml in a spec New Rig saved.
        case rigSpec = "This rig's spec"
    }

    /// The pool's declared id, else the folder's name: the name OpenRig installs it under. A copy beside rig.yaml
    /// goes in a folder of this name.
    public var id: String
    /// The folder holding its SKILL.md.
    public var folder: URL
    public var source: Source
    /// SKILL.md's `description`.
    public var summary: String?

    public init(id: String, folder: URL, source: Source, summary: String? = nil) {
        self.id = id
        self.folder = folder
        self.source = source
        self.summary = summary
    }
}

/// Writing one seat's notes or skill beside rig.yaml failed. `message` says which and what to do.
public struct SeatFileFailure: Error, Equatable {
    public var seat: String
    /// Nil for the seat's notes.
    public var skill: String?
    public var reason: String
    /// The skill's name can't be a folder name beside rig.yaml (`RigDraft.isSafeName`).
    public var unsafeName = false

    public init(seat: String, skill: String?, reason: String, unsafeName: Bool = false) {
        self.seat = seat
        self.skill = skill
        self.reason = reason
        self.unsafeName = unsafeName
    }

    public var message: String {
        if let skill, unsafeName {
            return "Couldn't copy the \(skill) skill for \(seat): a skill's name can only use letters, digits, \".\", "
                + "\"_\" and \"-\". Rename its folder, or remove the skill in \(seat)'s detail, then Check Again."
        }
        guard let skill else {
            return "Couldn't save \(seat)'s seat notes beside the spec: \(reason) Check Again, and if it still "
                + "fails, check there's free disk space."
        }
        return "Couldn't copy the \(skill) skill for \(seat): \(reason) Check that its folder still holds a SKILL.md, "
            + "or remove the skill in \(seat)'s detail, then Check Again."
    }
}

extension RigDraft.Seat {
    public var hasNotes: Bool { !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// What the seat's detail adds, for its row: "notes · +1 skill". Nil when it adds nothing.
    public var extras: String? {
        var parts: [String] = []
        if hasNotes { parts.append("has notes") }
        if !addedSkills.isEmpty { parts.append("+\(addedSkills.count) skill\(addedSkills.count == 1 ? "" : "s")") }
        guard !parts.isEmpty else { return nil }
        let text = parts.joined(separator: " · ")
        return runtime == Runtime.terminal ? text + " (unused on Terminal)" : text
    }
}

/// Typing that counts as one undo: the same field, with no pause of `pause` seconds or more between changes.
public struct TypingBurst: Sendable, Equatable {
    public static let pause: TimeInterval = 1
    private var key: String?
    private var last: Date?

    public init() {}

    /// Records a change to `key` at `time`. True when it joins the burst before it; false starts a new one.
    public mutating func joins(_ key: String, at time: Date) -> Bool {
        defer {
            self.key = key
            last = time
        }
        guard key == self.key, let last else { return false }
        let gap = time.timeIntervalSince(last)
        return gap >= 0 && gap < Self.pause
    }

    /// The next change starts a new burst.
    public mutating func end() { key = nil }
}

/// A file the spec folder needs beside rig.yaml for a seat's notes and added skills.
public enum SeatFile: Sendable, Equatable {
    case text(String)
    /// A folder to copy whole.
    case folder(URL)
}

extension RigDraft {
    /// The folders beside rig.yaml that hold seat notes and added skills.
    public static let seatFolders = ["seat-notes", "seat-skills"]

    /// Where a seat's notes are written, beside rig.yaml.
    public static func notesPath(_ seat: Seat) -> String { "seat-notes/\(seat.id).md" }
    /// Where an added skill is copied, beside rig.yaml: one folder per seat, so two seats' skills with the same name
    /// (a project's and the catalog's) don't overwrite each other. OpenRig installs it under the folder's name.
    /// Nil unless the skill's and the seat's names are safe names (`isSafeName`), the rule `seatFileEntry` reads
    /// them back by: a skill's id comes from a pool's YAML or a folder's name.
    public static func skillPath(_ id: String, for seat: Seat) -> String? {
        guard isSafeName(id), isSafeName(seat.pod), isSafeName(seat.member) else { return nil }
        let path = "seat-skills/\(seat.id)/\(id)"
        let spec = URL(filePath: "/spec")
        let base = spec.appending(path: "seat-skills/\(seat.id)").standardizedFileURL.path
        guard base.hasPrefix("/spec/seat-skills/"),
            spec.appending(path: path).standardizedFileURL.path == base + "/" + id
        else { return nil }
        return path
    }

    /// One safe path component: ASCII letters, digits, ".", "_" and "-", not "." or "..". A pool's declared skill id
    /// that isn't one is ignored, and the skill's folder name is used.
    public static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && name.unicodeScalars.allSatisfy {
                $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0))
            }
    }

    /// A member startup file a spec New Rig saved holds for this seat.
    enum SeatFileEntry: Equatable {
        case notes(URL)
        case skill(SkillChoice)
    }

    /// `path` as this seat's notes or one of its added skills, checked as untrusted: the seat's pod and name are safe
    /// names, and the file, links resolved, stays in the seat's own `seat-notes` file or `seat-skills/<seat>` folder.
    /// Nil leaves it an ordinary startup file.
    static func seatFileEntry(_ path: String, of seat: Seat, in folder: String) -> SeatFileEntry? {
        guard isSafeName(seat.pod), isSafeName(seat.member) else { return nil }
        let base = URL(filePath: folder).standardizedFileURL.resolvingSymlinksInPath()
        if path == notesPath(seat) {
            let real = base.appending(path: path).resolvingSymlinksInPath()
            guard real.path == base.appending(path: notesPath(seat)).path else { return nil }
            return .notes(real)
        }
        let skills = base.appending(path: "seat-skills/\(seat.id)").path + "/"
        guard path.hasPrefix("seat-skills/\(seat.id)/"), path.hasSuffix("/SKILL.md") else { return nil }
        let folderPath = String(path.dropLast("/SKILL.md".count))
        let id = URL(filePath: folderPath).lastPathComponent
        guard isSafeName(id), skillPath(id, for: seat) == folderPath else { return nil }
        let real = base.appending(path: folderPath).resolvingSymlinksInPath()
        guard real.path.hasPrefix(skills), let choice = skill(at: real, source: .rigSpec, id: id) else { return nil }
        return .skill(choice)
    }

    /// The notes and added skills a spec New Rig saved gave this member, read back from its seat files.
    static func seatExtras(_ member: Node, of seat: Seat, in folder: String) -> (String, [SkillChoice]) {
        var notes = ""
        var skills: [SkillChoice] = []
        for file in member["startup"]?["files"]?.sequence ?? [] {
            switch file["path"]?.string.flatMap({ seatFileEntry($0, of: seat, in: folder) }) {
            case .notes(let url):
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                notes = text.trimmingCharacters(in: .whitespacesAndNewlines)
            case .skill(let choice): skills.append(choice)
            case nil: continue
            }
        }
        return (notes, skills)
    }

    /// A member without the seat files `seatExtras` read: the draft writes them again, once.
    func withoutSeatFiles(_ member: Node.Mapping, of seat: Seat) -> Node.Mapping {
        guard var startup = member["startup"]?.mapping, let files = startup["files"]?.sequence else { return member }
        let kept = files.filter { file in
            file["path"]?.string.flatMap { Self.seatFileEntry($0, of: seat, in: folder) } == nil
        }
        guard kept.count != files.count else { return member }
        var member = member
        startup["files"] = kept.isEmpty ? nil : Node(Array(kept))
        member["startup"] = startup.isEmpty ? nil : .mapping(startup)
        return member
    }

    /// A file one seat's notes or added skill needs beside rig.yaml. `path` is nil when the skill's name isn't safe.
    private struct SeatFileItem {
        var seat: Seat
        /// Nil for the notes.
        var skill: String?
        var path: String?
        var file: SeatFile
    }

    /// The one place that says which files a seat's notes and added skills need. A seat switched to Terminal keeps
    /// them too, for switching back: OpenRig delivers no files to a shell.
    private func seatFileItems(_ seat: Seat) -> [SeatFileItem] {
        var items: [SeatFileItem] = []
        if seat.hasNotes {
            let notes = seat.notes.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            items.append(SeatFileItem(seat: seat, path: Self.notesPath(seat), file: .text(notes)))
        }
        for skill in seat.addedSkills {
            items.append(
                SeatFileItem(
                    seat: seat, skill: skill.id, path: Self.skillPath(skill.id, for: seat),
                    file: .folder(skill.folder)))
        }
        return items
    }

    /// The member startup files a seat's notes and added skills add. Notes are sent, not merged: a merged block
    /// lands in the instruction file every seat in that folder reads, and these are for this seat only.
    func seatStartupFiles(_ seat: Seat) -> [Node] {
        seatFileItems(seat).compactMap { item in
            guard let path = item.path else { return nil }
            return switch item.file {
            case .text: Self.startupFile(path, hint: "send_text")
            case .folder: Self.startupFile(path + "/SKILL.md", hint: "skill_install")
            }
        }
    }

    private static func startupFile(_ path: String, hint: String) -> Node {
        .mapping(
            Node.Mapping([
                (Node("path"), Node(path)), (Node("delivery_hint"), Node(hint)),
                (Node("required"), Node("true", Tag(.bool))),
            ]))
    }

    /// The files beside rig.yaml that the seats' notes and added skills need, by path relative to the spec folder.
    public var seatFiles: [String: SeatFile] {
        var files: [String: SeatFile] = [:]
        for item in seats.flatMap(seatFileItems) {
            if let path = item.path { files[path] = item.file }
        }
        return files
    }

    /// Writes `seatFiles` into a spec folder. Earlier seat notes and skills there are replaced, so a removed one goes.
    /// Throws `SeatFileFailure`, naming the seat and skill.
    public func writeSeatFiles(into folder: URL) throws {
        let fm = FileManager.default
        for dir in Self.seatFolders { try? fm.removeItem(at: folder.appending(path: dir)) }
        for item in seats.flatMap(seatFileItems) {
            guard let path = item.path else {
                throw SeatFileFailure(seat: item.seat.member, skill: item.skill, reason: "", unsafeName: true)
            }
            let target = folder.appending(path: path)
            do {
                switch item.file {
                case .text(let text):
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try text.write(to: target, atomically: true, encoding: .utf8)
                case .folder(let source):
                    try Self.copySkill(
                        source, to: target, inside: folder.appending(path: "seat-skills/\(item.seat.id)"))
                }
            } catch {
                throw SeatFileFailure(seat: item.seat.member, skill: item.skill, reason: error.localizedDescription)
            }
        }
    }

    /// After a save, Launch puts the checked rig.yaml, seat notes and skills from the staged folder over the saved
    /// spec's; a seat folder the staged copy lacks goes. All or nothing: each is copied beside the saved one first,
    /// then all are swapped in, and a failed swap puts the old ones back.
    public static func replaceSavedSpec(_ saved: URL, from staged: URL) throws {
        try replaceSavedSpec(
            saved, from: staged, copy: { try FileManager.default.copyItem(at: $0, to: $1) },
            move: { try FileManager.default.moveItem(at: $0, to: $1) })
    }

    /// `copy` and `move` are seams for tests to fail a step.
    static func replaceSavedSpec(
        _ saved: URL, from staged: URL, copy: (URL, URL) throws -> Void, move: (URL, URL) throws -> Void
    ) throws {
        let fm = FileManager.default
        let tag = UUID().uuidString
        let items = ["rig.yaml"] + seatFolders
        guard fm.fileExists(atPath: staged.appending(path: "rig.yaml").path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: staged.appending(path: "rig.yaml").path])
        }
        var fresh: [String: URL] = [:]
        defer { for next in fresh.values { try? fm.removeItem(at: next) } }
        for item in items {
            let source = staged.appending(path: item)
            guard fm.fileExists(atPath: source.path) else { continue }
            let next = saved.appending(path: ".\(item).new-\(tag)")
            fresh[item] = next
            try copy(source, next)
        }
        var swapped: [(item: String, old: URL?)] = []
        do {
            for item in items {
                let target = saved.appending(path: item)
                var old: URL?
                if fm.fileExists(atPath: target.path) {
                    old = saved.appending(path: ".\(item).old-\(tag)")
                    try move(target, old!)
                }
                swapped.append((item, old))
                if let next = fresh[item] {
                    try move(next, target)
                    fresh[item] = nil
                }
            }
        } catch {
            for (item, old) in swapped.reversed() {
                let target = saved.appending(path: item)
                try? fm.removeItem(at: target)
                if let old { try? fm.moveItem(at: old, to: target) }
            }
            throw error
        }
        for case (_, let old?) in swapped { try? fm.removeItem(at: old) }
    }

    /// A linked skill folder (a project's .claude/skills often links elsewhere) is copied as its target, and a linked
    /// SKILL.md as its text: a relative link would dangle beside rig.yaml.
    fileprivate static func copySkill(_ source: URL, to target: URL, inside base: URL) throws {
        let fm = FileManager.default
        guard target.standardizedFileURL.path.hasPrefix(base.standardizedFileURL.path + "/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let real = source.resolvingSymlinksInPath()
        try fm.copyItem(at: real, to: target)
        let skill = target.appending(path: "SKILL.md")
        if (try? fm.destinationOfSymbolicLink(atPath: skill.path)) != nil {
            let text = try Data(contentsOf: real.appending(path: "SKILL.md").resolvingSymlinksInPath())
            try fm.removeItem(at: skill)
            try text.write(to: skill)
        }
    }
}

extension SeatFile {
    /// Writes files by path relative to `folder`. A path that would land outside it is refused, as for seat skills.
    public static func write(_ files: [String: SeatFile], into folder: URL) throws {
        for (path, file) in files {
            let target = folder.appending(path: path)
            switch file {
            case .text(let text):
                guard target.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: target, atomically: true, encoding: .utf8)
            case .folder(let source): try RigDraft.copySkill(source, to: target, inside: folder)
            }
        }
    }
}

extension RigDraft {
    // MARK: Layers

    /// The seat's guidance, top to bottom. `project` is the folder the seat works in; `assets` is OpenRig's
    /// `daemon/assets` folder, for its default culture and start files (left out when unknown). `delivery` is how the
    /// seat's runtime takes them.
    public func guidance(
        for seat: Seat, project: URL?, assets: URL?, delivery: StartupDelivery = .builtIn
    ) -> [GuidanceLayer] {
        guard let root = try? Yams.compose(yaml: template)?.mapping else { return [] }
        let specFolder = URL(filePath: folder)
        let pod = (root["pods"]?.sequence ?? []).first { $0["id"]?.string == seat.pod }
        let member = (pod?["members"]?.sequence ?? []).first { $0["id"]?.string == seat.member }
        let instructions = instructionFile(for: seat.runtime, root: root)
        func resolve(_ node: Node?, in base: URL) -> [GuidanceFile] {
            (node?["files"]?.sequence ?? []).compactMap { file in
                guard let path = file["path"]?.string else { return nil }
                let hint = file["delivery_hint"]?.string ?? "auto"
                return GuidanceFile(
                    path: path, url: base.appending(path: path).standardizedFileURL,
                    delivery: Self.delivery(
                        hint, path: path, orientation: file["orientation"]?.string, into: instructions))
            }
        }
        var layers: [GuidanceLayer] = []
        let community = delivery != .builtIn
        let runtime = Runtime.label(seat.runtime)

        let names = seat.runtime == "claude-code" ? ["CLAUDE.md", "CLAUDE.local.md"] : ["AGENTS.md"]
        let found =
            (project.map { dir in
                names.filter { FileManager.default.fileExists(atPath: dir.appending(path: $0).path) }
                    .map {
                        GuidanceFile(
                            path: $0, url: dir.appending(path: $0),
                            delivery: community ? .leftToHarness : .readByHarness)
                    }
            }) ?? []
        layers.append(
            community
                ? GuidanceLayer(
                    kind: .project, name: "Project",
                    what: "This project's \(instructions), if \(runtime) reads it", files: found,
                    detail: "OpenRig doesn't add to it for a community harness. Whether \(runtime) reads it is up to "
                        + "\(runtime).",
                    missing: "No \(instructions) in this project. OpenRig doesn't create one for a community harness.")
                : GuidanceLayer(
                    kind: .project, name: "Project",
                    what: "This project's \(instructions), read first", files: found,
                    detail: "\(runtime) reads it itself when the seat starts. Layers marked \"added to "
                        + "\(instructions)\" go into it.",
                    missing: "No \(instructions) in this project yet. OpenRig creates one when the seat starts, for "
                        + "the layers marked \"added to \(instructions)\"."))

        let isTerminal = seat.runtime == Runtime.terminal || seat.agentRef == "builtin:terminal"
        if !isTerminal, let agent = agentFolder(seat), let spec = Self.agentSpec(in: agent) {
            let profile = spec["profiles"]?[seat.profile ?? "default"]
            let files = resolve(spec["startup"], in: agent) + resolve(profile?["startup"], in: agent)
            let role = roleName(seat)
            layers.append(
                GuidanceLayer(
                    kind: .role, name: "Role",
                    what: "Shared by every \(role) seat", files: files,
                    detail: "The \(role) role's own files, in every rig that uses it.",
                    missing: "The \(role) role has no startup files.",
                    about: spec["description"]?.string))
        }

        var culture: [GuidanceFile] = []
        if let assets {
            let url = assets.appending(path: "guidance/CULTURE-default.md")
            culture.append(GuidanceFile(path: "CULTURE-default.md", url: url, delivery: .merged(into: instructions)))
        }
        if let path = root["culture_file"]?.string {
            culture.append(
                GuidanceFile(
                    path: path, url: specFolder.appending(path: path).standardizedFileURL,
                    delivery: Self.delivery("auto", path: path, orientation: nil, into: instructions)))
        }
        layers.append(
            GuidanceLayer(
                kind: .culture, name: "Culture",
                what: "How OpenRig's agents work together", files: culture,
                detail: root["culture_file"] == nil
                    ? "OpenRig's default culture, shared by every seat."
                    : "OpenRig's default culture, then this rig's own, shared by every seat.",
                missing: community
                    ? "OpenRig's default culture file wasn't found here to preview. OpenRig doesn't place it for a "
                        + "community harness."
                    : "OpenRig's default culture file wasn't found here to preview. OpenRig still adds it when the "
                        + "seat starts."))

        let rigFiles = resolve(root["startup"], in: specFolder)
        if !rigFiles.isEmpty {
            layers.append(
                GuidanceLayer(
                    kind: .rig, name: "Rig", what: "Shared by every seat in this rig", files: rigFiles,
                    detail: "The template's startup files for the whole rig."))
        }
        let podFiles = resolve(pod?["startup"], in: specFolder)
        if !podFiles.isEmpty {
            layers.append(
                GuidanceLayer(
                    kind: .pod, name: "Pod",
                    what: "Shared by every seat in the \(seat.pod) pod", files: podFiles,
                    detail: "The template's startup files for the \(seat.pod) pod."))
        }
        // Seat notes and skills a saved spec wrote show in their own layer and list.
        let memberFiles = resolve(member?["startup"], in: specFolder).filter {
            Self.seatFileEntry($0.path, of: seat, in: folder) == nil
        }
        if !memberFiles.isEmpty {
            layers.append(
                GuidanceLayer(
                    kind: .seat, name: "Seat startup", what: "The template's files for the \(seat.member) seat",
                    files: memberFiles))
        }
        if !isTerminal {
            layers.append(
                GuidanceLayer(
                    kind: .notes, name: "Seat notes", what: "Your instructions for the \(seat.member) seat",
                    files: [
                        GuidanceFile(
                            path: Self.notesPath(seat), url: specFolder.appending(path: Self.notesPath(seat)),
                            delivery: .sent)
                    ],
                    detail: "Sent to the \(seat.member) seat after the layers above. Saved in the rig's spec as "
                        + "\(Self.notesPath(seat)), beside rig.yaml."))
        }
        if let assets, !isTerminal {
            let start = [
                ("openrig-start.md", "guidance/openrig-start.md"),
                ("openrig-context-entry.md", "guidance/openrig-context-entry.md"),
                ("openrig-onboarding-01.md", "onboarding/01-world-and-purpose.md"),
                ("openrig-onboarding-02.md", "onboarding/02-self-and-competent-action.md"),
            ]
            layers.append(
                GuidanceLayer(
                    kind: .openRig, name: "OpenRig",
                    what: "How the seat finds its identity, skills and help",
                    // `resolveStartup` gives all four `guidance_merge`.
                    files: start.map {
                        GuidanceFile(
                            path: $0.0, url: assets.appending(path: $0.1), delivery: .merged(into: instructions))
                    },
                    detail: community
                        ? "OpenRig's own start files. It doesn't place them for a community harness."
                        : "OpenRig's own start files. On a fresh start, the seat also gets its onboarding."))
        }
        if community { Self.deliverAsCommunity(&layers, delivery, seat: seat) }
        for l in layers.indices {
            for f in layers[l].files.indices {
                layers[l].files[f].isOpenRigs = GuidanceFile.isShipped(layers[l].files[f].url, project: project)
            }
        }
        return layers
    }

    /// The room for files in a first message: the daemon's `COMMUNITY_FIRST_INPUT_BUDGET_BYTES` (100 KiB), less 4 KiB
    /// for its identity block and other text, which New Rig can't size. A file that doesn't fit is left out, with every
    /// file after it, each counted with the blank line before it.
    static let firstInputRoom = 100 * 1024 - 4 * 1024

    /// A community harness's deliveries, as the daemon makes them: merges and skills aren't placed, and text files go
    /// into the first message in layer order, all of them only with `first_input`.
    private static func deliverAsCommunity(_ layers: inout [GuidanceLayer], _ delivery: StartupDelivery, seat: Seat) {
        var texts = 0
        var used = 0
        var full = false
        for l in layers.indices where layers[l].kind != .project {
            for f in layers[l].files.indices {
                let file = layers[l].files[f]
                guard file.delivery == .sent else {
                    layers[l].files[f].delivery = .notPlaced
                    continue
                }
                texts += 1
                // An empty or missing file isn't sent and takes no room; it's judged as the smallest file would be,
                // for the notes' detail. The notes are written at save, so they're sized from the draft.
                let notes = seat.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                let size =
                    layers[l].kind == .notes
                    ? (notes.isEmpty ? 0 : notes.utf8.count + 1)
                    : (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? Int) ?? 0
                var over = full
                if delivery == .firstInput, !full {
                    over = used + 2 + max(size, 1) > firstInputRoom
                    if size > 0 {
                        full = over
                        if !full { used += 2 + size }
                    }
                }
                let would: GuidanceFile.Delivery =
                    switch delivery {
                    case .firstInput: over ? .overBudget : .firstMessage
                    case .firstFileOnly: texts == 1 ? .firstMessage : .notDelivered
                    case .unknown, .builtIn: texts == 1 ? .firstMessage : .firstMessageIfAllowed
                    }
                let sent = would == .firstMessage || would == .firstMessageIfAllowed
                layers[l].files[f].delivery = size == 0 && sent ? .nothingToSend : would
                if layers[l].kind == .notes {
                    layers[l].detail = notesDetail(would, written: size > 0, seat: seat)
                }
            }
        }
    }

    /// The notes layer's explanation: where its notes go, or would go once written.
    private static func notesDetail(_ delivery: GuidanceFile.Delivery, written: Bool, seat: Seat) -> String {
        let saved = " Saved in the rig's spec as \(notesPath(seat)), beside rig.yaml."
        let reason: String? =
            switch delivery {
            case .notDelivered:
                "\(seat.runtime)'s preset takes only the first text file, and an earlier layer's comes first."
            case .overBudget: "the files above fill the \(seat.member) seat's first message, which holds 100 KiB."
            default: nil
            }
        if let reason {
            return
                (written
                ? "Not delivered: \(reason)" : "No notes yet. Notes written here wouldn't be delivered: \(reason)")
                + saved
        }
        let place =
            delivery == .firstMessageIfAllowed
            ? "the \(seat.member) seat's first message, if \(seat.runtime)'s preset takes more than one file."
            : "the \(seat.member) seat's first message, after the layers above."
        return (written ? "In \(place)" : "No notes yet, so nothing is sent. Notes written here go in \(place)") + saved
    }

    /// The file a seat's merged layers go into: the rig's `managed_blocks` choice for Claude (default CLAUDE.md),
    /// AGENTS.md for the others.
    private func instructionFile(for runtime: String, root: Node.Mapping) -> String {
        guard runtime == "claude-code" else { return "AGENTS.md" }
        return root["managed_blocks"]?["claude-code"]?.string ?? "CLAUDE.md"
    }

    /// A startup file's delivery, `auto` resolved as OpenRig does: a role file is sent, a SKILL.md installed, any
    /// other Markdown merged, and anything else sent.
    static func delivery(_ hint: String, path: String, orientation: String?, into file: String) -> GuidanceFile.Delivery
    {
        switch hint {
        case "send_text": return .sent
        case "guidance_merge": return .merged(into: file)
        case "skill_install": return .skill
        default:
            if orientation == "role" || path == "guidance/role.md" || path.hasSuffix("/guidance/role.md") {
                return .sent
            }
            if path.hasSuffix("SKILL.md") { return .skill }
            return path.hasSuffix(".md") ? .merged(into: file) : .sent
        }
    }

    /// OpenRig's `daemon/assets` folder, from a spec that ships with it (`…/daemon/specs/…`).
    public static func assets(besideShippedSpec path: String) -> URL? {
        guard let range = path.range(of: "/daemon/specs/") else { return nil }
        return URL(filePath: String(path[..<range.lowerBound]) + "/daemon/assets")
    }

    // MARK: Skills

    /// The skills the seat's role gives it: its profile's `uses.skills`, without an import prefix (`shared:`).
    public func roleSkills(_ seat: Seat) -> [String] {
        guard let agent = agentFolder(seat), let spec = Self.agentSpec(in: agent) else { return [] }
        let profile = seat.profile ?? "default"
        let uses = spec["profiles"]?[profile]?["uses"]?["skills"]
        let ids = uses?.sequence?.compactMap(\.string) ?? uses?.string.map { [$0] } ?? []
        return ids.map { $0.split(separator: ":").last.map(String.init) ?? $0 }
    }

    /// Skills OpenRig can install for this seat, leaving out the role's own: the pools of the role's agent spec and
    /// the specs it imports, the project's `.claude/skills` and `.agents/skills`, then the managed catalog.
    public func skillChoices(for seat: Seat, project: URL?, catalog: URL?) -> [SkillChoice] {
        var found = poolSkills(seat)
        if let project {
            for dir in [".claude/skills", ".agents/skills"] {
                found += Self.skills(in: project.appending(path: dir), source: .project)
            }
        }
        if let catalog { found += Self.skills(in: catalog, source: .library) }
        var seen = Set(roleSkills(seat))
        return found.filter { seen.insert($0.id).inserted }
    }

    /// What each of the role's skills does, from its pools' SKILL.md files, by id.
    public func roleSkillSummaries(_ seat: Seat) -> [String: String] {
        let role = Set(roleSkills(seat))
        var out: [String: String] = [:]
        for skill in poolSkills(seat) where role.contains(skill.id) && out[skill.id] == nil {
            out[skill.id] = skill.summary
        }
        return out
    }

    /// The skills in the pools of the role's agent spec and the specs it imports.
    private func poolSkills(_ seat: Seat) -> [SkillChoice] {
        var found: [SkillChoice] = []
        if let agent = agentFolder(seat), let spec = Self.agentSpec(in: agent) {
            var specs = [(agent, spec)]
            for ref in (spec["imports"]?.sequence ?? []).compactMap({ $0["ref"]?.string }) {
                guard let folder = Self.folder(ofRef: ref, from: agent), let imported = Self.agentSpec(in: folder)
                else { continue }
                specs.append((folder, imported))
            }
            for (folder, spec) in specs {
                for skill in spec["resources"]?["skills"]?.sequence ?? [] {
                    guard let path = skill["path"]?.string else { continue }
                    let dir = folder.appending(path: path).standardizedFileURL
                    // The pool's declared id is the name `uses.skills` and OpenRig install use, not the folder's.
                    if let choice = Self.skill(at: dir, source: .openRig, id: skill["id"]?.string) {
                        found.append(choice)
                    }
                }
            }
        }
        return found
    }

    static func agentSpec(in folder: URL) -> Node? {
        for file in ["agent.yaml", "agent.yml"] {
            if let text = try? String(contentsOf: folder.appending(path: file), encoding: .utf8),
                let node = try? Yams.compose(yaml: text)
            {
                return node
            }
        }
        return nil
    }

    /// An import's folder: `local:` relative to the importing spec's folder, `path:` absolute.
    static func folder(ofRef ref: String, from base: URL) -> URL? {
        if ref.hasPrefix("path:") { return URL(filePath: String(ref.dropFirst(5))) }
        if ref.hasPrefix("local:") { return base.appending(path: String(ref.dropFirst(6))).standardizedFileURL }
        return nil
    }

    /// Each folder in `dir` that holds a SKILL.md.
    static func skills(in dir: URL, source: SkillChoice.Source) -> [SkillChoice] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted().compactMap { skill(at: dir.appending(path: $0), source: source) }
    }

    static func skill(at dir: URL, source: SkillChoice.Source, id: String? = nil) -> SkillChoice? {
        guard let text = try? String(contentsOf: dir.appending(path: "SKILL.md"), encoding: .utf8) else { return nil }
        return SkillChoice(
            id: id.flatMap { isSafeName($0) ? $0 : nil } ?? dir.lastPathComponent, folder: dir, source: source,
            summary: frontmatter(text)["description"])
    }

    /// A SKILL.md's frontmatter, as strings.
    static func frontmatter(_ text: String) -> [String: String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
            let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }),
            let map = (try? Yams.compose(yaml: lines[1..<end].joined(separator: "\n")))??.mapping
        else { return [:] }
        var out: [String: String] = [:]
        for (key, value) in map { if let k = key.string, let v = value.string { out[k] = v } }
        return out
    }
}
