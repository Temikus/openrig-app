import RigDomain
import RigModel
import SwiftUI

/// Rig › New Rig…: three steps in a sheet over the main window (Start, Seats, Review), then Launch Rig.
struct NewRigSheet: View {
    @State var model: NewRigStore
    @Environment(ActionStore.self) private var actions
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager
    @State private var confirmingDiscard = false
    @State private var confirmingRoleDiscard = false
    @State private var hoveredStep: NewRigStore.Step?

    /// The parent window's content size: the sheet never grows past it, so the footer stays on screen.
    @State private var room: CGSize?

    var body: some View {
        HStack(spacing: 0) {
            steps
            Divider()
            ScrollView {
                Group {
                    switch model.step {
                    case .start: NewRigStart(model: model)
                    case .seats: NewRigSeats(model: model)
                    case .review: NewRigReview(model: model)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(20)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .frame(width: Self.side(1120, room?.width, floor: 600), height: Self.side(640, room?.height, floor: 380))
        .background(ParentWindowSize(size: $room))
        .task { await model.load() }
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        .onDisappear { model.close() }
        .onChange(of: model.step) { actions.clear(NewRigStore.actionKey) }
        .onChange(of: model.draft) { actions.clear(NewRigStore.actionKey) }
        .confirmationDialog("Close without launching?", isPresented: $confirmingDiscard) {
            Button("Close", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text(
                model.isSaved
                    ? "\(model.name) stays in your library as it was last saved; changes made since aren't kept. "
                        + "Start it later with rig up \(model.name)."
                    : "Your choices here won't be kept. Nothing on disk changes, and your project folder isn't touched."
            )
        }
    }

    /// `ideal`, shrunk to fit `room` with a margin, but not below `floor`.
    static func side(_ ideal: CGFloat, _ room: CGFloat?, floor: CGFloat) -> CGFloat {
        guard let room else { return ideal }
        return max(floor, min(ideal, room - 40))
    }

    /// Steps reached before are buttons; one ahead opens only when every step before it is complete.
    private var steps: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(NewRigStore.Step.allCases) { step in
                if model.canGo(to: step) {
                    Button {
                        model.go(to: step)
                    } label: {
                        stepLabel(step)
                            .background(
                                hoveredStep == step ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                                in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .onHover { hoveredStep = $0 ? step : (hoveredStep == step ? nil : hoveredStep) }
                    .help(step.rawValue < model.step.rawValue ? "Back to \(step.title)" : "Go to \(step.title)")
                } else {
                    stepLabel(step)
                }
            }
            Spacer()
        }
        .padding(12)
        .frame(width: 130)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Steps")
    }

    private func stepLabel(_ step: NewRigStore.Step) -> some View {
        let current = step == model.step
        let done = step.rawValue < model.furthest.rawValue && !current
        return Label {
            Text(step.title).fontWeight(current ? .semibold : .regular)
        } icon: {
            Image(systemName: done ? "checkmark.circle.fill" : "\(step.rawValue + 1).circle\(current ? ".fill" : "")")
                .foregroundStyle(done || current ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .foregroundStyle(done || current ? .primary : .secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityValue(done ? "Done" : "")
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private var problem: String? {
        switch model.step {
        case .start, .seats: model.problem(at: model.step)
        case .review:
            model.preflight.map { preflight in
                preflight.ready ? nil : NewRigStore.toFix(model.notes(preflight.errors).count)
            } ?? nil
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let role = model.makingRole {
                newRoleActions(role)
            } else if let form = model.adding {
                addSeatActions(form)
            } else if let seat = model.detailSeat.flatMap(model.seat) {
                detailActions(seat)
            } else {
                stepActions
            }
        }
        .font(.callout)
        .lineLimit(2)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// While Add Seat shows, the footer is its action row: Cancel (Esc) closes the panel, not the sheet.
    @ViewBuilder private func addSeatActions(_ form: AddSeatForm) -> some View {
        let problem = model.problem(adding: form)
        // The Links row sits below the fold on a short sheet: the footer says them where Add Seat is pressed.
        let links = model.links(adding: form).map { "Links: " + AddSeatPanel.linksText($0, form: form, model: model) }
        Text(problem ?? links ?? "").foregroundStyle(.secondary)
        Spacer(minLength: 8)
        Button("Cancel") { model.adding = nil }
            // Esc with a search typed clears it first (AddSeatPanel).
            .keyboardShortcut(form.search.isEmpty ? .cancelAction : nil)
        Button("Add Seat") { model.add(form) }
            .keyboardShortcut(.defaultAction)
            .disabled(problem != nil)
    }

    /// While New role shows, the footer is its action row. Cancel (Esc) asks first when there is a draft or one is on
    /// its way, and goes back to Add Seat or the seat's detail; Save (Return) saves the role.
    @ViewBuilder private func newRoleActions(_ role: NewRoleStore) -> some View {
        let name = role.name
        if role.phase == .saving {
            ProgressView().controlSize(.small)
            Text(role.saved == nil ? "Saving \(name) to your library…" : "Looking for \(name) in the role list…")
                .foregroundStyle(.secondary)
        } else if let error = role.saveError {
            Text(error.message).foregroundStyle(.red).help(error.detail ?? "")
        } else if role.phase == .drafting {
            Text(
                role.draft == nil
                    ? "Waiting for the draft. You can edit all of it before saving."
                    : "Wait for the new draft, or Cancel Draft to keep this one."
            )
            .foregroundStyle(.secondary)
        } else if let problem = role.problems.first {
            Text(problem).foregroundStyle(.secondary)
        } else if role.draft != nil {
            Text(role.saveText).foregroundStyle(.secondary)
        } else {
            Text("Draft the role first. You can edit all of it before saving.").foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        // After a save, the role is in the library: Close loses nothing, so it doesn't ask.
        Button(role.saved == nil ? "Cancel" : "Close") {
            if role.hasWork { confirmingRoleDiscard = true } else { model.closeRole() }
        }
        // Esc in role.md or the skill filter is theirs first.
        .keyboardShortcut(role.ownsEscape ? nil : .cancelAction)
        .disabled(role.phase == .saving)
        .help(
            role.saved != nil
                ? "Go back. \(name) stays in your library."
                : role.phase == .drafting || role.requestOpen
                    ? "Withdraw the request and go back" : "Go back without saving the role"
        )
        .confirmationDialog("Discard the new role?", isPresented: $confirmingRoleDiscard) {
            Button("Discard Role", role: .destructive) { model.closeRole() }
            Button("Keep Editing", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            Text(roleDiscardText(role))
        }
        Button(role.saveTitle) { Task { await model.saveRole() } }
            // Return in role.md is a new line, and in the request field never saves.
            .keyboardShortcut(role.ownsReturn ? nil : .defaultAction)
            .disabled(
                role.draft == nil || (role.saved == nil && !role.problems.isEmpty) || role.phase == .saving
                    || role.phase == .drafting)
    }

    private func roleDiscardText(_ role: NewRoleStore) -> String {
        let open = role.phase == .drafting || role.requestOpen
        let withdrawn = open ? " The request to the kernel's lead is withdrawn." : ""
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

    /// While a seat's detail shows, the footer is its own: Done (Return) and the detail's All Seats (Esc) go back to
    /// the list, not to another step or out of the sheet.
    @ViewBuilder private func detailActions(_ seat: RigDraft.Seat) -> some View {
        Text(
            "Changes here are for \(seat.member) only. The \(model.roles[seat.id] ?? "seat's") role and its files "
                + "don't change."
        )
        .foregroundStyle(.secondary)
        Spacer(minLength: 8)
        Button("Done") { model.detailSeat = nil }
            // Return in the notes is a new line; in the skill filter it adds the only match.
            .keyboardShortcut(model.detailTyping ? nil : .defaultAction)
    }

    @ViewBuilder private var stepActions: some View {
        if model.step == .review, case .failed(let message)? = actions.status[NewRigStore.actionKey] {
            Text(message).foregroundStyle(.red).lineLimit(2).textSelection(.enabled)
        } else if model.isLaunching {
            ProgressView().controlSize(.small)
            Text("Launching \(model.name)…").foregroundStyle(.secondary)
        } else if let problem {
            Text(problem).foregroundStyle(model.step == .review ? .red : .secondary)
        } else if model.step == .start, let picked = model.picked {
            Text("\(picked.entry.name) · \(seatCount(picked.draft.seats.count))")
                .foregroundStyle(.secondary)
        } else if model.step == .start, model.startsBlank {
            Text("Blank Rig · add its seats next").foregroundStyle(.secondary)
        } else if model.step == .seats, let draft = model.draft {
            Text(seatCount(draft.seats.count)).foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        Button("Cancel", role: .cancel) {
            if model.hasWork { confirmingDiscard = true } else { dismiss() }
        }
        .keyboardShortcut(.cancelAction)
        // Launch keeps going without the sheet, and closing it would delete the folder it is adding.
        .disabled(model.isLaunching)
        if model.step != .start {
            Button("Back") { model.step = NewRigStore.Step(rawValue: model.step.rawValue - 1) ?? .start }
                .disabled(model.isLaunching)
        }
        if model.step == .review {
            Button("Launch Rig") {
                Task { if await model.launch() { dismiss() } }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canLaunch)
        } else {
            Button("Continue") { model.go(to: NewRigStore.Step(rawValue: model.step.rawValue + 1) ?? .review) }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
        }
    }
}

func seatCount(_ n: Int) -> String { n == 1 ? "1 seat" : "\(n) seats" }

extension Runtime {
    /// The runtimes a seat's pop-up offers. Stub is a test adapter: DEBUG builds only.
    static var offered: [String] {
        #if DEBUG
            all
        #else
            all.filter { $0 != "stub" }
        #endif
    }

    /// A runtime as the pop-ups name it.
    static func choiceLabel(_ runtime: String) -> String {
        if runtime == terminal { return "Terminal (no agent)" }
        return isCommunity(runtime) ? "\(runtime) (community)" : label(runtime)
    }
}

/// A runtime pop-up's items: OpenRig's own, then a divider and the community harnesses.
struct RuntimeItems: View {
    let runtimes: [String]

    var body: some View {
        let community = runtimes.filter(Runtime.isCommunity)
        ForEach(runtimes.filter { !Runtime.isCommunity($0) }, id: \.self) { Text(Runtime.choiceLabel($0)).tag($0) }
        if !community.isEmpty {
            Divider()
            ForEach(community, id: \.self) { Text(Runtime.choiceLabel($0)).tag($0) }
        }
    }
}

// MARK: - Start

struct NewRigStart: View {
    @Bindable var model: NewRigStore
    /// A different template, picked while the seats have edits: waits for "Switch Template".
    @State private var replacing: NewRigStore.Template?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("What will this rig work on?").font(.title2.bold())
                Text("Pick the project folder and a name, then a template or a blank rig.")
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                folderAndName
                if let problem = model.nameProblem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 220, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .help(model.specExists ? model.destination.path(percentEncoded: false) : "")
                }
            }
            if model.isSaved {
                Text(
                    "\(model.name) is saved to your library, so its name and template are fixed. Seats can still change."
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Picker("Start from", selection: Binding(get: { model.startsBlank }, set: { model.startBlank($0) }))
                    {
                        Text("Template").tag(false)
                        Text("Blank Rig").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .disabled(model.isSaved)
                    Text(
                        model.startsBlank
                            ? "No seats yet: you add each one, with the role it plays, on the next step."
                            : "Start from a rig that ships with OpenRig, or one you saved."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
                if let note = model.setAsideNote {
                    Label(note, systemImage: "tray.full").font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.startsBlank {
                EmptyView()
            } else if model.loading {
                ProgressView("Reading the spec library…").frame(maxWidth: .infinity)
            } else if let error = model.loadError {
                ContentUnavailableView {
                    Label("No Templates", systemImage: "square.stack.3d.up.slash")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await model.loadTemplates() } }
                    Button("Use Blank Rig") { model.startBlank(true) }
                        .disabled(model.isSaved)
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
                    ForEach(model.templates) { template in
                        TemplateCard(
                            template: template, picked: template.id == model.pickedID,
                            suggested: model.isSuggested(template)
                        ) { choose(template) }
                        .disabled(model.isSaved && template.id != model.pickedID)
                    }
                }
                // The arrow keys pick the template before or after; Return is Continue.
                .focusable(!model.isSaved)
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    step(press.key == .leftArrow ? -1 : 1)
                    return .handled
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Templates")
            }
        }
        .confirmationDialog(
            "Switch to the \(replacing?.entry.name ?? "") template?",
            isPresented: Binding {
                replacing != nil
            } set: {
                if !$0 { replacing = nil }
            },
            presenting: replacing
        ) { template in
            Button("Switch Template", role: .destructive) { model.pick(template) }
            Button("Keep Seats", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: { template in
            Text(
                "Your seat changes to \(model.picked?.entry.name ?? "the template") will be replaced. ⌘Z brings them back."
            )
        }
    }

    private var folderAndName: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Project folder").font(.caption).foregroundStyle(.secondary)
                Text(model.folder?.path(percentEncoded: false) ?? "No folder chosen")
                    .font(.callout.monospaced())
                    .foregroundStyle(model.folder == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
                    .accessibilityLabel("Project folder")
                    .accessibilityValue(model.folder?.path(percentEncoded: false) ?? "No folder chosen")
            }
            Button("Choose…") { model.chooseFolder() }
            VStack(alignment: .leading, spacing: 4) {
                Text("Rig name").font(.caption).foregroundStyle(.secondary)
                TextField(
                    "Rig name",
                    text: Binding(
                        get: { model.name },
                        set: {
                            model.name = $0; model.nameEdited = true
                        })
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Rig name")
                .disabled(model.isSaved)
            }
            .frame(width: 220)
        }
    }

    /// The picked card does nothing; another one asks first when the seats have edits.
    private func choose(_ template: NewRigStore.Template) {
        guard template.id != model.pickedID else { return }
        if model.draft?.hasSeatEdits == true { replacing = template } else { model.pick(template) }
    }

    /// Picks the template `by` places from the picked one, as the arrow keys do.
    private func step(_ by: Int) {
        let usable = model.templates.filter { !model.isSaved || $0.id == model.pickedID }
        guard !usable.isEmpty else { return }
        let at = usable.firstIndex { $0.id == model.pickedID }.map { $0 + by } ?? 0
        choose(usable[min(max(at, 0), usable.count - 1)])
    }
}

struct TemplateCard: View {
    let template: NewRigStore.Template
    let picked: Bool
    /// Marked as a good first rig.
    var suggested = false
    let pick: () -> Void
    @Environment(\.appearsActive) private var appearsActive

    private var summary: String { template.entry.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    private var source: String { template.entry.isBuiltin ? "Ships with OpenRig" : "Your saved spec" }

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(template.entry.name).fontWeight(.semibold)
                    Spacer()
                    Text(seatCount(template.draft.seats.count)).font(.caption).foregroundStyle(.secondary)
                }
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text(template.draft.seats.map(\.member).joined(separator: " · "))
                    .font(.caption)
                    .lineLimit(2)
                HStack {
                    Text(source).foregroundStyle(.secondary)
                    if suggested {
                        Spacer()
                        // The tint on the picked card's fill is under 3:1, too faint for caption text.
                        Label {
                            Text("Good first rig").foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "star.fill").foregroundStyle(.tint)
                        }
                    }
                }
                .font(.caption)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(.quaternary.opacity(picked ? 0.8 : 0.35), in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(picked ? (appearsActive ? Color.accentColor : .secondary) : .clear, lineWidth: 2)
            }
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help(summary)
        .accessibilityLabel("\(template.entry.name), \(seatCount(template.draft.seats.count))")
        .accessibilityValue(
            "\(template.draft.seats.map(\.member).joined(separator: ", ")). \(source)\(suggested ? ". Good first rig" : "")"
        )
        .accessibilityHint(summary)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// Harnesses found on the PATH without a preset, with Add Preset for those New Rig has a tested preset for.
struct HarnessCaption: View {
    let model: NewRigStore
    @State private var pending: KnownHarness?

    var body: some View {
        let needing = model.needingPresets
        VStack(alignment: .leading, spacing: 4) {
            if !needing.isEmpty {
                let one = needing.count == 1
                Text(
                    "\(model.needingPresetsList) \(one ? "is" : "are") on your PATH but can't be a seat's runtime "
                        + "until \(one ? "it has" : "each has") a community harness preset in "
                        + "\(model.harnessFolderShown)."
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                ForEach(needing.filter { model.presetFile(for: $0) != nil }) { harness in
                    Button("Add \(harness.name) Preset…") { pending = harness }
                        .buttonStyle(.link)
                        .help("Write a preset so a seat can run \(harness.name)")
                }
                if let examples = model.examplePresets {
                    Button("Show Example Presets") { NSWorkspace.shared.activateFileViewerSelecting([examples]) }
                        .buttonStyle(.link)
                        .help("OpenRig's example presets and launchers, with the setup each one needs")
                }
            }
            if let failure = model.presetFailure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .confirmationDialog(
            "Add a preset for \(pending?.name ?? "")?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { harness in
            Button("Add Preset") { Task { await model.addPreset(for: harness) } }
            Button("Cancel", role: .cancel) {}
        } message: { harness in
            Text(presetMessage(harness))
        }
    }

    private func presetMessage(_ harness: KnownHarness) -> String {
        guard let file = model.presetFile(for: harness) else { return "" }
        let path = (file.url.path as NSString).abbreviatingWithTildeInPath
        let command = file.yaml.split(separator: "\n").first { $0.hasPrefix("command: ") }?.dropFirst(9) ?? ""
        let limits = harness.presetLimits.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }
        return
            (["New Rig writes \(path), which starts \(command) in a seat."] + limits
            + ["You can edit or remove the file later."]).joined(separator: " ")
    }
}

// MARK: - Seats

struct NewRigSeats: View {
    @Bindable var model: NewRigStore
    /// Back on "Add Seat…" when the panel closes.
    @FocusState private var addFocused: Bool

    var body: some View {
        Group {
            if let role = model.makingRole {
                NewRolePanel(rig: model, role: role)
            } else if let form = model.adding {
                AddSeatPanel(model: model, form: form)
            } else if let id = model.detailSeat, let seat = model.seat(id) {
                SeatDetail(model: model, seat: seat)
            } else {
                seats
            }
        }
        .onChange(of: model.adding == nil) { _, closed in
            if closed { addFocused = true }
        }
    }

    private var seats: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Seats").font(.title2.bold())
                    Spacer()
                    if model.draft?.seats.isEmpty == false { addButton }
                }
                Text(
                    (model.startsBlank
                        ? "Add the seats this rig needs."
                        : "From \(model.picked?.entry.name ?? "the template"). Change a runtime, model or effort, "
                            + "or add and remove seats.")
                        + (model.draft?.seats.contains { $0.runtime != Runtime.terminal } == true
                            ? " Click a seat's name to see what it reads at startup and give it notes or skills."
                            : "")
                )
                .foregroundStyle(.secondary)
            }
            if let draft = model.draft, draft.seats.isEmpty {
                ContentUnavailableView {
                    Label("No Seats Yet", systemImage: "person.2")
                } description: {
                    Text("Each seat is an agent playing a role, such as orchestrator or reviewer, or a plain terminal.")
                    RolesStatus(model: model)
                } actions: {
                    addButton
                }
            } else if let draft = model.draft {
                table(draft)
                captions(draft)
                // Always under the table: the table is about 1040 pt wide, wider than the step at the sheet's 1120.
                SeatsPreview(model: model, draft: draft)
            }
        }
    }

    private func table(_ draft: RigDraft) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Seat")
                    Text("Role")
                    Text("Runtime")
                    Text("Model")
                    Text("Effort")
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Divider()
                ForEach(draft.seats) { seat in
                    SeatRow(model: model, seat: seat)
                }
            }
        }
    }

    @ViewBuilder private func captions(_ draft: RigDraft) -> some View {
        Text(
            "The first model choice follows the seat's role, or the runtime's default if the role names none. "
                + "Pick a model to set it for this rig. ⌘Z undoes any change."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        // The preview draws each link; this says where an added seat's come from.
        if !draft.addedEdges.isEmpty {
            Text("Links for added seats come from how the templates use their roles.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !model.needingPresets.isEmpty || model.presetFailure != nil { HarnessCaption(model: model) }
    }

    /// Always on: Terminal needs no role, so a missing role library doesn't block it.
    private var addButton: some View {
        Button("Add Seat…", systemImage: "plus") { model.adding = AddSeatForm() }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .focused($addFocused)
            .help("Add a seat and pick the role it plays (⇧⌘A)")
    }
}

/// Opens New role from Add Seat or a seat's detail. When drafting can't work, it is off and says why under it.
struct NewRoleLink: View {
    let model: NewRigStore

    var body: some View {
        let unavailable = model.newRoleUnavailable
        let seat = model.adding == nil ? model.detailSeat.flatMap(model.seat) : nil
        VStack(alignment: .leading, spacing: 3) {
            Button(seat.map { "Make a new role for \($0.member)…" } ?? "None of the roles fit? Make a new role…") {
                model.makeRole()
            }
            .buttonStyle(.link)
            .disabled(unavailable != nil)
            .accessibilityHint(unavailable ?? "")
            if let note = unavailable ?? seat.map(replaceNote) {
                Text(note)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(unavailable != nil)
            }
        }
    }

    private func replaceNote(_ seat: RigDraft.Seat) -> String {
        let role = model.roles[seat.id] ?? "current"
        return "The kernel's lead drafts a role from your request, and \(seat.member) takes it in place of the \(role) "
            + "role. The \(role) role itself doesn't change."
    }
}

/// Roles still loading, or why they failed with Try Again. Terminal works either way.
struct RolesStatus: View {
    let model: NewRigStore

    var body: some View {
        if model.rolesLoading {
            Label {
                Text("Reading roles…")
            } icon: {
                ProgressView().controlSize(.small)
            }
            .foregroundStyle(.secondary)
        } else if let error = model.rolesError {
            HStack(alignment: .firstTextBaseline) {
                Label(
                    "OpenRig couldn't read its roles, so only Terminal is offered.",
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(.orange)
                .help(error)
                Button("Try Again") { Task { await model.loadRoles() } }
            }
        }
    }
}

/// Add Seat, in place of the Seats table: a role from the library (or Terminal), then the seat's name, pod, runtime,
/// model and effort. The sheet's footer is its action row.
struct AddSeatPanel: View {
    let model: NewRigStore
    @Bindable var form: AddSeatForm
    @State private var newPod = false
    /// The pod chosen before "New Pod…", for Use Existing to put back.
    @State private var podBeforeNew = ""
    @FocusState private var focus: Focus?

    private enum Focus { case search, list }
    private static let other = "\u{0}other"
    private static let terminalID = "\u{0}terminal"

    private var shown: [Role] {
        form.search.isEmpty
            ? model.roleLibrary
            : model.roleLibrary.filter {
                $0.name.localizedStandardContains(form.search) || $0.summary.localizedStandardContains(form.search)
            }
    }

    private var showsTerminal: Bool {
        form.search.isEmpty || "Terminal: a plain shell, no agent".localizedStandardContains(form.search)
    }

    private var firstRow: String? { showsTerminal ? Self.terminalID : shown.first?.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add a Seat").font(.title2.bold())
                Text("Pick a role. OpenRig suggests a name, pod and runtime you can change.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            roles
            Divider()
            fields
        }
        .onAppear { focus = .search }
        // Esc clears the search first; the footer's Cancel waits until it is empty.
        .onKeyPress(.escape) {
            guard !form.search.isEmpty else { return .ignored }
            form.search = ""
            return .handled
        }
    }

    private var roles: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Role").font(.headline)
                Spacer()
                searchField
            }
            List(selection: Binding(get: { selection }, set: { choose($0) })) {
                if showsTerminal {
                    row("Terminal", "A plain shell, no agent").tag(Self.terminalID)
                }
                ForEach(shown) { role in row(role.name, role.summary).tag(role.id) }
            }
            .listStyle(.bordered)
            .frame(height: 168)
            .focused($focus, equals: .list)
            .overlay {
                if shown.isEmpty, !showsTerminal { ContentUnavailableView.search(text: form.search) }
            }
            .accessibilityLabel("Roles")
            RolesStatus(model: model).font(.callout)
            Text(roleText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            NewRoleLink(model: model)
        }
    }

    /// A field with a search field's look. `.searchable` needs a toolbar, which the sheet has none of.
    private var searchField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search roles", text: $form.search, prompt: Text("Search by name or what it does"))
                .textFieldStyle(.plain)
                .accessibilityLabel("Search roles")
                .accessibilityAddTraits(.isSearchField)
                .focused($focus, equals: .search)
                .onSubmit { if form.pick == nil { choose(firstRow) } }
                .onKeyPress(.downArrow) {
                    focus = .list
                    if form.pick == nil { choose(firstRow) }
                    return .handled
                }
            if !form.search.isEmpty {
                Button {
                    form.search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
        .frame(maxWidth: 240)
    }

    /// One line: the whole summary is in the tooltip, VoiceOver's value and under the list.
    private func row(_ name: String, _ summary: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).fontWeight(.semibold).frame(width: 140, alignment: .leading)
            Text(summary).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(summary)
    }

    private var selection: String? {
        switch form.pick {
        case nil: nil
        case .terminal: Self.terminalID
        case .role(let role): role.id
        }
    }

    private func choose(_ id: String?) {
        guard let id else { return }
        let pod = form.pod
        if id == Self.terminalID {
            model.choose(.terminal, in: form)
        } else if let role = model.roleLibrary.first(where: { $0.id == id }) {
            model.choose(.role(role), in: form)
        }
        // A suggested pod shows in the pop-up; one the person is typing stays in the field.
        if form.pod != pod { newPod = false }
    }

    /// The picked row's whole summary: the rows cut it to one line.
    private var roleText: String {
        switch form.pick {
        case nil: "Pick a role to see what it does."
        case .terminal: "Terminal: a plain shell in the project folder, with no agent and no role."
        case .role(let role):
            role.summary.isEmpty ? "\(role.name) has no description." : "\(role.name): \(role.summary)"
        }
    }

    private var fields: some View {
        let choices = model.choices(for: form.runtime)
        let picked = form.pick != nil
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 12) {
            field(
                "Seat name",
                help: "A short name for this seat, unique in the rig, such as build. Lower-case letters, digits, "
                    + "- and _."
            ) {
                TextField("Seat name", text: $form.member, prompt: Text("build")).labelsHidden().disabled(!picked)
                    .accessibilityLabel("Seat name")
            }
            field("Pod", help: "The group the seat joins, such as dev. A pod's seats show together on the canvas.") {
                pod.disabled(!picked)
            }
            field(
                "Runtime",
                help: form.isTerminal
                    ? "A terminal seat runs no agent."
                    : "The program that runs the seat's agent. " + model.harnessHelp
            ) {
                Picker(
                    "Runtime",
                    selection: Binding(
                        get: { form.runtime }, set: { form.setRuntime($0, models: model.choices(for: $0)) })
                ) {
                    RuntimeItems(runtimes: form.isTerminal ? [Runtime.terminal] : model.agentRuntimes)
                }
                .labelsHidden()
                .disabled(!picked || form.isTerminal)
            }
            field(
                "Model",
                help: !form.runsAgent
                    ? "Only an agent seat has a model."
                    : form.picksModel
                        ? "The model the agent uses. The first choice leaves it to the role, or to the runtime if "
                            + "the role names none."
                        : NewRigStore.noModelHelp(form.runtime)
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    Picker(
                        "Model",
                        selection: Binding(
                            get: { form.typesModel ? Self.other : form.model },
                            set: {
                                if $0 == Self.other {
                                    form.typesModel = true
                                } else {
                                    form.setModel($0, models: choices)
                                }
                            })
                    ) {
                        Text(choices.roleDefault(model: roleDefault?.model, runtime: form.runtime))
                            .tag(String?.none)
                        ForEach(choices.models) { Text($0.label).tag(Optional($0.id)) }
                        Divider()
                        Text("Other…").tag(Optional(Self.other))
                    }
                    .labelsHidden()
                    .disabled(!form.picksModel)
                    if form.typesModel, form.picksModel {
                        TextField(
                            "Model ID", text: $form.typedModel,
                            prompt: Text(
                                form.runtime == "claude-code" ? "claude-opus-5-5" : choices.models.first?.id ?? "")
                        )
                        .labelsHidden()
                        .accessibilityLabel("Model ID")
                    }
                }
            }
            field(
                "Effort",
                help: !form.runsAgent
                    ? "Only an agent seat has an effort level."
                    : form.picksEffort
                        ? "How long the model thinks before it acts. Higher is slower and more careful."
                        : NewRigStore.noEffortHelp(form.runtime)
            ) {
                Picker("Effort", selection: $form.effort) {
                    Text(form.runsAgent ? "\(Runtime.label(form.runtime)) default" : "None").tag(String?.none)
                    ForEach(choices.efforts(for: form.model), id: \.self) {
                        Text(ModelChoices.effortLabel($0)).tag(Optional($0))
                    }
                }
                .labelsHidden()
                .disabled(!form.picksEffort)
            }
            if let links = model.links(adding: form) {
                field(
                    "Links",
                    help: "Set from how OpenRig's templates use this role. Links can't be chosen here."
                ) {
                    Text(Self.linksText(links, form: form, model: model)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    static func linksText(_ links: [RigDraft.Edge], form: AddSeatForm, model: NewRigStore) -> String {
        if !links.isEmpty { return links.map(\.plainWords).joined(separator: "; ") + "." }
        guard let role = form.role else { return "None: a terminal seat has no role, so it has no links." }
        if model.draft?.seats.isEmpty ?? true { return "None yet: this is the rig's first seat." }
        return "None. No template links the \(role.name) role to a role in this rig."
    }

    /// The rig's pods, and the suggested or typed one marked "(new)" when the rig doesn't have it yet.
    @ViewBuilder private var pod: some View {
        let pods = model.draft?.pods ?? []
        if newPod {
            HStack {
                TextField("Pod", text: $form.pod, prompt: Text("review")).labelsHidden().accessibilityLabel("Pod")
                if !pods.isEmpty {
                    Button("Use Existing") {
                        newPod = false
                        form.pod = podBeforeNew
                    }
                    .help("Back to the pod pop-up, to pick one of the rig's pods")
                }
            }
        } else {
            Picker(
                "Pod",
                selection: Binding(
                    get: { form.pod },
                    set: {
                        if $0 == Self.other {
                            podBeforeNew = form.pod
                            newPod = true
                            form.pod = ""
                        } else {
                            form.pod = $0
                        }
                    })
            ) {
                if form.pod.isEmpty { Text(pods.isEmpty ? "None yet" : "Choose a Pod").tag("") }
                ForEach(pods, id: \.self) { Text($0).tag($0) }
                if !form.pod.isEmpty, !pods.contains(form.pod) { Text("\(form.pod) (new)").tag(form.pod) }
                Divider()
                Text("New Pod…").tag(Self.other)
            }
            .labelsHidden()
        }
    }

    /// A labelled row: the control, capped so wide panes don't stretch it, with what the field means under it.
    private func field(_ title: String, help: String, @ViewBuilder _ control: () -> some View) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.trailing)
            VStack(alignment: .leading, spacing: 3) {
                control().frame(maxWidth: 260, alignment: .leading).accessibilityHint(help)
                Text(help)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var roleDefault: RoleDefault? {
        guard let seat = form.seat, let draft = model.draft else { return nil }
        return draft.roleDefault(seat)
    }
}

struct SeatRow: View {
    let model: NewRigStore
    let seat: RigDraft.Seat
    /// "Other…": a full model ID, for a version or line the runtime's list doesn't name.
    @State private var typing = false
    @State private var typed = ""
    private static let other = "\u{0}other"

    var body: some View {
        let choices = model.choices(for: seat.runtime)
        let agentSeat = seat.runtime != Runtime.terminal && seat.runtime != "stub"
        GridRow {
            VStack(alignment: .leading, spacing: 0) {
                if seat.runtime == Runtime.terminal {
                    Text(seat.member).fontWeight(.semibold)
                        .help(
                            "A terminal seat runs a shell, so it reads no startup files. Its notes and skills are "
                                + "kept for when you switch it back.")
                } else {
                    // Opens the seat's detail: its guidance, notes and skills. A community seat's has no skills.
                    let community = Runtime.isCommunity(seat.runtime)
                    Button(seat.member) { model.detailSeat = seat.id }
                        .buttonStyle(.link)
                        .fontWeight(.semibold)
                        .help(
                            "Show what \(seat.member) reads at startup, and give it notes\(community ? "" : " or skills")"
                        )
                        .accessibilityHint(
                            community
                                ? "Shows what it reads at startup and its notes"
                                : "Shows what it reads at startup, its notes and its skills")
                }
                Text(["\(seat.pod) pod", seat.extras].compactMap(\.self).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
            .contextMenu { removeItem }
            role
                .lineLimit(1)
                .contentShape(.rect)
                .contextMenu { removeItem }
            Picker(
                "Runtime for \(seat.id)",
                selection: Binding(get: { seat.runtime }, set: { model.setRuntime($0, for: seat.id) })
            ) {
                RuntimeItems(runtimes: runtimes)
            }
            .labelsHidden()
            .disabled(seat.isTerminal)
            Picker(
                "Model for \(seat.id)",
                selection: Binding(
                    get: { seat.model },
                    set: {
                        if $0 == Self.other {
                            typed = seat.model ?? ""
                            typing = true
                        } else {
                            model.setModel($0, for: seat.id)
                        }
                    })
            ) {
                let role = model.roleDefaults[seat.id]?.model
                Text(choices.roleDefault(model: role, runtime: seat.runtime)).tag(String?.none)
                ForEach(choices.models(including: seat.model)) { Text($0.label).tag(Optional($0.id)) }
                Divider()
                Text("Other…").tag(Optional(Self.other))
            }
            .labelsHidden()
            .disabled(!agentSeat || !choices.takesModel)
            .help(agentSeat && !choices.takesModel ? NewRigStore.noModelHelp(seat.runtime) : "")
            .popover(isPresented: $typing, arrowEdge: .bottom) { otherModel }
            Picker(
                "Effort for \(seat.id)",
                selection: Binding(get: { seat.effort }, set: { model.setEffort($0, for: seat.id) })
            ) {
                Text(agentSeat ? "\(Runtime.label(seat.runtime)) default" : "None").tag(String?.none)
                ForEach(levels(choices), id: \.self) { Text(ModelChoices.effortLabel($0)).tag(Optional($0)) }
            }
            .labelsHidden()
            .disabled(!agentSeat || !choices.takesEffort)
            .help(agentSeat && !choices.takesEffort ? NewRigStore.noEffortHelp(seat.runtime) : "")
            Button {
                model.remove(seat.id)
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .padding(.leading, 6)
            .help("Remove the \(seat.member) seat and its links to other seats. ⌘Z puts it back.")
            .accessibilityLabel("Remove the \(seat.member) seat")
        }
    }

    /// A terminal seat runs no agent, so the role it had is dropped from the spec.
    @ViewBuilder private var role: some View {
        if seat.runtime == Runtime.terminal {
            Text("None").foregroundStyle(.secondary).help("A terminal seat runs no agent, so it has no role.")
        } else {
            Text(model.roles[seat.id] ?? "")
        }
    }

    /// Stub, or a preset that isn't installed, only on a seat that already uses it. Terminal stays last among
    /// OpenRig's own, so an agent seat can become one.
    private var runtimes: [String] {
        seat.isTerminal ? [Runtime.terminal] : model.runtimes(keeping: seat.runtime) + [Runtime.terminal]
    }

    private var removeItem: some View {
        Button("Remove Seat") { model.remove(seat.id) }
    }

    private var otherModel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Model ID for \(seat.member)").font(.headline)
            TextField(placeholder, text: $typed)
                .frame(width: 240)
                .onSubmit(useTyped)
                .accessibilityLabel("Model ID for \(seat.id)")
            Text("Written to the spec as typed. It isn't checked until the seat starts.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { typing = false }
                Button("Use Model", action: useTyped)
                    .keyboardShortcut(.defaultAction)
                    .disabled(ModelChoices.typed(typed) == nil)
            }
        }
        .frame(width: 260)
        .padding()
    }

    /// A full ID in the seat's runtime's style: Claude Code's list holds only aliases.
    private var placeholder: String {
        seat.runtime == "claude-code"
            ? "claude-opus-5-5" : model.choices(for: seat.runtime).models.first?.id ?? "Model ID"
    }

    private func useTyped() {
        guard let id = ModelChoices.typed(typed) else { return }
        model.setModel(id, for: seat.id)
        typing = false
    }

    private func levels(_ choices: ModelChoices) -> [String] {
        var levels = choices.efforts(for: seat.model)
        if let effort = seat.effort, !levels.contains(effort) { levels.append(effort) }
        return levels
    }
}

// MARK: - Review

struct NewRigReview: View {
    let model: NewRigStore
    @State private var showsWarnings = false
    /// Copy shows "Copied" for a moment.
    @State private var copied = false

    /// The width Review has. The layout follows it, not the text's own width: a staged path is one long word, and
    /// ViewThatFits measured it unwrapped, so the spec never went beside the checks.
    @State private var width: CGFloat = 0
    static let sideBySide: CGFloat = 340 + 24 + 320

    var body: some View {
        Group {
            if width >= Self.sideBySide {
                // Grouped, so VoiceOver reads the checks, then the spec, not across them.
                HStack(alignment: .top, spacing: 24) {
                    summary.frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain)
                    spec(height: 420).frame(width: 320)
                        .accessibilityElement(children: .contain)
                }
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    summary
                    spec(height: 260)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width.rounded()
        } action: {
            width = $0
        }
        .onChange(of: model.preflight, initial: true) { foldWarnings() }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ready to launch \(model.name)?").font(.title2.bold())
                Text(
                    "\(seatCount(model.draft?.seats.count ?? 0)) in \(model.folder?.path(percentEncoded: false) ?? ""). "
                        + "Each seat starts in its own terminal."
                )
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .help(model.folder?.path(percentEncoded: false) ?? "")
            }
            checks
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    model.isSaved
                        ? "\(model.name) is in your library. Launch Rig updates it with these seats, then starts it."
                        : "Launch Rig saves this rig to your library as \(model.name), then starts it."
                )
                .fixedSize(horizontal: false, vertical: true)
                Text("Launch Rig runs").font(.caption).foregroundStyle(.secondary)
                Text(model.commands.joined(separator: "\n"))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            }
        }
    }

    private func spec(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("rig.yaml").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.yaml, forType: .string)
                    announce("Copied rig.yaml")
                    copied = true
                } label: {
                    // Both labels take space, so the button keeps one width.
                    ZStack {
                        Label("Copied", systemImage: "checkmark").hidden()
                        Label("Copy", systemImage: "doc.on.doc").hidden()
                        if copied {
                            Label("Copied", systemImage: "checkmark")
                        } else {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                    }
                    .labelStyle(.titleAndIcon)
                }
                .controlSize(.small)
                .disabled(model.yaml.isEmpty)
                .accessibilityLabel("Copy rig.yaml")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            ScrollView([.vertical, .horizontal]) {
                Text(model.yaml)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: height)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
            .accessibilityLabel("rig.yaml")
        }
    }

    /// Errors stay open, above the warnings. More than three warnings fold behind their count.
    @ViewBuilder private var checks: some View {
        if let preflight = model.preflight {
            let errors = model.notes(preflight.errors)
            let warnings = model.notes(preflight.warnings)
            VStack(alignment: .leading, spacing: 8) {
                if errors.isEmpty { CheckLine(text: "Preflight passed", tone: .ok) }
                ForEach(errors) { note in
                    CheckLine(note: note, tone: .error)
                        .adding(note.text == NewRigStore.noAnswer ? preflight.failure : nil)
                }
                if !warnings.isEmpty {
                    DisclosureGroup(isExpanded: $showsWarnings) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(warnings) { CheckLine(note: $0, tone: .warning) }
                        }
                        .padding(.top, 4)
                    } label: {
                        Label(
                            NewRigStore.warnings(warnings.count),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .symbolRenderingMode(.multicolor)
                        .font(.callout)
                    }
                }
                if !preflight.ready {
                    Button("Check Again") { Task { await model.review() } }
                        .disabled(model.isLaunching)
                        .help("Write the spec again and rerun the launch checks")
                }
            }
            Text("OpenRig checked this rig without starting anything.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ProgressView("Checking the spec…").controlSize(.small)
        }
    }

    private func foldWarnings() {
        showsWarnings = model.preflight.map { model.notes($0.warnings).count <= 3 } ?? false
    }
}

struct CheckLine: View {
    enum Tone { case ok, warning, error }
    let text: String
    var seats: [String] = []
    /// OpenRig's own words, when the line rewords them.
    var detail: [String] = []
    let tone: Tone

    init(text: String, tone: Tone) {
        self.text = text
        self.tone = tone
    }

    init(note: PreflightNote, tone: Tone) {
        text = note.text
        seats = note.seats
        detail = note.detail.filter { $0 != note.text }
        self.tone = tone
    }

    /// The line with `more` added to its tooltip.
    func adding(_ more: String?) -> CheckLine {
        var line = self
        if let more { line.detail.append(more) }
        return line
    }

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(text).foregroundStyle(tone == .error ? .red : .primary)
                if !seats.isEmpty {
                    Text(seats.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .help(detail.joined(separator: "\n"))
        } icon: {
            switch tone {
            case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .error: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }
}

/// Reports the size of the window a sheet hangs from, and keeps reporting as that window resizes.
struct ParentWindowSize: NSViewRepresentable {
    @Binding var size: CGSize?

    func makeNSView(context: Context) -> Reader { Reader(size: $size) }
    func updateNSView(_ view: Reader, context: Context) {}

    final class Reader: NSView {
        let size: Binding<CGSize?>
        private var observer: NSObjectProtocol?

        init(size: Binding<CGSize?>) {
            self.size = size
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            attach(tries: 20)
        }

        /// The sheet window gets its parent only once it is presented, after this view joins it: look again shortly.
        private func attach(tries: Int) {
            guard let window else { return }
            guard let parent = window.sheetParent else {
                if tries > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        self?.attach(tries: tries - 1)
                    }
                }
                return
            }
            report(parent)
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: parent, queue: .main
            ) { [weak self, weak parent] _ in
                MainActor.assumeIsolated {
                    if let parent { self?.report(parent) }
                }
            }
        }

        private func report(_ parent: NSWindow) {
            let room = parent.contentLayoutRect.size
            if size.wrappedValue != room { size.wrappedValue = room }
        }
    }
}
