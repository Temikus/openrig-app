import RigDomain
import RigModel
import SwiftUI

/// The rig's queue as a board: Pending, In progress, Blocked, Done (Closed and Handed off).
struct QueueBoardView: View {
    @Environment(RigStore.self) private var rig
    @Environment(SelectionStore.self) private var selection
    @Environment(AppStore.self) private var app
    @State private var filter = BoardFilter(scope: Self.initialScope)

    /// Active, or OPENRIG_DEBUG_SCOPE=today in debug builds for screenshots of closed work.
    private static var initialScope: BoardFilter.Scope {
        #if DEBUG
            if ProcessInfo.processInfo.environment["OPENRIG_DEBUG_SCOPE"] == "today" { return .today }
        #endif
        return .active
    }
    /// The board's width; four columns share it.
    @State private var visibleWidth: CGFloat = 1000
    @FocusState private var searching: Bool
    /// The board takes arrow keys: ↑↓ within a column, ←→ across, moving the selection.
    @FocusState private var boardFocused: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let columns = board(rig.items, filter: filter, now: now)
            let cardIDs = [columns.pending, columns.inProgress, columns.blocked, columns.closed + columns.handedOff]
                .map { $0.map(\.id) }
            VStack(alignment: .leading, spacing: 0) {
                // Scrolls rather than squeezes: fixed-size controls here would otherwise set the detail
                // column's minimum width, which the split view can't satisfy beside the inspector.
                // The search stays in view at the trailing edge; when narrow, only the filters scroll under it. An
                // overlay, so its width never feeds the detail column's size, which would squeeze the sidebar.
                ScrollView(.horizontal) { filterRow(now: now) }
                    .scrollIndicators(.never)
                    .scrollBounceBehavior(.basedOnSize)
                    // Fades out at the trailing edge, the cue that more filters scroll in from under the search.
                    .mask {
                        HStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 24)
                        }
                    }
                    .padding(.trailing, BoardSearchField.width + 28)
                    .overlay(alignment: .bottomTrailing) {
                        // Return picks the first match and hands the arrow keys to the board.
                        BoardSearchField(text: $filter.search, focused: $searching) {
                            guard let first = boardMove(cardIDs, from: nil, .down) else { return }
                            selection.select(qitem: first)
                            boardFocused = true
                        }
                        .padding(.trailing, 16)
                    }
                    // No preferred width of its own: the split view sizes the detail column toward its content's ideal
                    // width when the window resizes, and a wide filter row would squeeze the sidebar for it.
                    .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity)
                // Below 720 pt the strip folds into the toolbar's Needs-you popover.
                let needsYou = rig.needsYou
                if !needsYou.isEmpty && visibleWidth >= 720 {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(needsYou) { NeedsYouRow(entry: $0).frame(width: 380) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                    }
                    .scrollIndicators(.never)
                }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        BoardColumn(title: "Pending", items: columns.pending, now: now, emptyHint: noMatches)
                        BoardColumn(title: "In progress", items: columns.inProgress, now: now, emptyHint: noMatches)
                        BoardColumn(title: "Blocked", items: columns.blocked, now: now, emptyHint: noMatches)
                        BoardColumn(
                            title: "Done", items: columns.closed, now: now,
                            secondTitle: "Handed off", secondItems: columns.handedOff,
                            emptyHint: noMatches ?? (filter.scope == .active ? "Closed work is under Today." : nil),
                            emptyAction: noMatches == nil && filter.scope == .active
                                ? ("Show Today", { filter.scope = .today }) : nil,
                            notice: filter.scope == .today ? closedNotice : nil)
                    }
                    .padding(16)
                }
                .focusable()
                .focused($boardFocused)
                // The selected card's ring shows where the keys are; a ring round the whole board would add nothing.
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    let move: BoardDirection =
                        switch direction {
                        case .up: .up
                        case .down: .down
                        case .left: .left
                        default: .right
                        }
                    if let next = boardMove(cardIDs, from: selection.qitemID, move) { selection.select(qitem: next) }
                }
                // The split view already places this beside the sidebar and inspector. Its safe-area insets
                // still report both, so subtracting them would count them twice.
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    visibleWidth = $0
                }
                // Below 220 pt a column, the board scrolls sideways instead of squeezing.
                .environment(\.boardColumnWidth, max(220, (visibleWidth - 32 - 3 * 14) / 4 - 20))
            }
        }
        // Closed rows are read only while Today shows. A new rig store, or leaving Today, ends this task.
        .task(id: ClosedRowsHold(rig: ObjectIdentifier(rig), today: filter.scope == .today)) {
            guard filter.scope == .today else { return }
            await rig.holdClosedRows()
        }
        // In the filter row, beside the other filters: a toolbar search lands over the inspector, away from the board.
        // ⌘F is the View menu's Search Queue, which switches here first.
        .onChange(of: app.wantsSearch, initial: true) { _, wants in
            guard wants else { return }
            app.wantsSearch = false
            // After this update, so a board that has only just appeared can take focus.
            Task { @MainActor in searching = true }
        }
    }

    /// The Done column's line while today's closed rows load, when the read failed, or when it was cut short.
    private var closedNotice: BoardColumn.Notice? {
        switch rig.closedRows {
        case .loading: BoardColumn.Notice(text: "Loading closed work…", hidesCount: true)
        case .failed(let reason):
            BoardColumn.Notice(
                text: "Couldn’t load closed work.", help: reason,
                action: ("Retry", { rig.loadClosedRows() }), hidesCount: true)
        case .loaded(cut: true): BoardColumn.Notice(text: "Some work closed earlier today isn’t shown.")
        case .off, .loaded: nil
        }
    }

    private struct ClosedRowsHold: Equatable {
        var rig: ObjectIdentifier
        var today: Bool
    }

    /// While a search is active, an empty column says so, rather than looking like an empty queue.
    private var noMatches: String? {
        let query = filter.search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? nil : "No matches for “\(query)”."
    }

    private func filterRow(now: Date) -> some View {
        HStack(spacing: 12) {
            Picker("Scope", selection: $filter.scope) {
                ForEach(BoardFilter.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Picker("Seat", selection: $filter.seat) {
                Text("All seats").tag(String?.none)
                ForEach(rig.graph?.seats ?? []) { seat in
                    if let session = seat.sessionName {
                        Text(seat.displayName).tag(String?.some(session))
                    }
                }
            }
            .fixedSize()

            Toggle("Overdue only", isOn: $filter.overdueOnly)
                .toggleStyle(.checkbox)

            Spacer()
            let overdue = rig.items.filter { isOverdue($0, now: now) }.count
            if overdue > 0 {
                Label("\(overdue) overdue", systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(.orange)
                    .font(.callout)
            }
        }
        .padding(.leading, 16)
        .padding(.top, 12)
    }
}

/// The board's search, in its filter row. ⌘F focuses it.
struct BoardSearchField: View {
    static let width: CGFloat = 200
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search queue", text: $text)
                .textFieldStyle(.plain)
                .focused(focused)
                .onSubmit(onSubmit)
                // Escape clears; on an empty field it leaves it, as macOS search fields do.
                .onExitCommand {
                    if text.isEmpty { focused.wrappedValue = false } else { text = "" }
                }
            if !text.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            } else {
                Text("⌘F").font(.caption.monospaced()).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(width: Self.width)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(focused.wrappedValue ? Color.accentColor : .clear, lineWidth: 2)
        }
        .help("Search this rig's queue (⌘F)")
    }
}

struct BoardColumn: View {
    @Environment(\.boardColumnWidth) private var width
    @Environment(SelectionStore.self) private var selection
    let title: String
    let items: [QItem]
    let now: Date
    var secondTitle: String?
    var secondItems: [QItem] = []
    var emptyHint: String?
    /// A next step under the hint, e.g. "Show Today" on an empty Done column.
    var emptyAction: (title: String, perform: () -> Void)?
    /// A line about the column's rows themselves (loading, failed, cut short). It replaces the empty hint.
    var notice: Notice?

    struct Notice {
        var text: String
        var help: String?
        var action: (title: String, perform: () -> Void)?
        /// The rows are loading or failed to load, so a count would be wrong.
        var hidesCount = false
    }

    /// Nil while the notice says the rows aren't known.
    private func count(_ rows: [QItem]) -> Int? { notice?.hidesCount == true ? nil : rows.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header(title, count(items))
            if let notice {
                VStack(alignment: .leading, spacing: 4) {
                    Text(notice.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .help(notice.help ?? "")
                    if let action = notice.action {
                        Button(action.title, action: action.perform).buttonStyle(.link)
                    }
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(items) { QItemCard(item: $0, now: now) }
                        if let secondTitle, !secondItems.isEmpty {
                            header(secondTitle, count(secondItems)).padding(.top, 8)
                            ForEach(secondItems) { QItemCard(item: $0, now: now) }
                        }
                        if items.isEmpty && secondItems.isEmpty && notice == nil {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(emptyHint ?? "Nothing here.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                if let emptyAction {
                                    Button(emptyAction.title, action: emptyAction.perform).buttonStyle(.link)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
                .scrollIndicators(.never)
                // Arrow keys can move the selection past the column's visible end.
                .onChange(of: selection.qitemID) { _, id in
                    if let id, (items + secondItems).contains(where: { $0.id == id }) {
                        withAnimation { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))
        // Column by column for VoiceOver, not across the board's rows.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(count(items).map { "\(title), \($0)" } ?? title)
    }

    private func header(_ title: String, _ count: Int?) -> some View {
        HStack {
            Text(title).font(.headline)
            if let count {
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

struct QItemCard: View {
    let item: QItem
    let now: Date
    @Environment(RigStore.self) private var rig
    @Environment(SelectionStore.self) private var selection
    @Environment(AppStore.self) private var app
    @Environment(\.appearsActive) private var appearsActive

    private var status: WorkStatus { workStatus(item, me: rig.me) }
    private var forYou: ForYou? { RigDomain.forYou(item, me: rig.me) }
    private var isSelected: Bool { selection.qitemID == item.id }
    private var needsYou: Bool { status.needsYou || forYou == .decision }
    private var rigStopped: Bool { app.stoppedRig(of: item) != nil }
    private var border: Color {
        // Grey in an inactive window, as list selection is.
        if isSelected { return appearsActive ? .accentColor : .secondary }
        // A stopped rig's card gets the ordinary border: grey would read as selected in an inactive window.
        return needsYou && !rigStopped ? .attention : Color(nsColor: .separatorColor)
    }

    var body: some View {
        Button {
            selection.select(qitem: item.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(shortQItemID(item.id)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    // A finished row's outcome sits by the id: a narrow or scrolled Done column cuts off the trailing edge.
                    if let ended = RigDomain.outcome(item) {
                        StatusTag(status: status, outcome: ended)
                        Spacer()
                    } else {
                        Spacer()
                        StatusTag(
                            status: status, overdue: isOverdue(item, now: now), forYou: forYou, rigStopped: rigStopped)
                    }
                }
                Text(item.summary.isEmpty ? "No summary" : item.summary)
                    .font(.callout.weight(.medium))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    if !status.isActive, let updated = item.updated {
                        Text(closedAt(updated))
                        Text("·")
                    }
                    Text(rig.displayName(session: item.source))
                    Image(systemName: "arrow.right").imageScale(.small)
                    Text(rig.displayName(session: item.destination))
                    Spacer()
                    if let closeBy = item.closeBy, status.isActive {
                        Text("close by \(closeBy, style: .time)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                blockerLine
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: 9))
            // One ring: selection replaces the red needs-you border instead of circling it.
            .overlay {
                RoundedRectangle(cornerRadius: 9).strokeBorder(border, lineWidth: isSelected ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .help(needsYou && rigStopped ? "\(item.id)\nIts rig is stopped." : item.id)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var blockerLine: some View {
        switch status {
        case .blocked(on: .outside(let ref)):
            Label(
                Human.isYou(ref, me: rig.me) ? "on you" : "on you · \(ref)",
                systemImage: "person.fill.questionmark"
            )
            .font(.caption)
            .foregroundStyle(rigStopped ? Color.secondary : .attention)
            .lineLimit(1)
        case .blocked(on: .qitem(let id)):
            Button("on \(shortQItemID(id))", systemImage: "link") { selection.select(qitem: id) }
                .buttonStyle(.link)
                .font(.caption)
                // Nested in the card's own button: a target of at least 24 pt, so a near miss doesn't pick the card.
                .frame(minHeight: 24)
                .contentShape(Rectangle())
        case .blocked(on: .seat(let session)):
            Label("on \(rig.displayName(session: session))", systemImage: "person.2")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .handedOff(let to):
            let next = rig.chains.chain(for: item.id)
            let successor = next.links.indices.contains(next.focusIndex + 1) ? next.links[next.focusIndex + 1].id : nil
            if let successor {
                Button("→ \(to.map(rig.displayName(session:)) ?? "next") · \(shortQItemID(successor))") {
                    selection.select(qitem: successor)
                }
                .buttonStyle(.link)
                .font(.caption)
            } else if let to {
                Text("→ \(rig.displayName(session: to))").font(.caption).foregroundStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }
}

/// When a row finished: the time today, the date and time before that.
func closedAt(_ date: Date) -> String {
    Calendar.current.isDateInToday(date)
        ? date.formatted(date: .omitted, time: .shortened)
        : date.formatted(date: .abbreviated, time: .shortened)
}

extension AppStore {
    var selectedRigStopped: Bool { selectedRig.map(isStopped) ?? false }

    /// "Needs you" for a seat of the selected rig: grey while the rig is stopped, as no seat can act on an answer.
    /// Say "rig stopped" in words too. For one row use `stoppedRig(of:)`: another rig's seat may be the one waiting.
    var needsYouColor: Color { selectedRigStopped ? .secondary : .attention }
}

/// State as a word with a colour. Green is work in flight; coral needs you, or grey while the rig is stopped.
struct StatusTag: View {
    let status: WorkStatus
    var overdue = false
    /// Set for a live row addressed to the person, which reads as theirs rather than as pending work.
    var forYou: ForYou?
    /// A finished row's outcome, from the row (its resolution tells an approval from a plain close).
    var outcome: Outcome?
    /// The rig of the seat waiting on the person has no seat running (`AppStore.stoppedRig(of:)`).
    var rigStopped = false

    var body: some View {
        HStack(spacing: 6) {
            if overdue {
                Text("overdue").foregroundStyle(.orange)
            }
            if let ended {
                // A finished row's outcome in one word, as a tinted capsule so it reads apart from live states.
                Text(ended.label)
                    .foregroundStyle(endedColor(ended))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(endedColor(ended).opacity(0.14), in: .capsule)
            } else {
                Text(needsYou && rigStopped ? "Rig stopped" : label).foregroundStyle(color)
                    .accessibilityLabel(needsYou && rigStopped ? "\(label), rig stopped" : label)
            }
        }
        .font(.caption.weight(.semibold))
    }

    private var ended: Outcome? { outcome }
    /// As `label` and `color` read it: `forYou` wins over the status.
    private var needsYou: Bool { forYou.map { $0 == .decision } ?? status.needsYou }

    private func endedColor(_ o: Outcome) -> Color {
        switch o {
        case .approved: .approved
        case .denied, .failed: .attention
        default: .secondary
        }
    }

    private var label: String {
        switch forYou {
        case .decision?: return "Asks you"
        case .update?: return "FYI"
        case nil: break
        }
        return switch status {
        case .pending: "Pending"
        case .inProgress: "In progress"
        case .blocked(on: .outside): "Needs you"
        // One word for the state, as the column and the inspector say.
        case .blocked(on: .qitem), .blocked(on: .seat): "Blocked"
        case .closed(let reason): reason.map { "Closed · \($0)" } ?? "Closed"
        case .handedOff: "Handed off"
        case .unknown(let raw): raw
        }
    }

    private var color: Color {
        if needsYou { return rigStopped ? .secondary : .attention }
        if forYou != nil { return .secondary }
        return switch status {
        case .inProgress: .approved
        case .closed, .handedOff: .secondary
        default: .primary
        }
    }
}

extension EnvironmentValues {
    @Entry var boardColumnWidth: CGFloat = 280
}
