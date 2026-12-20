import RigClient
import RigDomain
import RigModel
import SwiftUI
import os

struct ContentView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.appearsActive) private var appearsActive
    /// What the person asked for; `showsInspector` is that, held back while the detail has no room for it.
    @State private var wantsInspector = true
    @State private var showsInspector = false
    /// Unknown until the first layout, when a restored window may be too narrow for the inspector.
    /// Hazard: not observed. As @State it re-ran `body` and rebuilt the toolbar on every point of a column
    /// animation, and the split view never settled (100% CPU after a sidebar toggle or a window resize).
    @State private var measured = Measured()
    private var detailWidth: CGFloat? { measured.detailWidth }
    @State private var showsQueueTask = false
    @State private var showsStopConfirmation = false
    /// An archive or delete waiting on confirmation, from a sidebar row or the Rig menu.
    @State private var removing: Removal?
    @State private var showsGoTo = false
    /// Bumped by Rig › Needs You… to open the toolbar button's list.
    @State private var needsYouRequests = 0
    /// Grows while the inspector shows, so the window can't shrink until the panes overflow it and cut off the sidebar.
    @State private var minimumWidth: CGFloat = 820
    @State private var inspectorMax = InspectorRoom.max
    /// Names this window to AppStore, so New Rig's sheet opens only over the window that asked for it.
    @State private var windowID = UUID()

    var body: some View {
        NavigationSplitView {
            RigSidebar(removing: $removing) { summary in
                store.selectedRigID = summary.id
                // Next turn of the run loop: the toolbar's power item is rebuilt for the newly selected rig first.
                Task { @MainActor in showsStopConfirmation = true }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width.rounded()
            } action: {
                measured.sidebarWidth = $0
                paneMeasured()
                logWidths("sidebar \($0)")
            }
            // Hazard: keep this after `onGeometryChange`, as with the inspector's. Before it, the sidebar
            // never got these limits and could be dragged down to 140 pt.
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            // The toolbar belongs to the detail column, so its trailing items end at the inspector's edge
            // instead of straddling it; the inspector's toggle sits over the inspector while it shows.
            RigDetail()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: { width in
                    // A column animation jitters the width by half a point each frame.
                    guard abs(width - (measured.detailWidth ?? -1)) >= 1 else { return }
                    measured.detailWidth = width
                    updateInspector()
                    logWidths("detail \(width)")
                }
                .toolbar { detailToolbar }
        }
        .inspector(isPresented: inspectorBinding) {
            InspectorPanel()
                // Hazard: fill the column, so the width below is the column's. "No selection" stops at 400 pt;
                // measured that way, a column dragged past about 650 pt aborted the window's layout loop.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width.rounded()
                } action: {
                    measured.inspectorWidth = $0
                    paneMeasured()
                    logWidths("inspector \($0)")
                }
                // Hazard: keep this after `onGeometryChange`. Before it, the inspector never got these limits,
                // stayed 270 pt wide, and a drag on its divider could only snap it shut or open.
                .inspectorColumnWidth(min: InspectorRoom.min, ideal: InspectorRoom.ideal, max: inspectorMax)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) { inspectorToggle }
                }
        }
        .frame(minWidth: minimumWidth)
        // Here, not on the sidebar: Rig › Archive Rig… opens it while the sidebar is collapsed too.
        .confirmationDialog(
            removing?.title ?? "", isPresented: removingBinding, titleVisibility: .visible, presenting: removing
        ) { removal in
            Button(removal.button, role: removal.kind == .delete ? .destructive : nil) {
                Task {
                    switch removal.kind {
                    case .archive: await store.archiveRig(removal.rig)
                    case .delete: await store.deleteRig(removal.rig)
                    }
                }
            }
        } message: { removal in
            Text(removal.message)
        }
        .environment(store.selection)
        .environment(store.actions)
        .onChange(of: store.viewMode, initial: true) { old, new in
            if old != new { store.inspectorByMode[old] = wantsInspector }
            wantsInspector = store.inspectorByMode[new] ?? true
        }
        // The rig store reads a selected row it doesn't hold (closed, or another rig's) by id.
        .onChange(of: selectedRow, initial: true) { store.rig?.selectedQItemID = selectedRow.qitem }
        .onChange(of: store.inspectorRequests) { requestInspector() }
        .onChange(of: wantsInspector) { updateInspector() }
        .onChange(of: store.rig == nil) { updateInspector() }
        .onChange(of: showsInspector) { updateWidthLimits() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willStartLiveResizeNotification)) { _ in
            measured.liveResize = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { _ in
            measured.liveResize = false
            updateWidthLimits()
        }
        // Under New Rig the window's own commands would act behind the sheet.
        .focusedSceneValue(\.windowActions, store.newRigWindow == windowID && store.newRig != nil ? nil : windowActions)
        .sheet(isPresented: $showsGoTo) { GoToPalette().environment(store) }
        #if DEBUG
            // OPENRIG_DEBUG_GOTO=1 opens Go To once launch has settled, for screenshots without ⌘K.
            .task {
                guard ProcessInfo.processInfo.environment["OPENRIG_DEBUG_GOTO"] == "1" else { return }
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { showsGoTo = true }
            }
        #endif
        .sheet(item: newRigBinding) { NewRigSheet(model: $0).environment(store.actions) }
        .environment(\.mainWindowID, windowID)
        .onAppear { if store.frontWindow == nil { store.frontWindow = windowID } }
        .onChange(of: appearsActive, initial: true) {
            store.windowInFront = appearsActive
            if appearsActive { store.frontWindow = windowID }
        }
        .onDisappear {
            store.windowInFront = false
            store.windowClosed(windowID)
        }
    }

    private var removingBinding: Binding<Bool> {
        Binding {
            removing != nil
        } set: {
            if !$0 { removing = nil }
        }
    }

    private var windowActions: WindowActions {
        let removable = store.selectedRig.flatMap { store.canRemove($0) ? $0 : nil }
        return WindowActions(
            queueTask: store.rig == nil || !store.isUp ? nil : { showsQueueTask = true },
            needsYou: { needsYouRequests += 1 },
            goTo: { showsGoTo = true },
            stopRig: store.selectedRig.map { !isStopped($0) && store.isUp && store.rigOps[$0.id] == nil } == true
                ? { showsStopConfirmation = true } : nil,
            archiveRig: removable.map { rig in { removing = Removal(kind: .archive, rig: rig) } },
            deleteRig: removable.map { rig in { removing = Removal(kind: .delete, rig: rig) } },
            newRig: { [windowID] in store.showNewRig(window: windowID) })
    }

    private var newRigBinding: Binding<NewRigStore?> {
        Binding {
            store.newRigWindow == windowID ? store.newRig : nil
        } set: {
            if $0 == nil, store.newRigWindow == windowID { store.newRig = nil }
        }
    }

    @ToolbarContentBuilder private var detailToolbar: some ToolbarContent {
        // The view switcher is the tab strip above the content (ViewTabs), so nothing here changes with width.
        if let summary = store.selectedRig {
            ToolbarItem(placement: .primaryAction) {
                RigPowerButton(summary: summary, confirmingStop: $showsStopConfirmation)
            }
            // Its own glass group: a stop control shouldn't share a capsule with Needs you.
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            // Re-identified when the badge comes or goes: the toolbar keeps an item's first width, which cut
            // the button short once a count appeared.
            let badged = !store.waitingEverywhere.isEmpty
            NeedsYouButton(requests: needsYouRequests).id(badged)
        }
        .keptVisible()
        ToolbarItem(placement: .primaryAction) {
            Button("Queue task", systemImage: "plus") { showsQueueTask = true }
                .labelStyle(.iconOnly)
                .help("Queue task (⌘N)")
                .buttonStyle(.glassProminent)
                .disabled(store.rig == nil || !store.isUp)
                .popover(isPresented: $showsQueueTask, arrowEdge: .bottom) {
                    if let rig = store.rig {
                        QueueTaskForm(
                            rig: rig, preselected: rig.seat(store.selection.seatID)?.sessionName,
                            done: { showsQueueTask = false }
                        )
                        .environment(store.actions)
                    }
                }
        }
        .keptVisible()
    }

    private var inspectorToggle: some View {
        Button("Inspector", systemImage: "sidebar.right") { inspectorBinding.wrappedValue.toggle() }
            .help(showsInspector ? "Hide Inspector (⌃⌘I)" : "Show Inspector (⌃⌘I)")
            // With no rig it can't open, but one already open can still be closed.
            .disabled(store.rig == nil && !showsInspector)
    }

    /// The toggle, ⌃⌘I and the system's own close all come through here.
    private var inspectorBinding: Binding<Bool> {
        Binding(get: { showsInspector }, set: { $0 ? requestInspector() : (wantsInspector = false) })
    }

    private func requestInspector() {
        wantsInspector = true
        // Remembered: `updateInspector` opens it once a rig is selected. Widening the window now would show nothing.
        guard store.rig != nil else { return }
        guard !showsInspector, let detailWidth, !InspectorRoom.canOpen(detailWidth: detailWidth) else { return }
        // Asked for in a narrow window: widen it, as Xcode does, and show the inspector once there is room.
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let screen = window.screen?.visibleFrame else { return }
        var frame = window.frame
        frame.size.width = min(frame.width + InspectorRoom.needed - detailWidth, screen.width)
        frame.origin.x = min(frame.minX, screen.maxX - frame.width)
        window.setFrame(frame, display: true, animate: true)
    }

    private var selectedRow: SelectedRow {
        SelectedRow(rig: store.rig.map(ObjectIdentifier.init), qitem: store.selection.qitemID)
    }

    /// Hazard: wait a run-loop turn. Set in the layout pass that moved the inspector's divider, the new minimum put
    /// the inspector back at its old width, the divider moved it again, and AppKit aborted the layout loop.
    private func paneMeasured() {
        DispatchQueue.main.async { updateWidthLimits() }
    }

    /// Keeps the detail column at least as wide as the inspector. Wider, the split view snapped the inspector to its
    /// max, grew past the window, and spun or aborted the layout loop. The minimum also keeps the sidebar in view.
    /// Hazard: held while a divider is dragged, and applied on release. A window at its minimum grew as the
    /// inspector's divider moved, the inspector took the growth, and the minimum rose again, up to its widest.
    private func updateWidthLimits() {
        if NSEvent.pressedMouseButtons != 0, !measured.liveResize {
            guard !measured.waitsForRelease else { return }
            measured.waitsForRelease = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                measured.waitsForRelease = false
                updateWidthLimits()
            }
            return
        }
        var width: CGFloat = 820
        if showsInspector, measured.inspectorWidth > 0, let detailWidth {
            let inspector = measured.inspectorWidth
            let halfway = ((detailWidth + inspector) / 2).rounded(.down)
            let max = Swift.min(InspectorRoom.max, Swift.max(InspectorRoom.min, halfway))
            if inspectorMax != max { inspectorMax = max }
            // No wider than the panes are now: a minimum above the window's width made it jump wider.
            let detail = Swift.min(Swift.max(InspectorRoom.detailMinimum, inspector), detailWidth)
            width = Swift.max(820, measured.sidebarWidth + inspector + detail)
        }
        if minimumWidth != width { minimumWidth = width }
    }

    /// One line per width measurement to AppLog.layout, to find a resize feedback loop.
    /// OPENRIG_DEBUG_WIDTHS=<file> also writes it to a file (Debug builds).
    private func logWidths(_ change: String) {
        let w = { (v: CGFloat?) in v.map { "\(Int($0))" } ?? "-" }
        let state =
            "[\(change)] sidebar \(Int(measured.sidebarWidth))"
            + " detail \(w(detailWidth)) inspector \(Int(measured.inspectorWidth)) \(showsInspector)"
            + " min \(Int(minimumWidth)) max \(Int(inspectorMax))"
        AppLog.layout.info("\(state, privacy: .public)")
        #if DEBUG
            guard let path = ProcessInfo.processInfo.environment["OPENRIG_DEBUG_WIDTHS"] else { return }
            let line = "\(Date.now.timeIntervalSince1970) \(state)\n"
            if let handle = FileHandle(forWritingAtPath: path) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
                try? handle.close()
            } else {
                try? line.write(toFile: path, atomically: true, encoding: .utf8)
            }
        #endif
    }

    private func updateInspector() {
        // Only opening waits for room. Hiding it as the window narrows leaves the split view stuck wider than the window.
        // Hazard: opening waits for a rig too. "Daemon not running" needs about 440 pt; beside the inspector in a
        // 900 pt window it has 380, and AppKit aborted the layout loop.
        let canOpen = store.rig != nil && detailWidth.map(InspectorRoom.canOpen) == true
        let shows = wantsInspector && (showsInspector || canOpen)
        if showsInspector != shows { showsInspector = shows }
    }
}

/// The selected qitem in a given rig store: a new store (rig switched or rebuilt) is told again.
private struct SelectedRow: Equatable {
    var rig: ObjectIdentifier?
    var qitem: QItem.ID?
}

/// Layout readings kept out of observed state.
private final class Measured {
    var detailWidth: CGFloat?
    /// Hazard: measure each side pane itself. Window width minus detail width read the two a frame apart during a
    /// resize, overstated the minimum, and the window grew and re-measured until AppKit aborted the layout loop.
    var sidebarWidth: CGFloat = 0
    var inspectorWidth: CGFloat = 0
    /// The person is dragging a window edge.
    var liveResize = false
    /// A width-limit update waits for the mouse button to come up.
    var waitsForRelease = false
}

/// Whether the inspector can open beside the detail column.
///
/// Hazard: a window restored narrower than sidebar + inspector ideal + the split view's detail minimum (about 330 pt)
/// with the inspector shown makes SwiftUI loop on constraints and abort ("more Update Constraints in Window passes
/// than there are views"), on every launch. So the inspector opens only after the first layout, and only with room.
enum InspectorRoom {
    static let min: CGFloat = 260
    static let ideal: CGFloat = 320
    static let max: CGFloat = 840
    /// The narrowest the detail column gets beside the inspector, about the split view's own minimum.
    static let detailMinimum: CGFloat = 340
    /// Detail width, without the inspector, needed to open it: the inspector's ideal plus room for the detail.
    static let needed: CGFloat = ideal + detailMinimum

    static func canOpen(detailWidth: CGFloat) -> Bool { detailWidth >= needed }
}

extension ToolbarContent {
    /// Stays in the toolbar when the window is too narrow for every item; others go to the overflow menu first.
    func keptVisible(_ kept: Bool = true) -> some ToolbarContent {
        visibilityPriority(kept ? .high : .automatic)
    }
}

// MARK: - Sidebar

struct RigSidebar: View {
    /// Owned by the window, so Rig › Archive Rig… and Delete Rig… open the same confirmation.
    @Binding fileprivate var removing: Removal?
    /// Opens the window's own stop confirmation for a rig, so a stop from here names who is mid-turn as the
    /// toolbar's does.
    let stopRig: (RigSummary) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.mainWindowID) private var windowID

    var body: some View {
        @Bindable var store = store
        List(selection: $store.selectedRigID) {
            Section("Rigs") {
                ForEach(store.rigs) { rig in
                    RigRow(rig: rig).tag(rig.id)
                }
            }
        }
        .overlay {
            if store.rigs.isEmpty, store.isUp {
                ContentUnavailableView {
                    Label("No rigs", systemImage: "square.dashed")
                } description: {
                    Text("Start from a template or a blank rig.")
                } actions: {
                    Button("New Rig…") { store.showNewRig(window: windowID) }
                        .disabled(!canAddRig)
                        .help(newRigHelp)
                }
            }
        }
        // Right-click: a row's actions, or New Rig… in the list's empty space.
        .contextMenu(forSelectionType: RigSummary.ID.self) { ids in
            if ids.isEmpty {
                if canAddRig { Button("New Rig…") { store.showNewRig(window: windowID) } }
            } else if ids.count == 1, let rig = store.rigs.first(where: { ids.contains($0.id) }) {
                menu(for: rig)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    store.showNewRig(window: windowID)
                } label: {
                    Label("New Rig…", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .disabled(!canAddRig)
                .help(newRigHelp)
                .padding(.horizontal, 12)
                DaemonStatusFooter()
            }
        }
    }

    private var canAddRig: Bool { store.isUp && store.newRig == nil }

    /// Says why New Rig… is disabled, when it is.
    private var newRigHelp: String {
        if !store.isUp { return "Start the OpenRig daemon to make a rig" }
        if store.newRig != nil {
            return store.newRigWindow == windowID ? "New Rig is already open" : "New Rig is open in another window"
        }
        return "Build a rig from a template or from scratch (⇧⌘N)"
    }

    /// Acts on the row's rig, which need not be the selected one. Items that ask first select the rig, so the
    /// confirmation and the result show on the rig they're about.
    @ViewBuilder private func menu(for rig: RigSummary) -> some View {
        let busy = store.rigOps[rig.id] != nil || !store.isUp
        if isStopped(rig) {
            Button("Start Rig", systemImage: "power") { Task { await store.startRig(rig) } }
                .disabled(busy)
        } else {
            Button("Stop Rig…", systemImage: "power") { stopRig(rig) }
                .disabled(busy)
        }
        Divider()
        let removable = store.canRemove(rig)
        let why = isStopped(rig) ? nil : "Stop the rig first"
        Button("Archive Rig…", systemImage: "archivebox") { ask(.archive, rig) }
            .disabled(!removable)
            .help(why ?? RigAction.rigArchive(rig: rig.name).userCommand)
        Button("Delete Rig…", systemImage: "trash", role: .destructive) { ask(.delete, rig) }
            .disabled(!removable)
            .help(why ?? RigAction.rigDelete(rig: rig.name).userCommand)
    }

    private func ask(_ kind: Removal.Kind, _ rig: RigSummary) {
        store.selectedRigID = rig.id
        removing = Removal(kind: kind, rig: rig)
    }
}

/// An archive or delete waiting on the person's confirmation.
private struct Removal {
    enum Kind { case archive, delete }
    let kind: Kind
    let rig: RigSummary

    var title: String {
        switch kind {
        case .archive: "Archive \(rig.name)?"
        case .delete: "Delete \(rig.name)?"
        }
    }

    var button: String {
        switch kind {
        case .archive: "Archive Rig"
        case .delete: "Delete Rig"
        }
    }

    var message: String {
        switch kind {
        case .archive:
            "It's hidden from the rig list and keeps all its data. Bring it back with "
                + "rig unarchive \(rig.name)."
        case .delete:
            "Its rig record is removed, so Start Rig can't bring it back.\n\n"
                + RigAction.rigDelete(rig: rig.name).userCommand
        }
    }
}

struct RigRow: View {
    let rig: RigSummary
    @Environment(AppStore.self) private var store

    var body: some View {
        let waiting = store.waiting(in: rig)
        let summary = waiting.summary(rigStopped: store.stoppedRigs.contains(rig.name))
        let line = rigLine(rig)
        let failure = failure
        let tone = failure == nil ? line.tone : .attention
        let text = opText ?? failure?.text ?? line.text
        Label {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(rig.name)
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(captionColor(tone))
                        .monospacedDigit()
                }
                Spacer()
                // Coral for what waits on an answer, as on the toolbar's Needs you; grey when only FYIs wait or
                // the rig is stopped.
                let selected = store.selectedRigID == rig.id
                if waiting.urgent > 0 {
                    CountBadge(count: waiting.urgent, onSelection: selected)
                } else if waiting.quiet > 0 {
                    CountBadge(count: waiting.quiet, quiet: true, onSelection: selected)
                }
            }
        } icon: {
            RigDot(tone: tone, busy: store.rigOps[rig.id])
        }
        .help(failure?.reason ?? summary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(rig.name), \(text)" + (waiting.isEmpty ? "" : ", \(summary)"))
    }

    private func captionColor(_ tone: RigLine.Tone) -> Color {
        guard opText == nil else { return .secondary }
        switch tone {
        case .attention: return .lookText
        case .needsYou: return .attention
        case .running, .stopped: return .secondary
        }
    }

    /// A failed or refused rig op, kept on the row so it shows without selecting the rig. It goes when the next op
    /// on the rig starts, or with the failure banner's Dismiss.
    private var failure: (text: String, reason: String)? {
        guard let op = store.failedOps[rig.id],
            case .failed(let reason)? = store.actions.status[AppStore.rigKey(rig.id)]
        else { return nil }
        return ("couldn't \(op.verb)", reason)
    }

    private var opText: String? {
        switch store.rigOps[rig.id] {
        case .starting?: "starting…"
        case .stopping?: "stopping…"
        case .archiving?: "archiving…"
        case .deleting?: "deleting…"
        case nil: nil
        }
    }
}

/// A rig's state in its sidebar row. Orange, as on a down seat: something to look at. Coral, as on a seat: it
/// needs you.
struct RigDot: View {
    let tone: RigLine.Tone
    /// A start or stop in flight: a ring, as on a starting seat.
    var busy: RigOp?

    var body: some View {
        Group {
            if let busy {
                Circle().strokeBorder(busy == .starting ? Color.green : .secondary, lineWidth: 1.5)
            } else {
                dot
            }
        }
        .frame(width: 9, height: 9)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var dot: some View {
        switch tone {
        case .running: Circle().fill(.green)
        case .attention: Circle().fill(.orange)
        case .needsYou: Circle().fill(Color.attention)
        case .stopped: Circle().strokeBorder(.secondary, lineWidth: 1.5)
        }
    }
}

struct DaemonStatusFooter: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        HStack(spacing: 6) {
            switch store.daemon {
            case .connecting:
                ProgressView().controlSize(.small)
                Text("Connecting…")
            case .running(let health):
                HStack(spacing: 6) {
                    Image(systemName: health.isHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(health.isHealthy ? .green : .orange)
                    Text("Daemon \(health.semver ?? "")")
                    if !store.isLive {
                        Text("· polling").foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(
                    "Daemon \(health.semver ?? ""), \(health.isHealthy ? "running" : "running with problems")"
                        + (store.isLive ? "" : ", polling")
                )
                .help(footerHelp)
            case .unreachable(_, let since):
                HStack(spacing: 6) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.attention)
                    if store.canStartDaemon {
                        Text("Daemon stopped · since \(since, style: .time)")
                    } else {
                        Text("Can't reach \(store.daemonAddress)")
                    }
                }
                .accessibilityElement(children: .combine)
                .help(footerHelp)
                Spacer(minLength: 4)
                if store.canStartDaemon {
                    Button("Start") { Task { await store.startDaemon() } }
                        .controlSize(.small)
                        .disabled(store.actions.isRunning("daemon"))
                        .help("rig daemon start")
                } else {
                    ConnectionSettingsButton(title: "Settings…").controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var footerHelp: String {
        switch store.daemon {
        case .unreachable(let reason, _): "\(store.endpoint.baseURL.absoluteString): \(reason)"
        default: store.endpoint.baseURL.absoluteString
        }
    }
}

// MARK: - Detail

struct RigDetail: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Group {
            if let rig = store.rig, let summary = store.selectedRig {
                Group {
                    switch store.viewMode {
                    case .canvas:
                        CanvasView()
                    case .queue:
                        QueueBoardView()
                    case .terminals:
                        TerminalsView()
                    }
                }
                .environment(rig)
                // Offline, the last data stays on screen, dimmed, with when it was current. A stopped rig isn't
                // dimmed: dimming took its text below 3:1; its banner and stopped seats say it isn't live.
                .opacity(store.isUp ? 1 : 0.55)
                .safeAreaInset(edge: .top, spacing: 0) {
                    BannerStrip { StatusBanners(rig: rig, summary: summary) }
                }
                // Above the banners, under the toolbar. A bar, so content scrolls under it with the toolbar's edge effect.
                .safeAreaBar(edge: .top, spacing: 0) {
                    BannerSlot { ViewTabs() }
                }
                .navigationTitle(summary.name)
                .navigationSubtitle(subtitle(rig, summary))
                .onChange(of: subtitle(rig, summary), initial: true) {
                    AppLog.layout.info("subtitle \($1, privacy: .public)")
                }
            } else if case .unreachable(let reason, _) = store.daemon {
                // Named for what can fix it: start a local daemon, or check the address someone set.
                ContentUnavailableView {
                    Label(
                        store.canStartDaemon ? "Daemon not running" : "Can't reach the daemon",
                        systemImage: "bolt.horizontal.circle")
                } description: {
                    Text("\(store.daemonAddress): \(reason)")
                } actions: {
                    HStack {
                        if store.canStartDaemon {
                            Button("Start Daemon") { Task { await store.startDaemon() } }
                                .buttonStyle(.borderedProminent)
                                .disabled(store.actions.isRunning("daemon"))
                                .help("rig daemon start")
                        }
                        Button("Retry") { Task { await store.refreshNow() } }
                        ConnectionSettingsButton(title: "Connection Settings…")
                    }
                    // The view gives every action the same width; that truncated "Connection Settings…".
                    .fixedSize()
                    ActionStatusLine(key: "daemon")
                }
            } else {
                // The sidebar's "No rigs" has the same condition, and the button to add one.
                ContentUnavailableView(
                    store.rigs.isEmpty && store.isUp ? "No rigs yet" : "Select a rig",
                    systemImage: "circle.hexagongrid"
                )
                // Or the banner sits just above the text, not at the top of the column.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) {
                    BannerStrip { StudioBanner() }
                }
            }
        }
    }

    private func subtitle(_ rig: RigStore, _ summary: RigSummary) -> String {
        guard let graph = rig.graph else { return "" }
        // `rig up` returns before the harnesses are ready, so pending seats keep the progress showing. One seat
        // relaunching (Resume Seat, Start Fresh) is named; a rig-wide count would read as the whole rig starting.
        let starting = graph.seats.filter { presence($0) == .starting }
        if rig.op == nil, starting.count == 1, let seat = starting.first { return "Starting \(seat.displayName)" }
        if rig.op == .starting || !starting.isEmpty {
            let progress = startProgress(graph)
            return "Starting · \(progress.up) of \(progress.total) up"
        }
        if rig.op == .stopping { return "Stopping…" }
        if rig.op == .archiving { return "Archiving…" }
        if rig.op == .deleting { return "Deleting…" }
        if isStopped(summary) {
            return "Stopped · \(graph.seats.count) \(graph.seats.count == 1 ? "seat" : "seats")"
        }
        // Degraded or waiting on the person: say what the sidebar says.
        let line = rigLine(summary)
        if line.tone == .attention || line.tone == .needsYou {
            return "\(line.text.prefix(1).uppercased())\(line.text.dropFirst()) · \(store.isLive ? "live" : "polling")"
        }
        let working = graph.seats.filter { SeatPhase($0) == .working }.count
        return
            "\(graph.seats.count) \(graph.seats.count == 1 ? "seat" : "seats") · \(working) working · \(store.isLive ? "live" : "polling")"
    }
}

/// Canvas, Queue board and Terminals as tabs above the content. Drops the ⌘ hints, then scrolls, as the column narrows.
struct ViewTabs: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            tabs.frame(height: 36)
            Divider()
        }
    }

    private var tabs: some View {
        ViewThatFits(in: .horizontal) {
            row(hints: true)
            row(hints: false)
            ScrollView(.horizontal) { row(hints: false) }.scrollIndicators(.never)
        }
    }

    private func row(hints: Bool) -> some View {
        HStack(spacing: 20) {
            ForEach(ViewMode.allCases) { mode in
                let selected = store.viewMode == mode
                Button {
                    store.viewMode = mode
                } label: {
                    HStack(spacing: 6) {
                        Text(mode.title)
                            .fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(selected ? .primary : .secondary)
                        if hints {
                            Text(mode.shortcutHint).font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .fixedSize()
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        if selected { Capsule().fill(.primary).frame(height: 2) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("\(mode.title) (\(mode.shortcutHint))")
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct InspectorPanel: View {
    @Environment(AppStore.self) private var store
    @Environment(SelectionStore.self) private var selection

    var body: some View {
        Group {
            if let rig = store.rig {
                content(rig).environment(rig)
            } else {
                empty
            }
        }
    }

    // The Queue board inspects qitems; the canvas inspects whatever was selected last.
    @ViewBuilder private func content(_ rig: RigStore) -> some View {
        let wantsItem = store.viewMode == .queue || selection.inspecting == .qitem
        if wantsItem, let item = rig.item(selection.qitemID) {
            QItemInspector(item: item).id(item.id)
        } else if let graph = rig.graph, let seat = rig.seat(selection.seatID) {
            SeatInspector(seat: seat, graph: graph).id(seat.id)
        } else {
            empty
        }
    }

    private var empty: some View {
        ContentUnavailableView(
            "No selection", systemImage: "cursorarrow.click",
            description: Text(store.viewMode == .queue ? "Select a qitem." : "Select a seat."))
    }
}

/// Lays the banners out only at the width the detail column offers, and reports no minimum or ideal size.
///
/// Hazard: wrapped text is tallest at its narrowest. Asked for its minimum, a failed start's 400 characters of CLI
/// output measured thousands of points tall at zero width; that fed the split view's minimum size, and AppKit
/// aborted the layout loop. A `.frame` passes the text's own size through when asked for a minimum.
struct BannerSlot<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View { OfferedWidthLayout { content } }
}

private struct OfferedWidthLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let width = proposal.width, width > 0, width.isFinite else { return .zero }
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
        }
    }
}

/// The banners above the detail column's content. Logs their size, which can feed a layout loop.
private struct BannerStrip<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        BannerSlot { content }
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                AppLog.layout.info("banners \(Int($0.width))x\(Int($0.height))")
            }
    }
}

/// One notice: a symbol, its text and any buttons, on a tint.
private struct StatusBanner<Content: View>: View {
    let tint: Color
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            content
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Why Studio isn't ready after Start Daemon. Needs no rig, so it also shows with none selected.
private struct StudioBanner: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        if store.isUp, let notice = store.studioNotice {
            StatusBanner(tint: .orange, symbol: "exclamationmark.triangle") {
                Text(notice).textSelection(.enabled)
                Spacer()
                Button("Dismiss") { store.dismissStudioNotice() }
            }
        }
    }
}

/// Daemon-down and untested-version notices above the current view.
struct StatusBanners: View {
    let rig: RigStore
    let summary: RigSummary
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            if store.isUp, isStopped(summary) {
                StoppedRigBanner(summary: summary)
            } else if let failed = store.failedOps[summary.id],
                case .failed? = store.actions.status[AppStore.rigKey(summary.id)]
            {
                // A rig op that failed on a rig still up: which one, the reason, and a retry for a start or stop.
                StatusBanner(tint: .orange, symbol: "power") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Couldn't \(failed.verb) \(summary.name).").font(.headline)
                        ActionStatusLine(key: AppStore.rigKey(summary.id))
                    }
                    Spacer()
                    if failed == .starting || failed == .stopping {
                        Button("Try Again") { Task { await store.retry(summary) } }
                            .disabled(store.rigOps[summary.id] != nil)
                    }
                    Button("Dismiss") { store.dismissFailure(summary.id) }
                }
            }
            if case .unreachable(let reason, _) = store.daemon {
                StatusBanner(tint: .attention, symbol: "bolt.horizontal.circle") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Daemon stopped. Showing data from \(stale), read-only.")
                            .help(reason)
                        ActionStatusLine(key: "daemon")
                    }
                    Spacer()
                    Button("Start daemon") { Task { await store.startDaemon() } }
                        .disabled(store.actions.isRunning("daemon"))
                        .help("rig daemon start")
                        .fixedSize()
                    Button("Retry") { Task { await store.refreshNow() } }
                        .fixedSize()
                }
            }
            StudioBanner()
            if case .running(let health) = store.daemon, case .tooOld(let version) = health.compatibility {
                StatusBanner(tint: .orange, symbol: "exclamationmark.triangle") {
                    Text(
                        "Daemon \(version) is too old. Update OpenRig to \(DaemonHealth.minimum) or later; until then, some actions may fail."
                    )
                    Spacer()
                }
            }
            if case .running(let health) = store.daemon, case .untested(let version) = health.compatibility {
                StatusBanner(tint: .orange, symbol: "exclamationmark.triangle") {
                    Text(
                        "Daemon \(version) is untested. This app was tested with rig \(DaemonHealth.testedRange); some views may be wrong."
                    )
                    Spacer()
                }
            }
        }
    }

    private var stale: String {
        guard let at = rig.lastUpdated else { return "before the outage" }
        return at.formatted(date: .omitted, time: .shortened)
    }
}

/// Opens Settings on the Connection tab, where the daemon's address and token are.
struct ConnectionSettingsButton: View {
    let title: String
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(title) {
            // SettingsView keeps its tab in this key (@AppStorage), so set it before the window opens.
            UserDefaults.standard.set(SettingsView.Pane.connection.rawValue, forKey: "settingsPane")
            openSettings()
        }
    }
}
