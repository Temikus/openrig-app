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
        .frame(width: Self.side(960, room?.width, floor: 600), height: Self.side(640, room?.height, floor: 380))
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
                    ? "\(model.name) stays in your library, with its seats as last checked. Start it later with "
                        + "rig up \(model.name)."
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
            // While Add Seat shows, its own Cancel and Add Seat take Esc and Return.
            Button("Cancel", role: .cancel) {
                if model.hasWork { confirmingDiscard = true } else { dismiss() }
            }
            .keyboardShortcut(model.addingSeat ? nil : .cancelAction)
            // Launch keeps going without the sheet, and closing it would delete the folder it is adding.
            .disabled(model.isLaunching)
            if model.step != .start {
                Button("Back") { model.step = NewRigStore.Step(rawValue: model.step.rawValue - 1) ?? .start }
                    .disabled(model.isLaunching || model.addingSeat)
            }
            if model.step == .review {
                Button("Launch Rig") {
                    Task { if await model.launch() { dismiss() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.preflight?.ready != true || model.isLaunching)
            } else {
                Button("Continue") { model.go(to: NewRigStore.Step(rawValue: model.step.rawValue + 1) ?? .review) }
                    .keyboardShortcut(model.addingSeat ? nil : .defaultAction)
                    .disabled(problem != nil)
            }
        }
        .font(.callout)
        .lineLimit(2)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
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
        runtime == terminal ? "Terminal (no agent)" : label(runtime)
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
                        Label("Good first rig", systemImage: "star.fill").foregroundStyle(.tint)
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

// MARK: - Seats

struct NewRigSeats: View {
    @Bindable var model: NewRigStore

    var body: some View {
        if model.addingSeat {
            AddSeatPanel(model: model)
        } else {
            seats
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
                    model.startsBlank
                        ? "A blank rig. Add each seat it needs: one agent, or a plain terminal, and the role it plays."
                        : "From \(model.picked?.entry.name ?? "the template"). Change a runtime, model or effort, "
                            + "or add and remove seats."
                )
                .foregroundStyle(.secondary)
            }
            if let draft = model.draft, draft.seats.isEmpty {
                ContentUnavailableView {
                    Label("No Seats Yet", systemImage: "person.2")
                } description: {
                    Text("Add each seat the rig needs, and pick the role it plays.")
                } actions: {
                    addButton
                }
            } else if let draft = model.draft {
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
                Text(
                    "The first model choice follows the seat's role, or the runtime's default if the role names none. "
                        + "Pick a model to set it for this rig. ⌘Z undoes any change."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let draft = model.draft, !draft.addedEdges.isEmpty {
                Text(linksNote(draft.addedEdges))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var addButton: some View {
        Button("Add Seat…", systemImage: "plus") { model.addingSeat = true }
            .disabled(model.roleLibrary.isEmpty)
            .help(
                model.roleLibrary.isEmpty
                    ? "Your spec library has no roles (agent specs) for a seat to play"
                    : "Add a seat and pick the role it plays")
    }

    /// Who an added seat works with, as its role's templates link it; Review's spec shows them in full.
    private func linksNote(_ edges: [RigDraft.Edge]) -> String {
        "Added seats work together the way the templates link their roles: "
            + edges.map(\.plainWords).joined(separator: "; ") + "."
    }
}

/// Add Seat, in place of the Seats table: a role from the library, then the seat's name, pod, runtime, model and
/// effort. Its Cancel and Add Seat take Esc and Return while it shows.
struct AddSeatPanel: View {
    let model: NewRigStore
    @State private var search = ""
    @State private var role: Role?
    @State private var member = ""
    @State private var pod = ""
    @State private var newPod = false
    @State private var runtime = "claude-code"
    @State private var modelID: String?
    @State private var effort: String?
    @State private var typedModel = ""
    @FocusState private var searching: Bool

    private static let other = "\u{0}other"

    private var shown: [Role] {
        search.isEmpty
            ? model.roleLibrary
            : model.roleLibrary.filter {
                $0.name.localizedStandardContains(search) || $0.summary.localizedStandardContains(search)
            }
    }

    private var problem: String? {
        guard role != nil else { return "Pick the role this seat plays." }
        if modelID == Self.other, ModelChoices.typed(typedModel) == nil { return "Type a model ID, or pick a model." }
        return model.addSeatProblem(member: member, pod: pod)
    }

    private var agentSeat: Bool { runtime != Runtime.terminal && runtime != "stub" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                model.addingSeat = false
            } label: {
                Label("All Seats", systemImage: "chevron.backward")
            }
            .buttonStyle(.link)
            .help("Back to the seats, without adding one")
            VStack(alignment: .leading, spacing: 4) {
                Text("Add a Seat").font(.title2.bold())
                Text("Pick the role the seat plays, then name it. You can change its runtime, model and effort later.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            roles
            Divider()
            fields
            HStack(spacing: 8) {
                Text(problem ?? "").foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 8)
                Button("Cancel") { model.addingSeat = false }
                    .keyboardShortcut(.cancelAction)
                Button("Add Seat", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
            .font(.callout)
        }
        .onAppear { searching = true }
    }

    private var roles: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Role").font(.headline)
                Spacer()
                TextField("Search roles", text: $search, prompt: Text("Search by name or what it does"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                    .focused($searching)
            }
            List(
                shown,
                selection: Binding(get: { role?.id }, set: { id in pick(model.roleLibrary.first { $0.id == id }) })
            ) { role in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(role.name).fontWeight(.semibold).frame(width: 140, alignment: .leading)
                    Text(role.summary).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .help(role.summary)
                .tag(role.id)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(role.name)
                .accessibilityValue(role.summary)
            }
            .frame(height: 168)
            .overlay {
                if shown.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .accessibilityLabel("Roles")
            Text(roleText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The picked role's whole summary: the rows cut it to one line.
    private var roleText: String {
        guard let role else { return "Pick a role to see what it does." }
        return role.summary.isEmpty ? "\(role.name) has no description." : "\(role.name): \(role.summary)"
    }

    private var fields: some View {
        let choices = model.choices(for: runtime)
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 12) {
            field(
                "Seat name",
                help: "A short name for this seat, unique in the rig, such as build. Lower-case letters, digits, "
                    + "- and _."
            ) {
                TextField("Seat name", text: $member, prompt: Text("build")).labelsHidden()
            }
            field("Pod", help: "The group the seat joins, such as dev. A pod's seats show together on the canvas.") {
                if newPod {
                    HStack {
                        TextField("Pod", text: $pod, prompt: Text("review")).labelsHidden()
                        if !(model.draft?.pods.isEmpty ?? true) {
                            Button("Use Existing") { choosePod(model.draft?.pods.first ?? "") }
                                .help("Pick one of the rig's pods instead")
                        }
                    }
                } else {
                    Picker("Pod", selection: Binding(get: { pod }, set: { choosePod($0) })) {
                        ForEach(pods, id: \.self) { Text($0).tag($0) }
                        Divider()
                        Text("New Pod…").tag(Self.other)
                    }
                    .labelsHidden()
                }
            }
            field(
                "Runtime",
                help: "The program that runs the seat's agent. Terminal (no agent) gives the seat a plain shell."
            ) {
                Picker("Runtime", selection: Binding(get: { runtime }, set: { setRuntime($0) })) {
                    ForEach(Runtime.offered, id: \.self) { Text(Runtime.choiceLabel($0)).tag($0) }
                }
                .labelsHidden()
            }
            field(
                "Model",
                help: agentSeat
                    ? "The model the agent uses. The first choice leaves it to the role, or to the runtime if the "
                        + "role names none."
                    : "A \(Runtime.label(runtime).lowercased()) seat runs no model."
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Model", selection: $modelID) {
                        Text(choices.roleDefault(model: roleDefault?.model(on: runtime), runtime: runtime))
                            .tag(String?.none)
                        ForEach(choices.models) { Text($0.label).tag(Optional($0.id)) }
                        Divider()
                        Text("Other…").tag(Optional(Self.other))
                    }
                    .labelsHidden()
                    .disabled(!agentSeat)
                    if modelID == Self.other, agentSeat {
                        TextField(
                            "Model ID", text: $typedModel,
                            prompt: Text(runtime == "claude-code" ? "claude-opus-5-5" : choices.models.first?.id ?? "")
                        )
                        .labelsHidden()
                        .accessibilityLabel("Model ID")
                    }
                }
            }
            field(
                "Effort",
                help: agentSeat
                    ? "How long the model thinks before it acts. Higher is slower and more careful."
                    : "Only an agent seat has an effort level."
            ) {
                Picker("Effort", selection: $effort) {
                    Text(agentSeat ? "\(Runtime.label(runtime)) default" : "None").tag(String?.none)
                    ForEach(choices.efforts(for: modelID), id: \.self) {
                        Text(ModelChoices.effortLabel($0)).tag(Optional($0))
                    }
                }
                .labelsHidden()
                .disabled(!agentSeat)
            }
            if let role, model.addSeatProblem(member: member, pod: pod) == nil {
                let links = model.edges(forNew: role, member: member, pod: pod)
                field(
                    "Works with",
                    help: "From how the templates link the \(role.name) role. Review shows them in the spec."
                ) {
                    Text(
                        links.isEmpty
                            ? "No other seats yet: no template links this role to a role in the rig."
                            : links.map(\.plainWords).joined(separator: "; ") + "."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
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

    private var pods: [String] {
        var pods = model.draft?.pods ?? []
        if !pod.isEmpty, !pods.contains(pod) { pods.append(pod) }
        return pods
    }

    private var roleDefault: RoleDefault? {
        guard let role, let draft = model.draft else { return nil }
        return draft.roleDefault(RigDraft.Seat.added(pod: pod, member: member, role: role.folder, runtime: runtime))
    }

    /// A role fills in the seat's usual name and pod, and its own runtime.
    private func pick(_ picked: Role?) {
        role = picked
        guard let picked else { return }
        let suggestion = model.suggestion(for: picked)
        member = suggestion.member
        pod = suggestion.pod
        newPod = false
        if let draft = model.draft {
            let seat = RigDraft.Seat.added(pod: pod, member: member, role: picked.folder, runtime: runtime)
            let runtime = draft.roleDefault(seat).runtime
            setRuntime(Runtime.offered.contains(runtime) ? runtime : "claude-code")
        }
    }

    private func choosePod(_ choice: String) {
        if choice == Self.other {
            newPod = true
            pod = ""
        } else {
            newPod = false
            pod = choice
        }
    }

    private func setRuntime(_ new: String) {
        runtime = new
        let listed = model.choices(for: new)
        if let id = modelID, id != Self.other, !listed.models.contains(where: { $0.id == id }) { modelID = nil }
        if let level = effort, !listed.efforts(for: modelID).contains(level) { effort = nil }
    }

    private func add() {
        guard let role, problem == nil else { return }
        let chosen = modelID == Self.other ? ModelChoices.typed(typedModel) : modelID
        model.addSeat(
            role: role, member: member, pod: pod, runtime: runtime, model: agentSeat ? chosen : nil,
            effort: agentSeat ? effort : nil)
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
                Text(seat.member).fontWeight(.semibold)
                Text(seat.pod).font(.caption).foregroundStyle(.secondary)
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
                ForEach(runtimes, id: \.self) { Text(Runtime.choiceLabel($0)).tag($0) }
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
                let role = model.roleDefaults[seat.id]?.model(on: seat.runtime)
                Text(choices.roleDefault(model: role, runtime: seat.runtime)).tag(String?.none)
                ForEach(choices.models(including: seat.model)) { Text($0.label).tag(Optional($0.id)) }
                Divider()
                Text("Other…").tag(Optional(Self.other))
            }
            .labelsHidden()
            .disabled(!agentSeat)
            .popover(isPresented: $typing, arrowEdge: .bottom) { otherModel }
            Picker(
                "Effort for \(seat.id)",
                selection: Binding(get: { seat.effort }, set: { model.setEffort($0, for: seat.id) })
            ) {
                Text(agentSeat ? "\(Runtime.label(seat.runtime)) default" : "None").tag(String?.none)
                ForEach(levels(choices), id: \.self) { Text(ModelChoices.effortLabel($0)).tag(Optional($0)) }
            }
            .labelsHidden()
            .disabled(!agentSeat)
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

    /// Stub only on a seat that already uses it, outside DEBUG builds.
    private var runtimes: [String] {
        if seat.isTerminal { return [Runtime.terminal] }
        return Runtime.all.filter { Runtime.offered.contains($0) || $0 == seat.runtime }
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
                HStack(alignment: .top, spacing: 24) {
                    summary.frame(maxWidth: .infinity, alignment: .leading)
                    spec(height: 420).frame(width: 320)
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
                        ? "\(model.name) is in your library. Launch Rig starts it with these seats."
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
