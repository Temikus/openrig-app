import AppKit
import RigDomain
import SwiftUI

/// One seat of a new rig: what it reads when it starts, top to bottom, and its skills. Shared layers are read-only and
/// open in the person's editor; seat notes and added skills go to this seat only, as member startup files. The
/// sheet's footer is its action row (`NewRigSheet.detailActions`).
struct SeatDetail: View {
    let model: NewRigStore
    let seat: RigDraft.Seat

    var body: some View {
        let role = model.roles[seat.id] ?? "role"
        VStack(alignment: .leading, spacing: 14) {
            Button("All Seats", systemImage: "chevron.left") { model.detailSeat = nil }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("Back to the seat list (Esc). Your notes and skills are kept.")
            VStack(alignment: .leading, spacing: 2) {
                Text(seat.member).font(.title2.bold())
                Text(subtitle(role: role)).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    // An ideal width, so ViewThatFits doesn't measure each layer's line unwrapped.
                    SeatGuidanceList(model: model, seat: seat).frame(
                        minWidth: 380, idealWidth: 420, maxWidth: .infinity)
                    SeatSkills(model: model, seat: seat, role: role).frame(width: 260)
                }
                VStack(alignment: .leading, spacing: 20) {
                    SeatGuidanceList(model: model, seat: seat)
                    SeatSkills(model: model, seat: seat, role: role)
                }
            }
        }
    }

    private func subtitle(role: String) -> String {
        var parts = ["\(role) role", "\(seat.pod) pod", Runtime.label(seat.runtime)]
        if let model = seat.model { parts.append(model) }
        return parts.joined(separator: " · ")
    }
}

/// The layers in the order OpenRig delivers them (`RigDraft.guidance`).
private struct SeatGuidanceList: View {
    let model: NewRigStore
    let seat: RigDraft.Seat
    @State private var open: Set<GuidanceLayer.Kind> = [.notes]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(
                "What \(seat.member) reads when it starts, in this order. Seat notes are yours to edit. The other "
                    + "layers are files other seats share, shown read-only."
            )
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            ForEach(model.guidance(for: seat)) { layer in
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { open.contains(layer.kind) },
                        set: { if $0 { open.insert(layer.kind) } else { open.remove(layer.kind) } })
                ) {
                    LayerBody(model: model, seat: seat, layer: layer)
                        .padding(.top, 6)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(layer.name).fontWeight(.semibold).frame(width: 96, alignment: .leading)
                        Text(layer.what).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                .accessibilityLabel(layer.name)
            }
        }
    }
}

private struct LayerBody: View {
    let model: NewRigStore
    let seat: RigDraft.Seat
    let layer: GuidanceLayer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let about = layer.about {
                Text(about).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if layer.isEditable {
                Text("Only \(seat.member) gets these. They're sent to it when it starts, after the layers above.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                NotesField(model: model, seat: seat)
            } else if layer.files.isEmpty {
                Text(layer.missing ?? "No files in this layer.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if layer.kind == .project, let folder = model.folder {
                    Button("Show Project in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                        .controlSize(.small)
                        .help(folder.path(percentEncoded: false))
                }
            } else {
                ForEach(layer.files, id: \.url) { file in
                    SharedFile(file: file)
                }
                Text(
                    "Shared with other seats. Open File opens it in your editor, where a change reaches every seat "
                        + "that reads it."
                )
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The notes editor, bordered, with what notes are for when it's empty.
private struct NotesField: View {
    let model: NewRigStore
    let seat: RigDraft.Seat

    var body: some View {
        let placeholder =
            "Anything only \(seat.member) should know, such as \"Ask before changing the public API.\""
        NotesEditor(
            text: Binding(get: { seat.notes }, set: { model.setNotes($0, for: seat.id) }),
            label: "Seat notes for \(seat.member)", placeholder: placeholder,
            focused: { model.notesFocused = $0 }
        )
        .frame(minHeight: 80, maxHeight: 160)
        .background(.background, in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor))
        }
        .overlay(alignment: .topLeading) {
            if seat.notes.isEmpty {
                Text(placeholder)
                    .font(.callout).foregroundStyle(.tertiary)
                    .padding(.leading, NotesEditor.inset.width + 5)
                    .padding(.top, NotesEditor.inset.height)
                    .padding(.trailing, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Plain text with no undo of its own. TextEditor keeps its own typing undo on the window's stack beside the draft's,
/// so ⌘Z would need pressing twice and could replay into a stale editor. Here ⌘Z is the draft's: one per burst.
private struct NotesEditor: NSViewRepresentable {
    @Binding var text: String
    var label: String
    var placeholder: String
    var focused: (Bool) -> Void

    static let inset = NSSize(width: 4, height: 6)

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? NSTextView {
            view.allowsUndo = false
            view.isRichText = false
            view.drawsBackground = false
            view.font = .preferredFont(forTextStyle: .callout)
            view.textColor = .labelColor
            view.textContainerInset = Self.inset
            // Notes go to an agent as typed.
            view.isAutomaticQuoteSubstitutionEnabled = false
            view.isAutomaticDashSubstitutionEnabled = false
            view.delegate = context.coordinator
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        // Only on a change from outside (undo), so the caret stays put while typing.
        if view.string != text { view.string = text }
        view.setAccessibilityLabel(label)
        view.setAccessibilityPlaceholderValue(placeholder)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NotesEditor

        init(parent: NotesEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }

        func textDidBeginEditing(_ notification: Notification) { parent.focused(true) }
        func textDidEndEditing(_ notification: Notification) { parent.focused(false) }
    }
}

/// A shared file's path, how it's delivered, a preview of its text, and Open File.
private struct SharedFile: View {
    let file: GuidanceFile

    var body: some View {
        let text = Self.preview(file.url)
        let path = file.url.path(percentEncoded: false)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(file.path).font(.caption.monospaced())
                Text(file.deliveryLabel).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Open File") { NSWorkspace.shared.open(file.url) }
                    .controlSize(.small)
                    .disabled(text == nil)
                    .help(text == nil ? "Not found: \(path)" : "Open \(path) in its default app")
                    .accessibilityLabel("Open File, \(file.path)")
            }
            Text(text ?? "File not found: \(path)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.background, in: .rect(cornerRadius: 6))
        }
    }

    /// The file's first lines.
    static func preview(_ url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(12)
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The role's skills, then this seat's own, and Add Skill… from the skills OpenRig can install.
private struct SeatSkills: View {
    let model: NewRigStore
    let seat: RigDraft.Seat
    let role: String
    @State private var adding = false
    @State private var filter = ""

    var body: some View {
        let roleSkills = model.roleSkills(for: seat)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Skills").font(.headline)
                Spacer()
                Button(adding ? "Close List" : "Add Skill…", systemImage: adding ? "chevron.up" : "plus") {
                    adding.toggle()
                }
                .controlSize(.small)
                .help(adding ? "Hide the skills you can add" : "Add a skill for \(seat.member) only")
            }
            group("From the \(role) role") {
                if roleSkills.isEmpty {
                    empty("The \(role) role adds no skills.")
                }
                ForEach(roleSkills, id: \.self) { id in row(id) }
            }
            group("Added for \(seat.member)") {
                if seat.addedSkills.isEmpty {
                    empty("None yet. Add Skill… adds one for \(seat.member) only.")
                }
                ForEach(seat.addedSkills) { skill in
                    row(skill.id) {
                        Button {
                            model.removeSkill(skill.id, from: seat.id)
                        } label: {
                            Image(systemName: "xmark").frame(width: 18, height: 18).contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        .help("Remove \(skill.id) from \(seat.member). ⌘Z puts it back.")
                        .accessibilityLabel("Remove \(skill.id)")
                    }
                    .help(skill.summary ?? skill.folder.path(percentEncoded: false))
                }
            }
            if adding { picker }
            Text(
                "Role skills come with every \(role) seat. Skills you add go to \(seat.member) only, installed when "
                    + "it starts. OpenRig installs a skill's SKILL.md, not the other files in its folder."
            )
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func group(_ title: String, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) { rows() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private var picker: some View {
        let all = model.skillChoices(for: seat)
        let choices = all.filter {
            filter.isEmpty || $0.id.localizedStandardContains(filter)
                || ($0.summary?.localizedStandardContains(filter) ?? false)
        }
        return VStack(alignment: .leading, spacing: 6) {
            TextField("Filter skills", text: $filter, prompt: Text("Filter by name or description"))
                .textFieldStyle(.roundedBorder)
            if all.isEmpty {
                Text(
                    "No other skills found. Skills come from the role's skill pools in OpenRig, this project's "
                        + ".claude/skills and .agents/skills folders, and ~/.openrig/skills. Put a folder holding a "
                        + "SKILL.md in one of those to offer it here."
                )
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else if choices.isEmpty {
                Text("No skills match \"\(filter)\".").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(choices) { skill in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(skill.id).lineLimit(1).truncationMode(.middle)
                                Text(Self.origin(skill.source)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Add") { model.addSkill(skill, to: seat.id) }
                                .controlSize(.small)
                                .accessibilityLabel("Add \(skill.id)")
                        }
                        .help(skill.summary ?? skill.folder.path(percentEncoded: false))
                        .padding(.vertical, 3)
                    }
                }
            }
            .frame(maxHeight: 200)
        }
    }

    /// Where a skill comes from, in the picker.
    private static func origin(_ source: SkillChoice.Source) -> String {
        switch source {
        case .openRig: "OpenRig's shared skills"
        case .project: "This project"
        case .library: "Your skills, ~/.openrig/skills"
        }
    }

    /// One line; the summary is the tooltip.
    private func row(_ name: String) -> some View { row(name) { EmptyView() } }

    private func row(_ name: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack {
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}
