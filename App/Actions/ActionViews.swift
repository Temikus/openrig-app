import RigClient
import RigDomain
import RigModel
import SwiftUI

/// The outcome of the last command a control ran: spinner, a short success line, or the CLI's error.
struct ActionStatusLine: View {
    let key: String
    @Environment(ActionStore.self) private var actions

    var body: some View {
        switch actions.status[key] {
        case .running?:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Running…").foregroundStyle(.secondary)
            }
            .font(.caption)
        case .succeeded(let text)?:
            Label(text, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
        case .failed(let text)?:
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Color.attention)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case nil:
            EmptyView()
        }
    }
}

/// A control in an action panel. Each panel tags its controls in one `@FocusState`, and its CommitButton holds ⌘↩
/// only while one of them has keyboard focus. Without Full Keyboard Access only the text fields and the date field
/// can take focus.
enum PanelControl: Hashable {
    case seat, summary, detail, tell, priority, blocker, pick, wake, reason, target, text, date, commit
}

/// A commit button named for what it does ("Hand off to orch-lead"), disabled until the form is complete.
/// Hovering shows the exact `rig` command.
struct CommitButton: View {
    let title: String
    let action: RigAction?
    let key: String
    /// The panel's focus. SwiftUI fires the first enabled ⌘↩ button in view order, whatever has focus, so an
    /// unscoped ⌘↩ meant for another panel or a tile could press this one.
    let focus: FocusState<PanelControl?>.Binding
    var success = "Done"
    /// ⌘↩ presses the button. Off where a short slip could send something that can't be taken back.
    var shortcut = true
    /// Shown on hover above the command.
    var note: String?
    var after: () -> Void = {}
    @Environment(ActionStore.self) private var actions

    private var help: String {
        guard let action else { return note ?? "Fill in the required fields" }
        let lines = [shortcut ? "\(title) (⌘↩ while typing here)" : nil, note, action.displayCommand]
        return lines.compactMap(\.self).joined(separator: "\n")
    }

    var body: some View {
        Button(title) {
            guard let action else { return }
            Task {
                if await actions.perform(action, key: key, success: success) {
                    actions.clearDrafts(for: key)
                    after()
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(action == nil || actions.isRunning(key) || actions.offline)
        .focused(focus, equals: .commit)
        .keyboardShortcut(
            shortcut && focus.wrappedValue != nil ? KeyboardShortcut(.return, modifiers: .command) : nil
        )
        .help(help)
    }
}

/// An invisible button that holds ⌘↩. Put it in a focused control's background while the control's own ⌘↩ button
/// is disabled: SwiftUI skips a disabled button and passes the key to the next enabled ⌘↩ button in the window.
struct ReturnClaim: View {
    var action: () -> Void = { NSSound.beep() }

    var body: some View {
        Button("", action: action)
            .keyboardShortcut(.return, modifiers: .command)
            .focusable(false)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Keeps `text` in `ActionStore.drafts` under "<key>|<field>": restored when the view comes back, so closing a
    /// popover, panel or tile doesn't throw away what was typed.
    func keepsDraft(_ text: Binding<String>, _ key: String, _ field: String) -> some View {
        modifier(KeepsDraft(text: text, key: "\(key)|\(field)"))
    }
}

private struct KeepsDraft: ViewModifier {
    @Binding var text: String
    let key: String
    @Environment(ActionStore.self) private var actions

    func body(content: Content) -> some View {
        content
            .onAppear { if text.isEmpty, let draft = actions.drafts[key] { text = draft } }
            .onChange(of: text) { actions.drafts[key] = text.isEmpty ? nil : text }
    }
}

// MARK: - Message composer (rig send)

struct MessageComposer: View {
    let seat: Seat
    /// Terminal tiles: a bordered field with the send button inside it and no caption. The inspector keeps
    /// the standard field.
    var inline = false
    /// Put the cursor in the field on appear: only when the user just asked for it (opened a tile's footer),
    /// never because a tile gained focus.
    var autofocus = false
    /// The control's action key. A reply from a row's panel passes one under that row, so ActionStore can refuse
    /// it on a made-up row; elsewhere it is the seat's own.
    var key: String?
    var onSent: () -> Void = {}
    @Environment(ActionStore.self) private var actions
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    private var actionKey: String { key ?? "send:\(seat.id)" }
    /// No session to type into; `rig send` would fail.
    private var isDown: Bool { SeatPhase(seat).isDown }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if inline {
                HStack(alignment: .bottom, spacing: 6) {
                    field.textFieldStyle(.plain).lineLimit(1...3)
                    sendButton.font(.title3)
                }
                .padding(.leading, 10)
                .padding(.trailing, 5)
                .padding(.vertical, 5)
                .background(.background, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                .onAppear { if autofocus { fieldFocused = true } }
                ActionStatusLine(key: actionKey)
            } else {
                HStack(alignment: .bottom, spacing: 8) {
                    field.textFieldStyle(.roundedBorder).lineLimit(1...5)
                    sendButton.font(.title2)
                }
                HStack {
                    Text("rig send · ⌘↩").font(.caption.monospaced()).foregroundStyle(.secondary)
                    Spacer()
                    ActionStatusLine(key: actionKey)
                }
            }
        }
    }

    private var field: some View {
        TextField(
            isDown ? "\(seat.displayName) isn't running" : "Message \(seat.displayName)…", text: $text, axis: .vertical
        )
        .focused($fieldFocused)
        .disabled(isDown)
        .keepsDraft($text, actionKey, "text")
    }

    private var sendButton: some View {
        Button("Send", systemImage: "arrow.up.circle.fill", action: send)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            // Only while typing here. SwiftUI fires the first enabled ⌘↩ button in view order, whatever has focus,
            // so a tile's kept draft would otherwise go out on ⌘↩ pressed in another tile or the inspector.
            .keyboardShortcut(fieldFocused ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .disabled(cannotSend)
            .help(action.map(\.displayCommand) ?? "")
            // An empty field's ⌘↩ beeps instead of reaching Resolve or Approve elsewhere (#55).
            .background { if fieldFocused && cannotSend { ReturnClaim() } }
    }

    private var cannotSend: Bool { isEmpty || seat.sessionName == nil || isDown }

    private var action: RigAction? {
        seat.sessionName.map { RigAction.send(session: $0, text: text) }
    }

    private func send() {
        guard let action else { return }
        Task {
            if await actions.perform(action, key: actionKey, success: "Sent") {
                text = ""
                onSent()
            }
        }
    }
}

// MARK: - Queue task (rig queue create)

struct QueueTaskForm: View {
    let rig: RigStore
    var preselected: String?
    var done: () -> Void
    @State private var destination: String?
    @State private var summary = ""
    @State private var detail = ""
    @State private var priority = Priority.routine
    @FocusState private var focus: PanelControl?

    private var key: String { "create:\(rig.rigName)" }

    var body: some View {
        Form {
            Picker("For", selection: $destination) {
                Text("Choose a seat").tag(String?.none)
                ForEach(rig.graph?.seats ?? []) { seat in
                    if let session = seat.sessionName { Text(seat.displayName).tag(String?.some(session)) }
                }
            }
            .focused($focus, equals: .seat)
            TextField("Summary", text: $summary, prompt: Text("One line the owner and the board will show"))
                .focused($focus, equals: .summary)
                .keepsDraft($summary, key, "summary")
            TextField("Details", text: $detail, prompt: Text("Optional; the summary is used if empty"), axis: .vertical)
                .lineLimit(3...8)
                .focused($focus, equals: .detail)
                .keepsDraft($detail, key, "detail")
            Picker("Priority", selection: $priority) {
                ForEach(Priority.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: .priority)
            HStack {
                ActionStatusLine(key: key)
                Spacer()
                // Held open a second on success: closing at once took the "Queued" line with it.
                CommitButton(
                    title: "Queue for \(destination.map(rig.displayName(session:)) ?? "…")", action: action, key: key,
                    focus: $focus, success: "Queued",
                    after: {
                        Task {
                            try? await Task.sleep(for: .seconds(1))
                            done()
                        }
                    })
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .onAppear { destination = destination ?? preselected }
    }

    private var action: RigAction? {
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let destination, !s.isEmpty else { return nil }
        return .create(destination: destination, summary: s, body: detail, priority: priority)
    }
}

// MARK: - Qitem actions, rendered in place under the action row

enum ActionPanel: String, Identifiable {
    case resolve = "Resolve"
    case handOff = "Hand off", block = "Block on", close = "Close", nudge = "Nudge", note = "Note"
    case deadline = "New deadline"
    var id: Self { self }

    /// The panel's ActionStore key prefix, as each panel builds it ("handoff:<id>").
    var keyPrefix: String {
        switch self {
        case .resolve: "resolve"
        case .handOff: "handoff"
        case .block: "block"
        case .close: "close"
        case .nudge: "nudge"
        case .note: "note"
        case .deadline: "deadline"
        }
    }
}

struct QItemActions: View {
    let item: QItem
    @Environment(RigStore.self) private var rig
    @State private var panel: ActionPanel?
    /// The panel that last closed on success: its result line shows here, since the panel took its own with it.
    @State private var finished: ActionPanel?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isForYou {
                // The answer panel above is the main action; these stay reachable without competing with it.
                Menu("More") {
                    ForEach(panels) { p in Button(p.rawValue) { panel = p } }
                }
                .menuStyle(.button)
                .controlSize(.small)
                .fixedSize()
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(panels) { p in
                        Button(p.rawValue) { panel = panel == p ? nil : p }
                            .buttonStyle(.bordered)
                            .tint(panel == p ? .accentColor : nil)
                            .controlSize(.small)
                            .fixedSize()
                    }
                }
            }
            if let panel {
                Group {
                    switch panel {
                    case .resolve: ResolvePanel(item: item) { close(panel) }
                    case .handOff: HandOffPanel(item: item) { close(panel) }
                    case .block: BlockPanel(item: item) { close(panel) }
                    case .close: ClosePanel(item: item) { close(panel) }
                    case .nudge: NudgePanel(item: item) { close(panel) }
                    case .note: NotePanel(item: item) { close(panel) }
                    case .deadline: DeadlinePanel(item: item) { close(panel) }
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
            } else if let finished {
                ActionStatusLine(key: "\(finished.keyPrefix):\(item.id)")
            }
        }
        .onChange(of: item.id) {
            panel = nil
            finished = nil
        }
        .onChange(of: panel) { if panel != nil { finished = nil } }
    }

    private func close(_ done: ActionPanel) {
        finished = done
        panel = nil
    }

    private var isForYou: Bool { forYou(item, me: rig.me) != nil || waitsOnAsker(item, me: rig.me) }

    private var panels: [ActionPanel] {
        var list: [ActionPanel] = [.handOff, .block, .close, .nudge, .note]
        // A row addressed to the person: nudging would message themselves, and Close would skip telling the asker.
        if isForYou { list.removeAll { $0 == .nudge || $0 == .close } }
        if workStatus(item, me: rig.me).needsYou { list.insert(.resolve, at: 0) }
        if isOverdue(item, now: .now) { list.append(.deadline) }
        return list
    }
}

/// Shown when the owner is mid-turn: what the action does to them right now.
struct MidTurnWarning: View {
    let item: QItem
    let text: String
    @Environment(RigStore.self) private var rig

    var body: some View {
        if let owner = rig.seat(session: item.destination), SeatPhase(owner) == .working {
            Label("\(owner.displayName) is mid-turn. \(text)", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

struct HandOffPanel: View {
    let item: QItem
    let done: () -> Void
    @Environment(RigStore.self) private var rig
    @Environment(ActionStore.self) private var actions
    @State private var target: String?
    @State private var summary = ""
    @State private var detail = ""
    @State private var alsoTell = ""
    @FocusState private var focus: PanelControl?

    private var key: String { "handoff:\(item.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("To", selection: $target) {
                Text("Choose a seat").tag(String?.none)
                ForEach(candidates, id: \.session) { c in
                    Text(c.allowed ? c.name : "\(c.name) (no delegates_to edge)")
                        .tag(String?.some(c.session))
                        .selectionDisabled(!c.allowed)
                }
            }
            .focused($focus, equals: .seat)
            TextField("Summary for the new owner", text: $summary).focused($focus, equals: .summary)
                .keepsDraft($summary, key, "summary")
            TextField("Details (optional)", text: $detail, axis: .vertical).lineLimit(2...6)
                .focused($focus, equals: .detail)
                .keepsDraft($detail, key, "detail")
            TextField("Also tell them (optional rig send)", text: $alsoTell).focused($focus, equals: .tell)
                .keepsDraft($alsoTell, key, "tell")
            MidTurnWarning(item: item, text: "Their row closes now; they see the handoff after this turn.")
            HStack {
                ActionStatusLine(key: key)
                Spacer()
                CommitButton(
                    title: "Hand off to \(target.map(rig.displayName(session:)) ?? "…")", action: action, key: key,
                    focus: $focus, success: "Handed off"
                ) {
                    let message = alsoTell.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let target, !message.isEmpty {
                        Task {
                            await actions.perform(
                                .send(session: target, text: message), key: key, success: "Handed off and told")
                        }
                    }
                    done()
                }
            }
        }
        .onAppear { if summary.isEmpty { summary = item.summary } }
    }

    /// Every seat but the owner. Only seats the owner `delegates_to` in the spec can take a handoff.
    private var candidates: [(session: String, name: String, allowed: Bool)] {
        guard let graph = rig.graph else { return [] }
        let owner = rig.seat(session: item.destination)?.id
        let allowed = Set(graph.edges.filter { $0.source == owner && $0.kind == .delegatesTo }.map(\.target))
        return graph.seats.compactMap { seat in
            guard let session = seat.sessionName, session != item.destination else { return nil }
            return (session, seat.displayName, allowed.contains(seat.id))
        }
    }

    private var action: RigAction? {
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target, !s.isEmpty else { return nil }
        let d = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return .handoff(id: item.id, to: target, summary: s, body: d.isEmpty ? nil : d)
    }
}

struct BlockPanel: View {
    let item: QItem
    let done: () -> Void
    @Environment(RigStore.self) private var rig
    @State private var blocker = ""
    @State private var wakeAfter = "1h"
    @State private var summary = ""
    @FocusState private var focus: PanelControl?

    private var key: String { "block:\(item.id)" }
    private var onPerson: Bool { !blocker.isEmpty && !blocker.hasPrefix("qitem-") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(
                    "Blocked on", text: $blocker, prompt: Text("qitem id, or external:… for a person or outside event")
                )
                .focused($focus, equals: .blocker)
                Menu("Pick") {
                    ForEach(rig.items.filter { workStatus($0).isActive && $0.id != item.id }.prefix(20)) { other in
                        Button("\(shortQItemID(other.id)) · \(other.summary)") { blocker = other.id }
                    }
                }
                .fixedSize()
                .focused($focus, equals: .pick)
            }
            Picker("Wake after", selection: $wakeAfter) {
                ForEach(["15m", "1h", "4h", "1d"], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)
            .focused($focus, equals: .wake)
            if onPerson {
                TextField("What decision is owed (required)", text: $summary).focused($focus, equals: .summary)
                    .keepsDraft($summary, key, "summary")
            }
            MidTurnWarning(item: item, text: "Their row parks now; they see it after this turn.")
            HStack {
                ActionStatusLine(key: key)
                Spacer()
                CommitButton(
                    title:
                        "Block on \(blocker.hasPrefix("qitem-") ? shortQItemID(blocker) : (blocker.isEmpty ? "…" : blocker))",
                    action: action, key: key, focus: $focus, success: "Blocked", after: done)
            }
        }
    }

    private var action: RigAction? {
        let b = blocker.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty, !onPerson || !s.isEmpty else { return nil }
        return .block(id: item.id, on: b, wakeAfter: wakeAfter, note: s.isEmpty ? nil : s)
    }
}

struct ClosePanel: View {
    let item: QItem
    let done: () -> Void
    @Environment(RigStore.self) private var rig
    @State private var reason = CloseReason.noFollowOn
    @State private var target = ""
    @State private var resolution = ""
    /// Without Full Keyboard Access the radio group and pickers can't take focus, so ⌘↩ needs the cursor in
    /// Resolution. Close is enabled with nothing typed: ⌘↩ from anywhere else would close the row.
    @FocusState private var focus: PanelControl?

    private var key: String { "close:\(item.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Reason", selection: $reason) {
                ForEach(CloseReason.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.radioGroup)
            .focused($focus, equals: .reason)
            if reason == .superseded {
                Picker("Replaced by", selection: $target) {
                    Text("Choose a qitem").tag("")
                    ForEach(rig.items.filter { workStatus($0).isActive && $0.id != item.id }.prefix(30)) { other in
                        Text("\(shortQItemID(other.id)) · \(other.summary)").tag(other.id)
                    }
                }
                .focused($focus, equals: .target)
            } else if reason == .escalation {
                Picker("Escalated to", selection: $target) {
                    Text("Choose a seat").tag("")
                    ForEach(rig.graph?.seats ?? []) { seat in
                        if let s = seat.sessionName { Text(seat.displayName).tag(s) }
                    }
                }
                .focused($focus, equals: .target)
            }
            TextField("Resolution (shown on the row)", text: $resolution).focused($focus, equals: .text)
                .keepsDraft($resolution, key, "resolution")
            HStack {
                ActionStatusLine(key: key)
                Spacer()
                CommitButton(
                    title: "Close \(shortQItemID(item.id))", action: action, key: key, focus: $focus,
                    success: "Closed", after: done)
            }
        }
        .onChange(of: reason) { target = "" }
    }

    private var action: RigAction? {
        if reason.needsTarget && target.isEmpty { return nil }
        let r = resolution.trimmingCharacters(in: .whitespacesAndNewlines)
        return .close(
            id: item.id, reason: reason, target: reason.needsTarget ? target : nil, resolution: r.isEmpty ? nil : r)
    }
}

struct NudgePanel: View {
    let item: QItem
    let done: () -> Void
    @Environment(RigStore.self) private var rig
    @State private var text = ""
    @FocusState private var focus: PanelControl?

    private var key: String { "nudge:\(item.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Message", text: $text, axis: .vertical).lineLimit(2...5).focused($focus, equals: .text)
                .keepsDraft($text, key, "text")
            HStack {
                ActionStatusLine(key: key)
                Spacer()
                CommitButton(
                    title: "Nudge \(rig.displayName(session: item.destination))",
                    action: text.isEmpty ? nil : .send(session: item.destination, text: text), key: key,
                    focus: $focus, success: "Nudged",
                    after: done)
            }
        }
        .onAppear {
            if text.isEmpty { text = "Checking in on \(item.id) (\(item.summary)). Where is it at?" }
        }
    }
}

/// Answers a row parked on a person or a typed gate (`external:`, `auth:`…): records the decision,
/// moves the row back to in progress and nudges its owner.
struct ResolvePanel: View {
    let item: QItem
    let done: () -> Void
    @State private var decision = ""
    /// ⌘↩ was refused. The caption waits for this, so it doesn't flash while typing.
    @State private var refusedShortcut = false
    @State private var selection: TextSelection?
    @FocusState private var focus: PanelControl?

    private var key: String { "resolve:\(item.id)" }
    private var typed: ResolveDecision { ResolveDecision(decision) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let on = item.blockedOn {
                Text("Blocked on \(on)").font(.caption).foregroundStyle(.secondary)
            }
            quickDecisions
            TextField("Your decision", text: $decision, selection: $selection, axis: .vertical).lineLimit(2...5)
                .focused($focus, equals: .text)
                .keepsDraft($decision, key, "decision")
            if refusedShortcut, let hint = typed.shortcutHint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                ActionStatusLine(key: key)
                Spacer()
                CommitButton(
                    title: "Resolve and Unblock",
                    action: typed.isBlank ? nil : .resolve(id: item.id, decision: typed.text),
                    key: key, focus: $focus, success: "Resolved", shortcut: typed.allowsShortcut,
                    note: typed.shortcutHint, after: done)
            }
        }
        .background { if focus != nil && !typed.allowsShortcut { refusedShortcutClaim } }
        // A hint for blank stays wrong once a letter is typed: wait for the next ⌘↩.
        .onChange(of: typed.shortcutHint) { refusedShortcut = false }
    }

    /// Fill the field and put the cursor at its end, so ⌘↩ or a click sends it and typing adds to it. A tap never
    /// resolves: one stray click must not unpark the row (#54). They hold no ⌘↩ of their own.
    private var quickDecisions: some View {
        HStack(spacing: 6) {
            ForEach(ResolveDecision.Quick.allCases, id: \.self) { quick in
                Button(quick.rawValue) {
                    decision = ResolveDecision.draft(decision, picking: quick)
                    focus = .text
                    selection = TextSelection(insertionPoint: decision.endIndex)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Fills in “\(quick.text)” Nothing is sent until you resolve.")
            }
        }
    }

    /// Holds ⌘↩ while the panel has focus and the decision can't take it: a press beeps and explains instead of
    /// letting the key fall through to another button.
    private var refusedShortcutClaim: some View {
        ReturnClaim {
            NSSound.beep()
            refusedShortcut = true
            // The caption appearing isn't announced on its own.
            if let hint = typed.shortcutHint { AccessibilityNotification.Announcement(hint).post() }
        }
    }
}

struct NotePanel: View {
    let item: QItem
    let done: () -> Void
    @State private var text = ""
    @FocusState private var focus: PanelControl?

    private var key: String { "note:\(item.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Note for the audit log", text: $text, axis: .vertical).lineLimit(2...5)
                .focused($focus, equals: .text)
                .keepsDraft($text, key, "text")
            HStack {
                ActionStatusLine(key: key)
                Spacer()
                CommitButton(
                    title: "Add note", action: text.isEmpty ? nil : .note(id: item.id, text: text), key: key,
                    focus: $focus, success: "Noted", after: done)
            }
        }
    }
}

struct DeadlinePanel: View {
    let item: QItem
    let done: () -> Void
    @State private var at = Date.now.addingTimeInterval(3600)
    @FocusState private var focus: PanelControl?

    private var key: String { "deadline:\(item.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DatePicker("Close by", selection: $at, in: Date.now...).focused($focus, equals: .date)
            HStack {
                ActionStatusLine(key: key)
                Spacer()
                CommitButton(
                    title: "Set new deadline", action: .newDeadline(id: item.id, at: at), key: key,
                    focus: $focus, success: "Deadline moved",
                    after: done)
            }
        }
    }
}

/// Lays children out left to right, wrapping to a new row when the width runs out.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty && rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
