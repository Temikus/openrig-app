import AppKit
import Foundation
import Observation
import RigClient
import RigDomain
import RigModel
import RigTerminal

enum ViewMode: String, CaseIterable, Identifiable {
    case canvas, queue, terminals
    var id: Self { self }
    var title: String {
        switch self {
        case .canvas: "Canvas"
        case .queue: "Queue board"
        case .terminals: "Terminals"
        }
    }
    /// "⌘1"…: the menu shortcut that switches to this view.
    var shortcutHint: String { "⌘\((Self.allCases.firstIndex(of: self) ?? 0) + 1)" }
    var systemImage: String {
        switch self {
        case .canvas: "point.3.connected.trianglepath.dotted"
        case .queue: "rectangle.split.3x1"
        case .terminals: "terminal"
        }
    }
}

/// A command-line tool the app runs, and where to look for it when the shell's PATH doesn't have it.
enum Tool: String {
    case rig, tmux, node

    var fallback: [String] {
        switch self {
        case .rig: RigCLI.searchPaths
        case .tmux: Tmux.searchPaths
        case .node: ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        }
    }

    @MainActor func override(in settings: AppSettings) -> URL? {
        switch self {
        case .rig: settings.rigPath
        case .tmux: settings.tmuxPath
        case .node: settings.nodePath
        }
    }
}

/// Daemon status, the rig list, and the store for the selected rig.
/// Event-stream messages are refresh signals: the stores refetch state over HTTP.
@MainActor @Observable
final class AppStore {
    enum DaemonState: Equatable {
        case connecting
        case running(DaemonHealth)
        case unreachable(reason: String, since: Date)
    }

    /// The relay forwards to this daemon and acts through it, so it follows every change: a daemon on another
    /// machine turns it off, and it never forwards to an old address.
    private(set) var endpoint: DaemonEndpoint {
        didSet {
            guard endpoint.baseURL != oldValue.baseURL else { return }
            let url = endpoint.baseURL
            Task { await relay.refresh(daemon: url) }
        }
    }
    private(set) var daemon: DaemonState = .connecting
    private(set) var rigs: [RigSummary] = []
    /// True while the event stream is connected; otherwise the views rely on polling.
    private(set) var isLive = false
    private(set) var rig: RigStore?
    let selection = SelectionStore()
    let actions = ActionStore()
    /// Needs You's Teach Rig: which rigs' seats lack the human-asks skill.
    let teach = TeachStore()
    /// Who the app acts as: Settings' pick when the gateway still has that person, else `Human.address(in:)`.
    private(set) var me = Human.session
    /// The gateway's people, for Settings › General › Act as.
    private(set) var gateway: GatewayParticipants?
    var people: [String] { gateway?.participants.filter { $0.kind == "person" }.map(\.address) ?? [] }
    /// Open rows addressed to the person on every rig, and every rig's blocked rows (some held on the person). Read
    /// on the poll, and on events about such a row.
    private var rowsForMe: [QItem] = []
    private let rowsForMeRefresh = GatedRefresh()
    /// Read for `rowsForMe`: one read per address, including `<id>@<rig>` for every rig. Rows to any other address
    /// `Human.isYou` matches come from the every-rig reads (`blockedRows`, `activeRows`), which a busy daemon cuts short.
    private var addresses: [String] { Human.addresses(of: me, rigs: rigs.map(\.name)) }
    /// Whether each view shows the inspector, remembered across switches. Terminals starts without it, since
    /// its tiles carry each seat's state.
    var inspectorByMode: [ViewMode: Bool] = [.terminals: false]
    /// Set by ⌘F; the queue board focuses its search field and clears it. A flag, not an event, because the board may
    /// only appear after the switch to it.
    var wantsSearch = false
    /// Bumped to show the inspector in the current view, e.g. so a row opened from another rig shows its answer panel.
    private(set) var inspectorRequests = 0
    /// Those sent from other rigs than the selected one, which its queue doesn't list.
    var elsewhere: [QItem] {
        elsewhereRows(rowsForMe, me: me, selected: rig?.rigName, rigs: Set(rigs.map(\.name)))
    }
    var viewMode: ViewMode = .canvas {
        didSet { settings.lastView = viewMode }
    }
    let settings: AppSettings
    /// The operator bearer from the Keychain, sent by both the HTTP client and the CLI.
    private(set) var token: String?
    /// Whether the daemon's operator gate accepts the token (or no token), for Settings › Connection.
    private(set) var tokenCheck: DaemonHTTP.OperatorAuth?

    var selectedRigID: RigSummary.ID? {
        didSet {
            guard selectedRigID != oldValue else { return }
            selection.clear()
            rig = selectedRigID.map { id in makeRigStore(id: id, name: rigs.first { $0.id == id }?.name ?? id) }
            if let name = rig?.rigName { settings.lastRigName = name }
            Task { await rig?.refresh() }
        }
    }

    private var locator: DaemonLocator
    private var client: DaemonHTTP
    private var rigsRefresh: Task<Void, Never>?
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var banners: Banners?
    /// The main window is open and frontmost; set by ContentView. Banners can wait while it is.
    var windowInFront = false
    /// Relays paired phones' calls to the daemon; it outlives the Settings window.
    let relay = RelayStore()

    init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        let locator = DaemonLocator(override: settings.customAddress)
        self.locator = locator
        let endpoint = locator.locate()
        self.endpoint = endpoint
        client = DaemonHTTP(baseURL: endpoint.baseURL, timeout: 3)
        viewMode = settings.launchView
        actions.http = client
        actions.use(cli())
        rowsForMeRefresh.work = { [weak self] in await self?.refreshRowsForMe() }
    }

    /// Starts polling and the event stream for the life of the app, not of a window: banners, the menu bar item and
    /// the Dock badge keep working with the window closed.
    func start() {
        guard loops.isEmpty else { return }
        banners = Banners(store: self)
        loops = [Task { await runPolling() }, Task { await runEvents() }]
        Task { await loadToken() }
        Task { await loadShellPath() }
        relay.desk = MacRelayDesk(store: self)
        Task { await relay.refresh(daemon: endpoint.baseURL) }
        // NSApp exists once the run loop has started.
        Task { NSApp.appearance = settings.appearance.nsAppearance }
        #if DEBUG
            // OPENRIG_DEBUG_SHOW="<seconds>|<rig>|<session>" does what clicking a seat's banner does, then logs the
            // selection (OPENRIG_DEBUG_BANNERS), to check the click path without a click.
            let parts = (ProcessInfo.processInfo.environment["OPENRIG_DEBUG_SHOW"] ?? "").split(separator: "|")
            if parts.count == 3, let delay = Double(parts[0]) {
                Task {
                    try? await Task.sleep(for: .seconds(delay))
                    show(.seat(rig: String(parts[1]), session: String(parts[2])))
                    for _ in 0..<4 {
                        try? await Task.sleep(for: .seconds(2))
                        Banners.debugLog("after show: seat \(selection.seatID ?? "nil"), rig \(rig?.rigName ?? "nil")")
                    }
                }
            }
        #endif
    }

    /// After each poll: the Dock badge and any new banners.
    private func afterPoll() async {
        let urgent = waitingEverywhere.urgent
        let label = settings.dockBadge && urgent > 0 ? "\(urgent)" : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
        #if DEBUG
            // OPENRIG_DEBUG_BADGE=<file> records each poll's Dock badge, to check it with the window closed.
            if let path = ProcessInfo.processInfo.environment["OPENRIG_DEBUG_BADGE"] {
                try? "\(Date.now.formatted(.iso8601)) \(NSApp.dockTile.badgeLabel ?? "none")\n"
                    .appendLine(to: path)
            }
        #endif
        await banners?.check()
    }

    /// Shows a seat of the selected rig, picked from a Needs-you row: its tile on Terminals, else the seat in the
    /// inspector, which opens if it was hidden. A selection alone changed nothing visible on Terminals.
    func reveal(seat: Seat, in store: RigStore) {
        selection.select(seat: seat, in: store)
        if viewMode == .terminals { store.terminals.focus(seat) } else { inspectorRequests += 1 }
    }

    /// Shows a row of the selected rig in the inspector, which opens if it was hidden.
    func reveal(qitem id: QItem.ID) {
        selection.select(qitem: id)
        inspectorRequests += 1
    }

    /// Opens the app where a banner points.
    func show(_ target: NoticeTarget) {
        showMainWindow()
        switch target {
        case .seat(let rigName, let session):
            open(rigNamed: rigName)
            Task {
                guard let store = rig else { return }
                await store.refresh()
                guard let seat = store.seat(session: session) else {
                    Banners.debugLog("show: no seat \(session) in \(store.rigName)")
                    return
                }
                Banners.debugLog("show: selected \(session)")
                inspectorByMode[.canvas] = true
                selection.select(seat: seat, in: store)
                inspectorRequests += 1
            }
        case .qitem(let id):
            if rig?.item(id) != nil {
                inspectorByMode[.queue] = true
                viewMode = .queue
                selection.select(qitem: id)
                inspectorRequests += 1
            } else if let row = rowsForMe.first(where: { $0.id == id }) {
                open(row)
            }
        case .rig(let name):
            open(rigNamed: name)
        case .app:
            break
        }
    }

    /// Brings the main window forward, reopening it if it was closed: opening the running app's bundle sends the
    /// reopen event, which makes SwiftUI create a window.
    func showMainWindow() {
        NSApp.activate()
        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
        } else if !windowInFront {
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }

    /// The open main window. The Needs You window is as wide, so it's told apart by its scene id.
    var mainWindow: NSWindow? {
        NSApp.windows.first {
            $0.isVisible && $0.canBecomeMain && $0.frame.width >= 800
                && $0.identifier?.rawValue.hasPrefix(NeedsYouWindow.id) != true
        }
    }

    /// Re-reads Settings › Connection: address, token and tool picks. The next poll uses them.
    func applyConnectionSettings() {
        locator = DaemonLocator(override: settings.customAddress)
        endpoint = locator.locate()
        client = DaemonHTTP(baseURL: endpoint.baseURL, timeout: 3, bearer: token)
        rig?.client = client
        actions.http = client
        actions.use(cli())
        if let id = selectedRigID { rig = makeRigStore(id: id, name: rig?.rigName ?? id) }
        daemon = .connecting
        Task {
            await loadToken()
            await refreshNow()
            await checkToken()
        }
    }

    /// Asks the daemon's operator gate about the current token, changing nothing (see `checkOperatorAuth`).
    func checkToken() async {
        tokenCheck = await client.checkOperatorAuth(as: me)
    }

    /// Reads the token off the main thread: the Keychain may ask the person first (after a rebuild changes an ad-hoc
    /// signature, or for an item another tool wrote), and that wait must not freeze the app.
    func loadToken() async {
        let read = await Task.detached { OperatorToken.read() }.value
        guard read != token else { return }
        token = read
        client.bearer = read
        rig?.client = client
        actions.http = client
        actions.use(cli())
    }

    /// The folders on the person's shell PATH, read once after launch (`ShellPath`). Empty until then, or when the
    /// shell can't tell; tools are then found only in the usual install places, as before.
    private(set) var shellPath: [String] = []

    /// Reads the shell's PATH off the main thread (a login shell takes a second or so), then finds the tools again.
    func loadShellPath() async {
        let found = await ShellPath.load()
        guard found != shellPath else { return }
        shellPath = found
        newRig?.shellPath = found
        actions.use(cli())
        // A RigStore keeps the tmux it was made with; replace it only if the shell found a different one.
        if let id = selectedRigID, let rig, rig.terminals.tmux?.executable != tmux()?.executable {
            self.rig = makeRigStore(id: id, name: rig.rigName)
            Task { await self.rig?.refresh() }
        }
    }

    /// A store for rig `id` with the current client, tmux, actor and pending Start or Stop.
    private func makeRigStore(id: RigSummary.ID, name: String) -> RigStore {
        let store = RigStore(rigID: id, rigName: name, client: client, tmux: tmux())
        store.me = me
        store.op = rigOps[id]
        return store
    }

    /// Where `tool` is: the person's pick in Settings, else the first on their shell's PATH, else the usual install
    /// places. A pick that has gone gives nil.
    func locate(_ tool: Tool) -> ToolLocation? {
        ToolLocator.resolve(
            override: tool.override(in: settings),
            searchPaths: ToolLocator.searchPaths(for: tool.rawValue, shellPath: shellPath, fallback: tool.fallback))
    }

    /// The rig CLI as Settings describes it: the picked or found executable, aimed at the same daemon as the app.
    private func cli() -> RigCLI? {
        guard let rig = locate(.rig) else { return nil }
        return RigCLI(
            executable: rig.url, actor: me,
            daemonURL: settings.customAddress.flatMap { DaemonLocator.normalized($0.absoluteString) },
            bearer: token, extraPath: settings.nodePath?.deletingLastPathComponent().path, shellPath: shellPath)
    }

    func tmux() -> Tmux? {
        Tmux.locate(
            openRigHome: locator.openRigHome, executable: settings.tmuxPath,
            searchPaths: ToolLocator.searchPaths(for: "tmux", shellPath: shellPath, fallback: Tmux.searchPaths))
    }

    var selectedRig: RigSummary? { rigs.first { $0.id == selectedRigID } }

    var isUp: Bool {
        if case .running = daemon { true } else { false }
    }

    /// Health every 5 s; rigs and graph every 15 s as a safety net behind the event stream.
    func runPolling() async {
        var tick = 0
        while !Task.isCancelled {
            let wasUp = isUp
            await refreshHealth()
            if isUp && (!wasUp || tick % 3 == 0) { await refreshEverything() }
            tick += 1
            await afterPoll()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Follows `/api/events` until cancelled, restarting when the daemon moves.
    func runEvents() async {
        while !Task.isCancelled {
            let url = endpoint.baseURL
            for await update in EventStream(baseURL: url).updates() {
                switch update {
                case .connected:
                    isLive = true
                case .disconnected:
                    isLive = false
                case .event(let event):
                    handle(event)
                }
                if endpoint.baseURL != url { break }
            }
            isLive = false
        }
    }

    /// Start can help only when the address was found automatically (daemon.json or the default port). An address
    /// set in Settings or OPENRIG_URL may be another machine or port, where `rig daemon start` changes nothing.
    var canStartDaemon: Bool {
        switch endpoint.source {
        case .stateFile, .fallback: true
        case .custom, .environment: false
        }
    }

    var isUnreachable: Bool {
        if case .unreachable = daemon { true } else { false }
    }

    /// host:port, as people type it in Settings › Connection.
    var daemonAddress: String {
        let url = endpoint.baseURL
        return [url.host(percentEncoded: false), url.port.map(String.init)].compactMap { $0 }.joined(separator: ":")
    }

    /// Rigs with a start, stop, archive or delete in flight. Kept here, not on RigStore, so it survives switching rigs.
    private(set) var rigOps: [RigSummary.ID: RigOp] = [:]
    /// The ActionStore key for a rig's start or stop, so its result shows next to the control.
    static func rigKey(_ id: RigSummary.ID) -> String { "rig:\(id)" }

    /// The last rig op that failed or was refused, per rig, so the row and the failure banner can name it.
    private(set) var failedOps: [RigSummary.ID: RigOp] = [:]
    /// Rigs started from here that aren't fully up yet; "<rig> is up" is announced when they are.
    @ObservationIgnored private var awaitingUp: Set<RigSummary.ID> = []

    /// `rig up <rig> --existing`. Seats light up on the canvas as their startup events arrive.
    func startRig(_ summary: RigSummary) async {
        // `rig up` returns before the harnesses are ready, so this says seats are starting, not that the rig is up.
        await run(.starting, on: summary, .rigUp(rig: summary.name), success: "Starting \(summary.name)'s seats")
    }

    /// `rig down <rig>`, after the person confirmed in the stop popover.
    func stopRig(_ summary: RigSummary) async {
        await run(.stopping, on: summary, .rigDown(rig: summary.name), success: "\(summary.name) stopped")
    }

    /// `rig archive <rig>`, after the person confirmed. Only for a stopped rig; it leaves the list on the refresh.
    func archiveRig(_ summary: RigSummary) async {
        await remove(summary, .archiving, { .rigArchive(rig: $0) }, done: "archived")
    }

    /// `rig down <rig> --delete`, after the person confirmed. Only for a stopped rig.
    func deleteRig(_ summary: RigSummary) async {
        await remove(summary, .deleting, { .rigDelete(rig: $0) }, done: "deleted")
    }

    /// Whether Archive or Delete can run on a rig now: stopped, nothing in flight, daemon up.
    func canRemove(_ summary: RigSummary) -> Bool {
        isUp && isStopped(summary) && rigOps[summary.id] == nil
    }

    /// `action` gets the rig's name from the fresh read, so a rename since the confirmation can't target a stale name.
    private func remove(_ asked: RigSummary, _ op: RigOp, _ action: (String) -> RigAction, done: String) async {
        // The confirmation can outlive its check: a start from another window, or the daemon going away. Announced
        // only: the key may hold that start's result, and the daemon banner already shows.
        guard canRemove(asked) else {
            let why = !isUp ? "the daemon isn't reachable" : "a start or stop is still running"
            announce("Couldn't \(op.verb) \(asked.name): \(why). Try again.", urgent: true)
            return
        }
        let key = Self.rigKey(asked.id)
        // Held from before the fresh read until the end, so Start stays disabled everywhere: a `rig up` racing
        // `rig down --delete` is what the fresh read guards against.
        setOp(op, for: asked.id)
        defer { setOp(nil, for: asked.id) }
        // The rig as it is now, from a fresh read, not as it was when the menu opened: one started meanwhile
        // must not be deleted, and `rig down --delete` would stop its seats first. refreshNow() updates isUp and
        // the sidebar; the check uses its own read, because refreshNow() keeps the old list when its read fails.
        await refreshNow()
        // Refusals go through ActionStore like a failed command, so they show on the row and banner, not only in
        // VoiceOver. A rig gone from the list, or the daemon down, has no row or banner to show one, so it's announced.
        let summary: RigSummary
        switch removalCheck(of: asked.id, fresh: try? await client.rigs(), daemonUp: isUp) {
        case .proceed(let rig):
            summary = rig
        case .unreadable:
            failedOps[asked.id] = op
            actions.fail("Couldn't check \(asked.name) before trying to \(op.verb) it. Try again.", key: key)
            return
        case .running(let rig):
            failedOps[asked.id] = op
            actions.fail("\(rig.name) is running; stop it first", key: key)
            return
        case .gone:
            announce("\(asked.name) is no longer in the rig list", urgent: true)
            return
        case .daemonDown:
            announce("Couldn't \(op.verb) \(asked.name): the daemon isn't reachable. Try again.", urgent: true)
            return
        }
        announce("\(op == .archiving ? "Archiving" : "Deleting") \(summary.name)")
        // ActionStore announces the result, so it's heard after the row and its status line go.
        let ok = await actions.perform(action(summary.name), key: key, success: "\(summary.name) \(done)")
        failedOps[asked.id] = ok ? nil : op
        // On success the refresh drops the rig and moves the selection off it if it was selected.
        await refreshNow()
        // The op is still held here, so noteLifecycleChanges kept the result. Drop it with the rig, or an unarchive
        // would bring back "archived".
        if !rigs.contains(where: { $0.id == asked.id }) { dismissFailure(asked.id) }
    }

    private func run(_ op: RigOp, on summary: RigSummary, _ action: RigAction, success: String) async {
        guard rigOps[summary.id] == nil else { return }
        setOp(op, for: summary.id)
        announce(op == .starting ? "Starting \(summary.name)" : "Stopping \(summary.name)")
        let ok = await actions.perform(action, key: Self.rigKey(summary.id), success: success)
        failedOps[summary.id] = ok ? nil : op
        if ok && op == .starting { awaitingUp.insert(summary.id) }
        setOp(nil, for: summary.id)
        await refreshNow()
    }

    /// The New Rig sheet's state while it is open (Rig › New Rig…). One at a time, app-wide.
    var newRig: NewRigStore?
    /// The main window showing the New Rig sheet; only that window presents it.
    private(set) var newRigWindow: UUID?
    /// The main window last in front, set by ContentView: New Rig opens there when no window asked.
    var frontWindow: UUID?

    /// Opens New Rig over `window`, else the front main window. `folder` fills the project folder (the DEBUG hook
    /// does, as the folder panel can't be scripted).
    func showNewRig(folder: URL? = nil, window: UUID? = nil) {
        guard newRig == nil, let window = window ?? frontWindow else { return }
        newRigWindow = window
        newRig = NewRigStore(
            client: client, actions: actions, openRigHome: locator.openRigHome,
            existingRigs: Set(rigs.map(\.name)), shellPath: shellPath, folder: folder,
            kernel: { [weak self] in self?.draftingKernel ?? .missing },
            startKernel: { [weak self] in await self?.startKernel() },
            kernelStartError: { [weak self] in self?.kernelStartError }
        ) { [weak self] name in
            await self?.rigLaunched(name)
        }
    }

    /// The kernel rig, whose lead drafts New Rig's new roles.
    private var kernelRig: RigSummary? { rigs.first { $0.name == "kernel" } }

    var draftingKernel: DraftingKernel {
        DraftingKernel(kernelRig, starting: kernelRig.map { rigOps[$0.id] == .starting } ?? false)
    }

    /// The kernel's last start failure, as its sidebar row shows it.
    var kernelStartError: String? {
        guard let kernelRig, failedOps[kernelRig.id] == .starting,
            case .failed(let message)? = actions.status[Self.rigKey(kernelRig.id)]
        else { return nil }
        return message
    }

    func startKernel() async {
        if let kernelRig { await startRig(kernelRig) }
    }

    /// A main window went away. A New Rig sheet over it goes too, so New Rig isn't blocked app-wide.
    func windowClosed(_ window: UUID) {
        if frontWindow == window { frontWindow = nil }
        guard newRigWindow == window, let newRig else { return }
        newRig.close()
        self.newRig = nil
    }

    /// Selects a rig New Rig just started, once the rig list has it.
    private func rigLaunched(_ name: String) async {
        announce("Starting \(name)")
        for _ in 0..<10 {
            await refreshNow()
            if let rig = rigs.first(where: { $0.name == name }) {
                selectedRigID = rig.id
                return
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Retries the start or stop that failed. An archive or delete is never retried without asking again.
    func retry(_ summary: RigSummary) async {
        switch failedOps[summary.id] {
        case .starting?: await startRig(summary)
        case .stopping?: await stopRig(summary)
        case .archiving?, .deleting?, nil: break
        }
    }

    /// Clears a failed rig op and its message.
    func dismissFailure(_ id: RigSummary.ID) {
        failedOps[id] = nil
        actions.clear(Self.rigKey(id))
    }

    /// After each rig list refresh: a start's "is up", and results that no longer describe the rig.
    private func noteLifecycleChanges(from old: [RigSummary]) {
        for rig in rigs where awaitingUp.contains(rig.id) && rig.nodeCount > 0 && rig.runningCount == rig.nodeCount {
            awaitingUp.remove(rig.id)
            announce("\(rig.name) is up, \(rig.nodeCount) \(rig.nodeCount == 1 ? "seat" : "seats")")
        }
        var results: [RigSummary.ID: RigResult] = [:]
        for id in Set(old.map(\.id)).union(rigs.map(\.id)).union(failedOps.keys) {
            switch actions.status[Self.rigKey(id)] {
            case .succeeded?: results[id] = .succeeded
            case .failed?: results[id] = .failed(failedOps[id])
            case .running?, nil: break
            }
        }
        for id in outdatedResults(old: old, new: rigs, inFlight: Set(rigOps.keys), results: results) {
            dismissFailure(id)
        }
    }

    private func setOp(_ op: RigOp?, for id: RigSummary.ID) {
        rigOps[id] = op
        if rig?.rigID == id { rig?.op = op }
    }

    /// Why Studio wasn't ready when Start Daemon finished. The action's own status line goes once the daemon
    /// answers, well before the CLI stops waiting for Studio, so a banner shows this until Studio is ready.
    private(set) var studioNotice: String?

    func dismissStudioNotice() { studioNotice = nil }

    /// `rig daemon start`, then a fresh look once it answers.
    func startDaemon() async {
        studioNotice = nil
        guard
            let result = await actions.result(
                of: .startDaemon, key: "daemon", success: "Daemon started", allowOffline: true)
        else { return }
        await refreshNow()
        let studioReady = if case .running(let health) = daemon { health.isStudioReady } else { false }
        switch DaemonStart(result).confirmed(daemonUp: isUp, studioReady: studioReady) {
        case .studioNotReady(let message):
            studioNotice = message
            actions.succeed(message, key: "daemon")
        case .stoppedAnswering:
            actions.fail("The daemon started, then stopped answering.\nRun: rig daemon logs", key: "daemon")
        case .started: actions.succeed("Daemon started", key: "daemon")
        case .failed: break
        }
    }

    /// Reads everything now, skipping the refresh gates: health, the rig list, the person's rows and the selected rig.
    func refreshNow() async {
        await refreshHealth()
        guard isUp else { return }
        await refreshEverything()
    }

    /// The poll's reads, and `refreshNow()`'s once the daemon answers. Returns when all have finished.
    private func refreshEverything() async {
        await refreshRigs()
        await rowsForMeRefresh.now()
        await rig?.refresh()
    }

    /// Re-reads only what the event can change (`eventReach`).
    private func handle(_ event: DaemonEvent) {
        var place = EventPlace(type: event.type, payload: event.data)
        place.rigId = place.rigId ?? event.rigId
        let rig = rig
        // The rows the person sees, plus every row addressed to them, so one held on a qitem shows when it frees up.
        // rowsForMe also holds every rig's blocked rows, and most are agents' chains.
        let mine = Set(
            (RigDomain.humanQueue(rowsForMe, me: me) + rowsForMe.filter { Human.isYou($0.destination, me: me) }).map(
                \.id))
        let context = EventContext(
            rigID: rig?.rigID, rigName: rig?.rigName, seatIDs: Set(rig?.graph?.seats.map(\.id) ?? []),
            holdsRow: { rig?.item($0) != nil }, me: me, holdsRowForMe: mine.contains)
        let reach = eventReach(place, in: context)
        if reach.contains(.refreshRig) { rig?.scheduleRefresh() }
        if reach.contains(.pokeTerminals) { rig?.terminals.poke() }
        if reach.contains(.refreshRigList) { scheduleRigsRefresh() }
        if reach.contains(.refreshRowsForMe) { rowsForMeRefresh.event() }
    }

    private func scheduleRigsRefresh() {
        rigsRefresh?.cancel()
        rigsRefresh = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            // A new rig, or a new person, is a new address to read rows from. The poll reads rows after its own.
            if await refreshRigs() { rowsForMeRefresh.event() }
        }
    }

    private func refreshHealth() async {
        // daemon.json changes when the daemon restarts on another port.
        let located = locator.locate()
        if located.baseURL != endpoint.baseURL {
            endpoint = located
            client = DaemonHTTP(baseURL: located.baseURL, timeout: 3, bearer: token)
            rig?.client = client
            actions.http = client
        }
        do {
            let health = try await client.health()
            if case .unreachable = daemon { announce("Daemon reconnected") }
            daemon = .running(health)
            actions.health = health
            actions.offline = false
            if health.isStudioReady { studioNotice = nil }
        } catch {
            actions.offline = true
            if case .unreachable = daemon { return }
            // These described the daemon that just went away.
            studioNotice = nil
            if !actions.isRunning("daemon") { actions.clear("daemon") }
            if case .running = daemon { announce("Daemon stopped. Showing the last data, read-only.", urgent: true) }
            daemon = .unreachable(reason: error.userMessage, since: .now)
        }
    }

    /// The rig list and who the person is. Rows for the person are read separately, behind their own gate. True when
    /// the addresses those rows are read from changed.
    @discardableResult private func refreshRigs() async -> Bool {
        guard let rigs = try? await client.rigs() else { return false }
        let read = Set(addresses)
        await refreshIdentity()
        let old = self.rigs
        self.rigs = rigs.filter { !$0.isArchived }
        noteLifecycleChanges(from: old)
        if selectedRigID == nil || !self.rigs.contains(where: { $0.id == selectedRigID }) {
            let last = settings.reopenLastRig ? self.rigs.first { $0.name == settings.lastRigName } : nil
            selectedRigID = (last ?? self.rigs.first)?.id
            #if DEBUG
                // Before the target opens, so the log sees Type mode start.
                Task { await ResponderLog.run { self.rig?.terminals.typing ?? false } }
                await openDebugTarget()
                Task { await AccessibilityDump.run() }
            #endif
        }
        return Set(addresses) != read
    }

    /// Run only by `rowsForMeRefresh`, so two reads never overlap.
    private func refreshRowsForMe() async {
        let addresses = addresses
        let client = client
        let me = me
        let found = await withTaskGroup(of: [QItem]?.self) { group in
            for address in addresses { group.addTask { try? await client.openRows(to: address) } }
            group.addTask { try? await client.blockedRows() }
            group.addTask { try? await client.activeRows().filter { Human.isYou($0.destination, me: me) } }
            var all: [[QItem]?] = []
            for await rows in group { all.append(rows) }
            return all
        }
        // Keep what we had if any request failed, rather than flashing rows away.
        guard !found.contains(where: { $0 == nil }) else { return }
        var rows: [QItem] = []
        for row in found.compactMap(\.self).joined() where !rows.contains(where: { $0.id == row.id }) {
            rows.append(row)
        }
        #if DEBUG
            // OPENRIG_DEBUG_ASKS=<file>: made-up rows to the person (as `rig queue show --json` prints them), for the
            // Needs You window and Teach Rig without creating a real ask.
            rows = MadeUpRows.asks.merge(into: rows).rows
        #endif
        rows.sort { $0.id < $1.id }
        if rows != rowsForMe { rowsForMe = rows }
    }

    /// What waits on the person in a rig, for its sidebar row. The selected rig counts its Needs-you list; another rig
    /// counts its rows waiting on the person plus the daemon's count of seats needing attention (prompts, which the
    /// app only polls for the selected rig).
    func waiting(in summary: RigSummary) -> Waiting {
        if summary.id == selectedRigID, let rig {
            return RigDomain.waiting(rig.needsYou, me: me, rig: summary.name, stopped: stoppedRigs)
        }
        return RigDomain.waiting(
            inRig: summary.name, rowsForMe: rowsForMe, me: me, selected: rig?.rigName,
            attention: summary.attentionCount, stopped: stoppedRigs)
    }

    /// Rigs with no seat running, by name. What waits on the person there shows in grey.
    var stoppedRigs: Set<String> { stoppedRigNames(rigs) }

    /// The stopped rig whose seat waits on the person's answer to `item`; nil when that rig is running.
    func stoppedRig(of item: QItem) -> String? {
        asksFromStoppedRig(item, me: me, stopped: stoppedRigs) ? rigName(ofSession: askedBy(item, me: me)) : nil
    }

    /// Everything waiting on the person, every rig: the toolbar's Needs-you count, equal to the sidebar's sum.
    var waitingEverywhere: Waiting { rigs.map(waiting(in:)).reduce(Waiting(), +) }

    /// Other rigs with seats needing the person (their prompts aren't polled), for Needs you's per-rig groups.
    var attentionElsewhere: [(rig: String, count: Int)] {
        rigs.filter { $0.id != selectedRigID && $0.attentionCount > 0 }.map { ($0.name, $0.attentionCount) }
    }

    /// Every rig's asks of the person, for the Needs You window. Rows from rigs the daemon no longer lists drop out.
    var humanQueue: [QItem] {
        let known = Set(rigs.map(\.name))
        return RigDomain.humanQueue(rowsForMe, me: me).filter {
            rigName(ofSession: askedBy($0, me: me)).map(known.contains) ?? false
        }
    }

    /// The store for the rig an ask came from: the selected rig's own, else a new one the caller refreshes.
    func rigStore(named name: String) -> RigStore? {
        if rig?.rigName == name { return rig }
        return rigs.first { $0.name == name }.map { makeRigStore(id: $0.id, name: $0.name) }
    }

    /// Open the seat: its rig on Terminals in the main window, with the seat's tile focused. The caller brings the
    /// main window forward.
    func openSeat(session: String) {
        guard let name = rigName(ofSession: session) else { return }
        open(rigNamed: name)
        viewMode = .terminals
        Task {
            guard let store = rig, store.rigName == name else { return }
            await store.refresh()
            if let seat = store.seat(session: session) { reveal(seat: seat, in: store) }
        }
    }

    /// Shows a rig's canvas, where its seats needing attention are marked.
    func open(rigNamed name: String) {
        guard let target = rigs.first(where: { $0.name == name }) else { return }
        selectedRigID = target.id
        viewMode = .canvas
    }

    /// Shows a row from another rig: selects that rig, opens its queue board and the row.
    func open(_ item: QItem) {
        guard let name = rigName(ofSession: item.source), let target = rigs.first(where: { $0.name == name }) else {
            return
        }
        // Before the switch, which restores the queue's remembered inspector state.
        inspectorByMode[.queue] = true
        selectedRigID = target.id
        viewMode = .queue
        selection.select(qitem: item.id)
        // Already on the queue board: the switch restores nothing.
        inspectorRequests += 1
    }

    /// Registering a person (`rig gateway human add … --default`) takes effect without a relaunch.
    private func refreshIdentity() async {
        guard let gateway = try? await client.participants() else { return }
        self.gateway = gateway
        applyIdentity()
    }

    /// Re-reads Settings › General › Act as.
    func applyIdentity() {
        let picked = settings.actAs.flatMap { people.contains($0) || Human.unnamed.contains($0) ? $0 : nil }
        let address = picked ?? Human.address(in: gateway)
        guard address != me else { return }
        me = address
        actions.act(as: address)
        rig?.me = address
    }

    #if DEBUG
        /// OPENRIG_DEBUG_OPEN="<rig>[/<canvas|queue|terminals>][/<session or qitem id>][/typing][/history]" opens that view at launch,
        /// for screenshots when the UI can't be clicked (a locked screen, CI).
        private func openDebugTarget() async {
            // OPENRIG_DEBUG_APPEARANCE=dark|light overrides the system appearance.
            switch ProcessInfo.processInfo.environment["OPENRIG_DEBUG_APPEARANCE"] {
            case "dark"?: NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light"?: NSApp.appearance = NSAppearance(named: .aqua)
            default: break
            }
            // OPENRIG_DEBUG_SIZE="<width>x<height>[,<width>x<height>…]" resizes the window once launch has settled,
            // as a person would, then to each later size 3 s apart.
            if let window = NSApp.windows.first(where: \.isVisible) {
                for spec in (ProcessInfo.processInfo.environment["OPENRIG_DEBUG_SIZE"] ?? "").split(separator: ",") {
                    let size = spec.split(separator: "x")
                    guard size.count == 2, let w = Double(size[0]), let h = Double(size[1]) else { continue }
                    try? await Task.sleep(for: .seconds(3))
                    window.setFrame(NSRect(x: 0, y: 0, width: w, height: h), display: true)
                }
            }
            if ProcessInfo.processInfo.environment["OPENRIG_DEBUG_SETTINGS"] != nil {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
            // OPENRIG_DEBUG_NEWRIG=<folder> opens New Rig with that project folder.
            if let folder = ProcessInfo.processInfo.environment["OPENRIG_DEBUG_NEWRIG"] {
                showNewRig(folder: URL(filePath: folder))
            }
            // OPENRIG_DEBUG_STUDIO=<file> shows the banner for a `rig daemon start` that exited 1 with that stderr.
            if let file = ProcessInfo.processInfo.environment["OPENRIG_DEBUG_STUDIO"],
                let stderr = try? String(contentsOfFile: file, encoding: .utf8),
                case .studioNotReady(let message) = DaemonStart(CLIResult(status: 1, stdout: "", stderr: stderr))
            {
                studioNotice = message
            }
            guard let spec = ProcessInfo.processInfo.environment["OPENRIG_DEBUG_OPEN"] else { return }
            let parts = spec.split(separator: "/").map(String.init)
            guard let rig = rigs.first(where: { $0.name == parts.first }) else { return }
            selectedRigID = rig.id
            if parts.count > 1, let mode = ViewMode(rawValue: parts[1]) { viewMode = mode }
            guard parts.count > 2, let store = self.rig else { return }
            await store.refresh()
            if let seat = store.seat(session: parts[2]) {
                selection.select(seat: seat, in: store)
                if viewMode == .terminals {
                    store.terminals.focus(seat)
                    store.terminals.typing = parts.count > 3 && parts[3] == "typing"
                    // OPENRIG_DEBUG_TYPING_OFF=<ms> ends Type mode that long after it starts, as Esc would, to
                    // check a quick on/off inside the tile's crossfade.
                    if store.terminals.typing,
                        let ms = ProcessInfo.processInfo.environment["OPENRIG_DEBUG_TYPING_OFF"].flatMap(Int.init)
                    {
                        try? await Task.sleep(for: .milliseconds(ms))
                        store.terminals.typing = false
                    }
                    // A scroll up over the focused tile, as a person would.
                    if parts.last == "history" {
                        try? await Task.sleep(for: .seconds(2))
                        store.terminals.showHistory(seat)
                    }
                }
            } else if !parts[2].contains("@") {
                // Selected even when not held (closed, or another rig's): the rig store reads a selected row by id.
                selection.select(qitem: parts[2])
            }
        }
    #endif
}

/// Runs `work` one at a time, as a `RefreshGate` allows: events wait for the gate, `now()` skips its gap.
@MainActor
private final class GatedRefresh {
    var work: () async -> Void = {}
    private var gate = RefreshGate()
    private var driver: Task<Void, Never>?
    /// The driver's sleep until the gate opens; cancelled when a new request may move the start earlier.
    private var wait: Task<Void, Never>?
    /// Callers of `now()` waiting for a run that starts after their request.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func event() { ask(.event) }

    /// Returns once a run that started after this call has finished.
    func now() async {
        await withCheckedContinuation { waiter in
            waiters.append(waiter)
            ask(.now)
        }
    }

    private func ask(_ request: RefreshGate.Request) {
        gate.request(request, at: .now)
        wait?.cancel()
        if driver == nil { driver = Task { await drive() } }
    }

    private func drive() async {
        while let due = gate.nextStart {
            if due > .now {
                let sleep = Task { _ = try? await Task.sleep(until: due, clock: .continuous) }
                wait = sleep
                await sleep.value
                wait = nil
                continue
            }
            guard gate.start(at: .now) else { continue }
            let served = waiters
            waiters = []
            await work()
            gate.finish()
            served.forEach { $0.resume() }
        }
        driver = nil
    }
}

extension DaemonError {
    var userMessage: String {
        switch self {
        case .unreachable(let message): message
        case .http(let status, let path): "HTTP \(status) from \(path)"
        case .decoding(let path, _): "Unexpected response from \(path)"
        case .refused(_, let message): message
        }
    }
}

#if DEBUG
    extension String {
        fileprivate func appendLine(to path: String) throws {
            if let handle = FileHandle(forWritingAtPath: path) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(utf8))
            } else {
                try write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
    }
#endif
