import AppKit
import RigDomain
import SwiftUI

/// New role, in place of the Seats table: the person's request, the kernel lead's draft with every field editable,
/// then Save. The sheet's footer is its action row (`NewRigSheet.newRoleActions`).
struct NewRolePanel: View {
    let rig: NewRigStore
    @Bindable var role: NewRoleStore
    @State private var confirmingRedraft = false
    @State private var confirmingDiscard = false
    @FocusState private var requestFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // After a save, the role is in the library: leaving loses nothing, so it doesn't ask. Esc in role.md or
            // the skill filter is theirs first.
            AllSeatsLink(escape: !role.ownsEscape, help: backHelp) {
                if role.hasWork { confirmingDiscard = true } else { rig.roleToAllSeats() }
            }
            .disabled(role.phase == .saving)
            .confirmationDialog("Discard the new role?", isPresented: $confirmingDiscard) {
                Button("Discard Role", role: .destructive) { rig.roleToAllSeats() }
                Button("Keep Editing", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
            } message: {
                Text(discardText)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("New role").font(.title2.bold())
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .readableWidth()
            }
            request
            if role.draft != nil {
                Divider()
                DraftEditor(rig: rig, role: role)
                    // A redraft replaces the draft, so edits wait for it; Save reads the draft as it is, and once
                    // saved, later edits wouldn't reach the library.
                    .disabled(role.phase == .drafting || role.phase == .saving || role.saved != nil)
            }
        }
        .onAppear { if role.draft == nil { requestFocused = true } }
        .onChange(of: requestFocused) { _, focused in role.requestFocused = focused }
        .onDisappear {
            role.requestFocused = false
            role.guidanceFocused = false
            role.filterFocused = false
        }
        .confirmationDialog("Replace your edits with a new draft?", isPresented: $confirmingRedraft) {
            Button("Draft Again", role: .destructive) { role.draftRole() }
            Button("Keep My Edits", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text(
                "The kernel's lead drafts the role again from your request. Your changes to the name, summary, "
                    + "guidance, skills and defaults are lost.")
        }
    }

    private var subtitle: String {
        let start =
            "Say what the role should do. The lead agent of your kernel rig (OpenRig's own rig) drafts it, then you "
            + "check and edit every part. "
        if let seat = role.seat {
            return start + "Saving adds it to your role library and gives it to the \(seat.member) seat in place of "
                + "the \(rig.roles[seat.id] ?? "current") role. The seat keeps its name, runtime, model and effort "
                + "choices, notes, the skills you added and its links."
        }
        return start + "Saving adds it to your role library, for this rig and any later one."
    }

    private var backHelp: String {
        if role.saved != nil { return "Back to the seat list, keeping \(role.name) in your library" }
        return withdraws
            ? "Withdraw the request and go back to the seat list" : "Back to the seat list without saving the role"
    }

    /// A request to the kernel's lead is on its way or open. A DEBUG canned draft sends none.
    private var withdraws: Bool { (role.phase == .drafting && role.needsKernel) || role.requestOpen }

    private var discardText: String {
        let withdrawn = withdraws ? " The request to the kernel's lead is withdrawn." : ""
        guard role.draft != nil else {
            return
                (role.phase == .drafting
                ? "The draft on its way is lost."
                : "A draft the kernel's lead sends later "
                    + "is lost.") + withdrawn
        }
        let lost = role.isEdited ? "the draft and your edits are lost" : "the draft is lost"
        return "\(role.name) isn't saved, so \(lost)." + withdrawn
    }

    private var request: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What should the new role do?").font(.headline).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 8) {
                // Grows to five lines; ⌥Return starts a new line.
                TextField(
                    "What should the new role do?", text: $role.line,
                    prompt: Text("Reviews database migrations for safety before they merge"), axis: .vertical
                )
                .lineLimit(1...5)
                .labelsHidden()
                .accessibilityLabel("What should the new role do?")
                .textFieldStyle(.roundedBorder)
                .focused($requestFocused)
                // Return drafts only the first time: later it would replace a draft without asking. It never
                // reaches Save, whose shortcut is off while this field has focus (`ownsReturn`).
                .onSubmit { if role.draft == nil { role.draftRole() } }
                .disabled(role.phase == .drafting || role.phase == .saving || role.saved != nil)
                Button(role.draftTitle) {
                    if role.isEdited { confirmingRedraft = true } else { role.draftRole() }
                }
                .disabled(
                    role.draftBlocker != nil || role.phase == .drafting || role.phase == .saving || role.saved != nil
                )
                .help(
                    role.draftBlocker
                        ?? (role.draft == nil
                            ? "Send this request to the kernel's lead"
                            : "Ask the kernel's lead for a new draft of this request"))
            }
            status
        }
    }

    @ViewBuilder private var status: some View {
        if role.needsKernel, let notice = rig.kernel.notice, role.phase != .drafting {
            HStack(spacing: 8) {
                if rig.kernel == .starting {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Text(notice)
                if rig.kernel == .stopped {
                    Button("Start Kernel") { Task { await rig.startKernel() } }
                        .help("Start the kernel rig, whose lead drafts new roles. It usually takes under a minute.")
                }
            }
            .font(.callout)
            if rig.kernel == .stopped, let error = rig.kernelStartError {
                Text("The kernel rig didn't start. Try Start Kernel again; if it fails again, check it after New Rig.")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .readableWidth()
                    .help(error)
            }
        } else {
            switch role.phase {
            case .drafting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    TimelineView(.periodic(from: role.started ?? .now, by: 1)) { context in
                        let seconds = Int(context.date.timeIntervalSince(role.started ?? context.date))
                        Text("Drafting… \(RoleAsk.elapsed(seconds)) · \(RoleAsk.progress(state: role.askState))")
                            .monospacedDigit()
                    }
                    Button("Cancel Draft") { role.cancel() }
                        .help(
                            role.draft == nil
                                ? "Withdraw the request from the kernel's lead"
                                : "Withdraw the request from the kernel's lead and keep the draft below")
                }
                .font(.callout)
                .accessibilityElement(children: .contain)
                Text("A draft usually takes a few minutes. The panel stops waiting after 10 minutes.")
                    .font(.caption).foregroundStyle(.secondary)
            case .failed(let failure):
                Label(failure.message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(failure.detail ?? "")
            default:
                if role.sending {
                    // Cancel came while the request was being sent: it is withdrawn once the send returns.
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Withdrawing the request…")
                    }
                    .font(.callout)
                } else {
                    Text(
                        "The kernel's lead reads this request and your project folder. Nothing is saved until you "
                            + "choose Save."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    .readableWidth()
                }
            }
        }
    }
}

/// The draft's fields: name and summary, guidance, skills, and the role's default runtime, model and effort.
private struct DraftEditor: View {
    let rig: NewRigStore
    @Bindable var role: NewRoleStore
    @State private var width: CGFloat = 0
    /// "Other…": the model ID is typed.
    @State private var typesModel = false
    @State private var addingSkill = false

    /// Guidance beside skills and defaults from this width; below it, they go under.
    private static let sideBySide: CGFloat = 640
    private static let other = "\u{0}other"
    private static let sources: [SkillChoice.Source: String] = [
        .openRig: "OpenRig's shared skill", .project: "From this project, copied into the role",
        .library: "From your OpenRig skills, copied into the role",
    ]

    var body: some View {
        if let draft = Binding($role.draft) {
            let wide = width >= Self.sideBySide
            let layout =
                wide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
            layout {
                VStack(alignment: .leading, spacing: 14) {
                    field(
                        "Role name",
                        help: "Its name in Add Seat's role list and its folder in your library. Lower-case letters, "
                            + "digits and -."
                    ) {
                        TextField("Role name", text: draft.name, prompt: Text("migration-reviewer"))
                            .labelsHidden().frame(maxWidth: 260)
                    }
                    field("Summary", help: "One line shown beside the role in Add Seat.") {
                        TextField("Summary", text: draft.summary, prompt: Text("What the role does, in a line"))
                            .labelsHidden()
                    }
                    field(
                        "Guidance (role.md)",
                        help: "What every seat with this role reads when it starts: its job, what it checks, how it "
                            + "reports and what it leaves alone."
                    ) {
                        guidance(draft)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Grouped, so VoiceOver reads one column, then the other.
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Role")
                VStack(alignment: .leading, spacing: 18) {
                    skills(draft)
                    defaults(draft)
                    if let path = role.savedPath {
                        field(
                            "Saves to", help: "Your role library. Add Seat offers it in every rig from then on.",
                            labelsControl: false
                        ) {
                            Text(path)
                                .font(.caption.monospaced()).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(width: wide ? 290 : nil, alignment: .leading)
                .frame(maxWidth: wide ? nil : .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Skills and defaults")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                width = $0
            }
        }
    }

    private func guidance(_ draft: Binding<RoleDraft>) -> some View {
        let focused = role.guidanceFocused
        return NotesEditor(
            text: draft.guidance, label: "Guidance, role.md", placeholder: "# Role: …",
            focused: { if role.guidanceFocused != $0 { role.guidanceFocused = $0 } },
            // Esc leaves the editor, so the next Esc reaches All Seats.
            escape: { NSApp.keyWindow?.makeFirstResponder(nil) }, ownUndo: true, monospaced: true
        )
        // A new draft is a new editor, with no undo steps from the last one.
        .id(role.draftNumber)
        .frame(minHeight: 240, maxHeight: 420)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    focused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(nsColor: .separatorColor)),
                    lineWidth: focused ? 2 : 1)
        }
    }

    private func skills(_ draft: Binding<RoleDraft>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Skills").font(.headline)
                Spacer()
                Button(
                    addingSkill ? "Close List" : "Add Skill…", systemImage: addingSkill ? "chevron.up" : "plus"
                ) { addingSkill.toggle() }
                .controlSize(.small)
                .help(addingSkill ? "Hide the skills you can add" : "Add a skill to this role")
            }
            Text(
                "Ticked skills are installed for every seat with this role. Untick any it doesn't need, or add one "
                    + "with Add Skill…."
            )
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if draft.wrappedValue.skills.isEmpty {
                Text("The kernel's lead suggested none.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(draft.skills) { $skill in
                let unknown = role.unknownSkills.contains(skill.id)
                let source = role.available.first { $0.id == skill.id }.flatMap { Self.sources[$0.source] }
                Toggle(isOn: unknown ? .constant(false) : $skill.on) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(skill.id).strikethrough(unknown)
                        if unknown {
                            Text("Not in OpenRig, this project or your skills, so it's left out.")
                                .foregroundStyle(.orange)
                        } else {
                            if !skill.why.isEmpty { Text(skill.why).foregroundStyle(.secondary) }
                            if let source { Text(source).foregroundStyle(.secondary) }
                        }
                    }
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(unknown)
                .accessibilityLabel(skill.id + (unknown ? ", not found, left out" : ""))
                .accessibilityHint(unknown ? "" : skill.why)
            }
            if addingSkill {
                SkillPicker(
                    offered: role.available, taken: Set(draft.wrappedValue.skills.filter(\.on).map(\.id)),
                    empty:
                        "No other skills found. Skills come from OpenRig's shared skills, this project's "
                        + ".claude/skills and .agents/skills folders, and ~/.openrig/skills. Put a folder holding a "
                        + "SKILL.md in one of those to offer it here.",
                    add: { draft.wrappedValue.addSkill($0.id, why: $0.summary ?? "") },
                    close: { addingSkill = false },
                    focused: { if role.filterFocused != $0 { role.filterFocused = $0 } })
            }
        }
    }

    /// The same pop-ups as Add Seat and the Seats table: what a seat with this role runs when the rig picks nothing.
    private func defaults(_ draft: Binding<RoleDraft>) -> some View {
        let value = draft.wrappedValue
        let choices = rig.choices(for: value.runtime)
        let label = Runtime.label(value.runtime)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Defaults").font(.headline)
            Text(role.seatKeeps ?? "What a seat with this role runs unless its rig picks something else.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Runtime").gridColumnAlignment(.trailing)
                    Picker(
                        "Runtime",
                        selection: Binding(
                            get: { value.runtime },
                            set: { draft.wrappedValue.setRuntime($0, models: rig.choices(for: $0)) })
                    ) {
                        ForEach(RoleDraft.runtimes, id: \.self) { Text(Runtime.label($0)).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityHint("The program that runs the seat's agent")
                }
                GridRow {
                    Text("Model")
                    VStack(alignment: .leading, spacing: 6) {
                        Picker(
                            "Model",
                            selection: Binding(
                                get: { typesModel ? Self.other : value.model },
                                set: {
                                    if $0 == Self.other {
                                        typesModel = true
                                    } else {
                                        typesModel = false
                                        draft.wrappedValue.setModel($0, models: choices)
                                    }
                                })
                        ) {
                            Text("\(label) default").tag(String?.none)
                            ForEach(choices.models(including: value.model)) { Text($0.label).tag(Optional($0.id)) }
                            Divider()
                            Text("Other…").tag(Optional(Self.other))
                        }
                        .labelsHidden()
                        .accessibilityHint("The model the agent uses. The first choice leaves it to the runtime.")
                        if typesModel {
                            TextField(
                                "Model ID",
                                text: Binding(
                                    get: { value.model ?? "" },
                                    set: { draft.wrappedValue.setModel(ModelChoices.typed($0), models: choices) }),
                                prompt: Text(value.runtime == "claude-code" ? "claude-opus-5-5" : "model ID")
                            )
                            .labelsHidden()
                            .accessibilityLabel("Model ID")
                        }
                    }
                }
                GridRow {
                    Text("Effort")
                    Picker("Effort", selection: draft.effort) {
                        Text("\(label) default").tag(String?.none)
                        ForEach(choices.efforts(for: value.model), id: \.self) {
                            Text(ModelChoices.effortLabel($0)).tag(Optional($0))
                        }
                        if let effort = value.effort, !choices.efforts(for: value.model).contains(effort) {
                            Text("\(effort) (not offered by \(label))").tag(Optional(effort))
                        }
                    }
                    .labelsHidden()
                    .accessibilityHint("How long the model thinks before it acts. Higher is slower and more careful.")
                }
            }
            .font(.callout)
        }
    }

    /// A label over its control, with what the field means under it.
    private func field(
        _ title: String, help: String, labelsControl: Bool = true, @ViewBuilder _ control: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).accessibilityHidden(labelsControl)
            if labelsControl {
                control().accessibilityLabel(title).accessibilityHint(help)
            } else {
                control()
            }
            Text(help)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .readableWidth()
                .accessibilityHidden(true)
        }
    }
}
