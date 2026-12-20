import RigDomain
import RigModel
import SwiftUI

/// Every rig's decisions for the person in one list, the opened one beside it. Permission prompts and down seats stay in
/// the toolbar's Needs you list, which knows the selected rig's panes.
struct NeedsYouWindow: View {
    static let id = "needs-you"
    #if DEBUG
        static let opensAtLaunch = debugMode.hasPrefix("queue")
        private static var debugMode: String { ProcessInfo.processInfo.environment["OPENRIG_DEBUG_NEEDS_YOU"] ?? "" }
    #else
        static let opensAtLaunch = false
    #endif
    @Environment(AppStore.self) private var app
    @State private var selected: QItem.ID?

    var body: some View {
        let rows = app.humanQueue
        NavigationSplitView {
            // Redraws every 30 s so each row's age stays true.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                List(rows, selection: $selected) { item in
                    // The date is an input, so the list redraws each row as it ticks.
                    AskRow(item: item, me: app.me, now: context.date, stoppedRig: app.stoppedRig(of: item))
                }
            }
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView(
                        "Nothing needs you", systemImage: "checkmark.circle",
                        description: Text("Decisions from every rig show here."))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { TeachPrompts(asks: rows) }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
        } detail: {
            // A decided row leaves the list, and its detail with it.
            if let item = rows.first(where: { $0.id == selected }) {
                AskDetail(item: item).id(item.id)
            } else if !rows.isEmpty {
                ContentUnavailableView("Open a decision", systemImage: "tray")
            }
        }
        .navigationTitle(rows.isEmpty ? "Needs You" : "Needs You · \(rows.count)")
        .environment(app.actions)
        .environment(app.selection)
        .frame(minWidth: 720, minHeight: 420)
        #if DEBUG
            .onAppear {
                if Self.debugMode.hasPrefix("queue/") { selected = String(Self.debugMode.dropFirst("queue/".count)) }
            }
        #endif
    }
}

/// A row's TL;DR, then its rig, the seat that asked and how long ago.
private struct AskRow: View {
    let item: QItem
    let me: String
    let now: Date
    /// The rig waiting for the answer, when no seat of it runs: grey, and the subtitle says why.
    let stoppedRig: String?

    var body: some View {
        let asker = askedBy(item, me: me)
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(summary(item)).lineLimit(2)
                let line = Text(subtitle(asker: asker)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                // Two lines when one would cut the seat or the age.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        line
                        noOptionsMark
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        line
                        noOptionsMark
                    }
                }
            }
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(forYou(item, me: me) == .update || stoppedRig != nil ? Color.secondary : .attention)
        }
        .padding(.vertical, 2)
        // The icon alone tells the kinds apart; VoiceOver hears the kind first.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(kind): \(summary(item)), \(subtitle(asker: asker))" + (noOptions ? ", no options" : ""))
    }

    /// Nothing to click: it needs a typed reply. One option is still a choice, though not the format.
    @ViewBuilder private var noOptionsMark: some View {
        if noOptions {
            Text("No options")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .overlay(Capsule().strokeBorder(.tertiary))
                .help("Asked without options to pick from: answer in your own words with Reply…")
        }
    }

    private var noOptions: Bool {
        forYou(item, me: me) == .decision && item.humanQuestions.allSatisfy(\.options.isEmpty)
    }

    private var kind: String {
        switch forYou(item, me: me) {
        case .update?: "Update"
        case .decision?: "Decision"
        case nil: "Waiting on you"
        }
    }

    private var icon: String {
        switch forYou(item, me: me) {
        case .update?: "envelope"
        case .decision?: "person.fill.questionmark"
        case nil: "hand.raised"
        }
    }

    private func subtitle(asker: String) -> String {
        let seat = asker.split(separator: "@").first.map(String.init) ?? asker
        let rig = rigName(ofSession: asker) ?? ""
        var parts = [rig == stoppedRig ? "\(rig) (stopped)" : rig, seat].filter { !$0.isEmpty }
        // A parked question's `asker` is the person, not the seat that waits.
        if let stoppedRig, stoppedRig != rig { parts.append("\(stoppedRig) stopped") }
        if let asked = item.created ?? item.updated { parts.append(relative(asked, to: now)) }
        return parts.joined(separator: " · ")
    }
}

/// The row's TL;DR, or "No summary" when it's blank, as `askGaps` reads it.
private func summary(_ item: QItem) -> String {
    item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "No summary" : item.summary
}

/// "3 minutes ago".
private func relative(_ date: Date, to now: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.dateTimeStyle = .named
    return formatter.localizedString(for: date, relativeTo: now)
}

/// The opened row: its TL;DR, its context, and the same answer controls the inspector shows, against the asking
/// rig's own store so Tell and Reply… reach the seat.
private struct AskDetail: View {
    let item: QItem
    @Environment(AppStore.self) private var app
    @State private var store: RigStore?
    @State private var images: RowImages?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let asker = askedBy(item, me: app.me)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary(item))
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                    HStack {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(byline(asker: asker, now: context.date)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open the seat") { openSeat(asker) }
                            .help("Shows \(name(asker)) on Terminals in the main window")
                    }
                    .font(.callout)
                }
                RowBody(item: item, title: "Context")
                if let store {
                    answer.environment(store)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentMargins(16, for: .scrollContent)
        .environment(\.rowImages, images)
        .task(id: item.id) {
            guard let name = rigName(ofSession: asker), let fresh = app.rigStore(named: name) else { return }
            if fresh !== app.rig { await fresh.refresh() }
            store = fresh
            images = await fresh.images(for: item, launchFolder: nil)
            if let folder = await fresh.launchFolder(session: item.source) {
                images = await fresh.images(for: item, launchFolder: folder)
            }
        }
    }

    /// A row to the person gets the For You panel; a row held on them is resolved, as on the queue board.
    @ViewBuilder private var answer: some View {
        if let kind = forYou(item, me: app.me) {
            ForYouPanel(item: item, kind: kind, pills: true)
        } else {
            // The panel shows a row's images itself; any other row shows them here, as the inspector does.
            RowEvidence(item: item, title: "Images", showsLine: false)
            if workStatus(item, me: app.me).needsYou {
                ResolvePanel(item: item) {}
            } else {
                QItemActions(item: item)
            }
        }
    }

    /// The main window may be closed while this one stays open. Only one path brings it back: showMainWindow's
    /// fallback reopens the bundle, which with openWindow could make two.
    private func openSeat(_ session: String) {
        if app.mainWindow == nil { openWindow(id: OpenRigApp.mainWindow) } else { app.showMainWindow() }
        app.openSeat(session: session)
    }

    private func name(_ session: String) -> String {
        store?.displayName(session: session) ?? session.split(separator: "@").first.map(String.init) ?? session
    }

    private func byline(asker: String, now: Date) -> String {
        var parts = [rigName(ofSession: asker) ?? "", name(asker)].filter { !$0.isEmpty }
        if let asked = item.created ?? item.updated {
            parts.append("asked " + relative(asked, to: now))
        }
        return parts.joined(separator: " · ")
    }
}
