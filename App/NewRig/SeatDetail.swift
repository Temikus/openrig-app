import AppKit
import RigDomain
import SwiftUI

/// One seat of a new rig: what it reads when it starts, top to bottom, and its skills. Shared layers are read-only;
/// seat notes and added skills go to this seat only, as member startup files. The sheet's footer is its action row
/// (`NewRigSheet.detailActions`).
struct SeatDetail: View {
    let model: NewRigStore
    let seat: RigDraft.Seat
    @State private var width: CGFloat = 0

    /// Guidance beside skills from this width; below it, skills go under.
    private static let sideBySide: CGFloat = 660

    var body: some View {
        let role = model.roles[seat.id] ?? "role"
        // A pi-rpc preset runs through Pi's adapter, so it gets the built-in delivery.
        let community = model.delivery(for: seat.runtime) != .builtIn
        let wide = width >= Self.sideBySide
        // One layout for both arrangements, so open layers, the skill list and the notes' focus survive a resize.
        let layout =
            wide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 20))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
        VStack(alignment: .leading, spacing: 14) {
            // Typing in the notes or the filter keeps Esc.
            AllSeatsLink(
                escape: !model.detailTyping, help: "Back to the seat list (Esc). Your notes and skills are kept."
            ) { model.detailSeat = nil }
            VStack(alignment: .leading, spacing: 2) {
                Text(seat.member).font(.title2.bold())
                Text(subtitle(role: role)).foregroundStyle(.secondary)
            }
            // At the top, not under the layers: it was below the fold when the detail opened.
            NewRoleLink(model: model)
            if community {
                Label(
                    "\(seat.runtime) is a community harness. OpenRig doesn't write its instruction file or install "
                        + "skills for it. Text startup files, such as Seat notes, reach it only in its first message, "
                        + "as far as its preset allows.",
                    systemImage: "info.circle"
                )
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .readableWidth()
            }
            layout {
                // Grouped, so VoiceOver reads one column, then the other, not across them line by line.
                SeatGuidanceList(model: model, seat: seat)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("What the \(seat.member) seat reads at startup")
                // Shown for a community seat too, so skills added before a runtime change can be removed.
                SeatSkills(model: model, seat: seat, role: role)
                    .frame(width: wide ? 260 : nil)
                    .frame(maxWidth: wide ? nil : .infinity, alignment: .leading)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Skills")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
        }
        // Back from an editor or Finder: the files may have changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshGuidance()
        }
    }

    private func subtitle(role: String) -> String {
        var parts = ["\(role) role", "\(seat.pod) pod", Runtime.label(seat.runtime)]
        if let model = seat.model { parts.append(model) }
        return parts.joined(separator: " · ")
    }
}

/// The layers in the order OpenRig delivers them (`RigDraft.guidance`), numbered.
private struct SeatGuidanceList: View {
    let model: NewRigStore
    let seat: RigDraft.Seat
    @State private var open: Set<GuidanceLayer.Kind> = [.notes]

    var body: some View {
        let layers = model.detailReads?.guidance ?? []
        VStack(alignment: .leading, spacing: 8) {
            Text(
                "What the \(seat.member) seat reads when it starts, in this order. You edit Seat notes here. The other "
                    + "layers are shared files, shown read-only."
            )
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .readableWidth()
            ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { open.contains(layer.kind) },
                        set: { if $0 { open.insert(layer.kind) } else { open.remove(layer.kind) } })
                ) {
                    LayerBody(model: model, seat: seat, layer: layer)
                        .padding(.top, 6)
                } label: {
                    header(index + 1, layer)
                }
                .padding(10)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            }
        }
    }

    private func header(_ number: Int, _ layer: GuidanceLayer) -> some View {
        let files = layer.isEditable ? (seat.hasNotes ? RigDraft.notesPath(seat) : "none yet") : layer.fileSummary
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 14, alignment: .trailing)
            Text(layer.name).fontWeight(.semibold).frame(width: 92, alignment: .leading)
            Text(layer.what).foregroundStyle(.secondary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(files).font(.caption.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct LayerBody: View {
    let model: NewRigStore
    let seat: RigDraft.Seat
    let layer: GuidanceLayer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let detail = layer.detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .readableWidth()
            }
            if let about = layer.about {
                Text(about).font(.callout).fixedSize(horizontal: false, vertical: true).readableWidth()
            }
            if layer.isEditable {
                NotesField(model: model, seat: seat)
            } else if layer.files.isEmpty {
                Text(layer.missing ?? "No files in this layer.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .readableWidth()
                if layer.kind == .project, let folder = model.folder {
                    Button("Show Project in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                        model.refreshGuidance()
                    }
                    .controlSize(.small)
                    .help(folder.path(percentEncoded: false))
                }
            } else {
                ForEach(layer.files, id: \.url) { file in
                    SharedFile(file: file, preview: model.detailReads?.previews[file.url] ?? .missing) {
                        model.refreshGuidance()
                    }
                }
                if layer.files.contains(where: { !$0.isOpenRigs }) {
                    Text(
                        "Shared with other seats. Open File opens it in your editor, where a change reaches every "
                            + "seat that reads it."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .readableWidth()
                }
            }
        }
    }
}

/// The notes editor: a text field's background, a border that takes the accent colour while it has focus, and what
/// notes are for while it's empty.
private struct NotesField: View {
    let model: NewRigStore
    let seat: RigDraft.Seat

    var body: some View {
        let placeholder =
            "Anything only the \(seat.member) seat should know, such as \"Ask before changing the public API.\""
        let focused = model.notesFocused
        NotesEditor(
            text: Binding(get: { seat.notes }, set: { model.setNotes($0, for: seat.id) }),
            label: "Seat notes for the \(seat.member) seat", placeholder: placeholder,
            focused: { if model.notesFocused != $0 { model.notesFocused = $0 } },
            escape: { model.detailSeat = nil }
        )
        .frame(minHeight: 90, maxHeight: 180)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    focused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(nsColor: .separatorColor)),
                    lineWidth: focused ? 2 : 1)
        }
        .overlay(alignment: .topLeading) {
            if seat.notes.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, NotesEditor.inset.width + 5)
                    .padding(.top, NotesEditor.inset.height)
                    .padding(.trailing, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Reports focus from the responder chain, so focus counts from the first click, not the first edit.
private final class NotesTextView: NSTextView {
    var onFocus: (Bool) -> Void = { _ in }
    var onEscape: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocus(false) }
        return resigned
    }

    /// Esc goes back to the seat list, except while an input method is composing: then it cancels the composition.
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "\u{1b}", !hasMarkedText() {
            onEscape()
            return
        }
        super.keyDown(with: event)
    }
}

/// Plain text that reports focus from the first click. TextEditor keeps its own typing undo on the window's stack
/// beside the draft's, so ⌘Z would need pressing twice and could replay into a stale editor. With `ownUndo` off, ⌘Z is
/// the draft's (`setNotes`); on, typing has an undo stack of its own that goes with the editor.
struct NotesEditor: NSViewRepresentable {
    @Binding var text: String
    var label: String
    var placeholder: String
    var focused: (Bool) -> Void
    var escape: () -> Void
    var ownUndo = false
    var monospaced = false

    static let inset = NSSize(width: 4, height: 6)

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = NotesTextView(frame: .zero)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.allowsUndo = ownUndo
        view.isRichText = false
        view.drawsBackground = false
        view.font =
            monospaced
            ? .monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
            : .preferredFont(forTextStyle: .body)
        view.textColor = .labelColor
        view.textContainerInset = Self.inset
        view.isContinuousSpellCheckingEnabled = true
        // Notes go to an agent as typed.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.delegate = context.coordinator
        view.string = text
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NotesTextView else { return }
        view.onFocus = focused
        view.onEscape = escape
        // Only on a change from outside (undo, a new draft), so the caret stays put while typing. The editor's own
        // undo steps were for the old text, so they go.
        if view.string != text {
            view.string = text
            if ownUndo { context.coordinator.undo.removeAllActions() }
        }
        view.setAccessibilityLabel(label)
        view.setAccessibilityPlaceholderValue(placeholder)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NotesEditor
        let undo = UndoManager()

        init(parent: NotesEditor) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { parent.ownUndo ? undo : view.window?.undoManager }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }

        /// Tab and ⇧Tab move focus, as in other fields; ⌥Tab still types a tab.
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                textView.window?.selectNextKeyView(nil)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(nil)
                return true
            default:
                return false
            }
        }
    }
}

/// A shared file's path, how it's delivered, a preview of its text, and Open File, or Show in Finder for OpenRig's
/// own files, which an update replaces.
private struct SharedFile: View {
    let file: GuidanceFile
    /// Read with the detail (`NewRigStore.detailReads`), not here: `body` runs on every keystroke.
    let preview: FilePreview
    /// Reads the layers and files again, after Open File or Show in Finder.
    let reread: () -> Void

    var body: some View {
        let path = file.url.path(percentEncoded: false)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(file.path).font(.caption.monospaced())
                Text(file.deliveryLabel).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if file.isOpenRigs {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([file.url])
                        reread()
                    }
                    .controlSize(.small)
                    .disabled(!preview.exists)
                    .help(path)
                    .accessibilityLabel("Show in Finder, \(file.path)")
                } else {
                    Button("Open File") {
                        NSWorkspace.shared.open(file.url)
                        reread()
                    }
                    .controlSize(.small)
                    .disabled(!preview.exists)
                    .help(preview.exists ? "Open \(path) in its default app" : "Not found: \(path)")
                    .accessibilityLabel("Open File, \(file.path)")
                }
            }
            Text(Self.text(preview, path: path))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.background, in: .rect(cornerRadius: 6))
            if file.isOpenRigs {
                Text("Part of OpenRig. An update replaces it.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private static func text(_ preview: FilePreview, path: String) -> String {
        switch preview {
        case .text(let text): text.isEmpty ? "(empty file)" : text
        case .notText: "No preview: this file isn't plain text or can't be read."
        case .missing: "File not found: \(path)"
        }
    }
}

/// The role's skills, then this seat's own, and Add Skill… from the skills OpenRig can install.
private struct SeatSkills: View {
    let model: NewRigStore
    let seat: RigDraft.Seat
    let role: String
    @State private var adding = false

    var body: some View {
        let reads = model.detailReads
        let roleSkills = reads?.roleSkills ?? []
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Skills").font(.headline)
                Spacer()
                Button(adding ? "Close List" : "Add Skill…", systemImage: adding ? "chevron.up" : "plus") {
                    if !adding { model.refreshDetail(force: true) }
                    adding.toggle()
                }
                .controlSize(.small)
                .help(adding ? "Hide the skills you can add" : "Add a skill for the \(seat.member) seat only")
            }
            group("From the \(role) role") {
                if roleSkills.isEmpty {
                    empty("The \(role) role adds no skills.")
                }
                ForEach(roleSkills, id: \.self) { id in row(id, reads?.summaries[id]) }
            }
            group("Added for the \(seat.member) seat") {
                if seat.addedSkills.isEmpty {
                    empty("None yet. Add Skill… adds one for the \(seat.member) seat only.")
                }
                ForEach(seat.addedSkills) { skill in
                    row(skill.id, skill.summary) {
                        Button {
                            model.removeSkill(skill.id, from: seat.id)
                        } label: {
                            Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        .help("Remove \(skill.id) from the \(seat.member) seat. ⌘Z puts it back.")
                        .accessibilityLabel("Remove \(skill.id)")
                    }
                }
            }
            if adding {
                SkillPicker(
                    offered: reads?.choices ?? [], taken: Set(seat.addedSkills.map(\.id)),
                    empty:
                        "No other skills found. Skills come from the role's skill pools in OpenRig, this project's "
                        + ".claude/skills and .agents/skills folders, and ~/.openrig/skills. Put a folder holding a "
                        + "SKILL.md in one of those to offer it here.",
                    add: { model.addSkill($0, to: seat.id) }, close: { adding = false },
                    focused: { if model.filterFocused != $0 { model.filterFocused = $0 } })
            }
            Text(
                model.delivery(for: seat.runtime) != .builtIn
                    ? "OpenRig doesn't install skills for \(seat.runtime). Skills you add are kept in the rig's spec "
                        + "for the \(seat.member) seat, and installed if you switch it to one of OpenRig's own "
                        + "runtimes."
                    : "Role skills come with every \(role) seat. Skills you add go to the \(seat.member) seat only, "
                        + "installed when it starts. OpenRig installs a skill's SKILL.md, not the other files in its "
                        + "folder."
            )
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .readableWidth()
        }
        .onDisappear { model.filterFocused = false }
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

    /// The id, and what the skill does under it.
    private func described(_ id: String, _ summary: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(id).lineLimit(1).truncationMode(.middle)
            if let summary {
                Text(summary).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(summary ?? "")
    }

    private func row(_ id: String, _ summary: String?) -> some View { row(id, summary) { EmptyView() } }

    private func row(_ id: String, _ summary: String?, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline) {
            described(id, summary)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}
