import AppKit
import RigDomain
import SwiftUI

/// What the menu bar can do in the frontmost main window; each view publishes its part as a focused scene value.
struct WindowActions {
    var queueTask: (() -> Void)?
    var needsYou: () -> Void
    var goTo: () -> Void
    /// Nil when the selected rig has nothing running, or a start or stop is in flight.
    var stopRig: (() -> Void)?
    /// Nil unless the selected rig is stopped with nothing in flight and the daemon is up. Each opens the window's
    /// confirmation.
    var archiveRig: (() -> Void)?
    var deleteRig: (() -> Void)?
    /// Opens New Rig over this window.
    var newRig: () -> Void
}

struct CanvasZoomActions {
    var zoomIn: () -> Void
    var zoomOut: () -> Void
    var fit: () -> Void
}

/// The Terminals view's keys. Its key monitor sees ⌘] ⌘[ ⌘T first; these items make them findable and clickable.
struct TerminalActions {
    var next: () -> Void
    var previous: () -> Void
    /// Nil when no tile has focus.
    var toggleTyping: (() -> Void)?
    var typing: Bool
}

extension FocusedValues {
    @Entry var windowActions: WindowActions?
    @Entry var canvasZoom: CanvasZoomActions?
    @Entry var terminalActions: TerminalActions?
}

extension EnvironmentValues {
    /// The main window a view is in, for actions that open a sheet over it.
    @Entry var mainWindowID: UUID?
}

struct OpenRigCommands: Commands {
    let store: AppStore
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.windowActions) private var window
    @FocusedValue(\.canvasZoom) private var zoom
    @FocusedValue(\.terminalActions) private var terminal

    var body: some Commands {
        SidebarCommands()
        ToolbarCommands()
        InspectorCommands()
        // ⌘N queues a task, as the toolbar says; a second window is the rarer need.
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: OpenRigApp.mainWindow) }
                .keyboardShortcut("n", modifiers: [.command, .option])
        }
        // No help book: the docs live on the web.
        CommandGroup(replacing: .help) {
            Button("OpenRig Help") { NSWorkspace.shared.open(URL(string: "https://openrig.dev")!) }
                .keyboardShortcut("?", modifiers: .command)
        }
        CommandMenu("Rig") {
            Button("Queue Task…") { window?.queueTask?() }
                .keyboardShortcut("n")
                .disabled(window?.queueTask == nil)
            Button("Needs You…") { window?.needsYou() }
                .keyboardShortcut("j")
                .disabled(window == nil)
            Button("Needs You Queue") { openWindow(id: NeedsYouWindow.id) }
                .keyboardShortcut("j", modifiers: [.command, .shift])
            Button("Go to…") { window?.goTo() }
                .keyboardShortcut("k")
                .disabled(window == nil)
            Divider()
            Button("New Rig…") {
                if let window { window.newRig() } else { store.showNewRig() }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            // With no main window there is nothing to show the sheet over.
            .disabled(!store.isUp || store.newRig != nil || (window == nil && store.frontWindow == nil))
            Button("Start Rig") {
                if let rig = store.selectedRig { Task { await store.startRig(rig) } }
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(!canStart)
            // Opens this window's confirmation, which names who is mid-turn.
            Button("Stop Rig…") { window?.stopRig?() }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(window?.stopRig == nil)
            Button("Archive Rig…") { window?.archiveRig?() }
                .disabled(window?.archiveRig == nil)
            Button("Delete Rig…", role: .destructive) { window?.deleteRig?() }
                .disabled(window?.deleteRig == nil)
            Divider()
            Button("Refresh") { Task { await store.refreshNow() } }
                .keyboardShortcut("r")
            Button("Start Daemon") { Task { await store.startDaemon() } }
                .disabled(!store.isUnreachable || !store.canStartDaemon || store.actions.isRunning("daemon"))
        }
        CommandGroup(before: .toolbar) {
            ForEach(Array(ViewMode.allCases.enumerated()), id: \.element) { index, mode in
                // Menu items are title case ("Queue Board"); the picker keeps the design's "Queue board".
                Button(mode.title.capitalized) { store.viewMode = mode }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                    .disabled(sheetInFront)
            }
            Divider()
            Button("Zoom In") { zoom?.zoomIn() }
                .keyboardShortcut("=")
                .disabled(zoom == nil || sheetInFront)
            Button("Zoom Out") { zoom?.zoomOut() }
                .keyboardShortcut("-")
                .disabled(zoom == nil || sheetInFront)
            Button("Zoom to Fit") { zoom?.fit() }
                .keyboardShortcut("0")
                .disabled(zoom == nil || sheetInFront)
            Divider()
            Button("Next Tile") { terminal?.next() }
                .keyboardShortcut("]")
                .disabled(terminal == nil || sheetInFront)
            Button("Previous Tile") { terminal?.previous() }
                .keyboardShortcut("[")
                .disabled(terminal == nil || sheetInFront)
            Button(terminal?.typing == true ? "Stop Typing" : "Type into Terminal") { terminal?.toggleTyping?() }
                .keyboardShortcut("t")
                .disabled(terminal?.toggleTyping == nil || sheetInFront)
            Divider()
            Button("Search Queue") {
                store.viewMode = .queue
                store.wantsSearch = true
            }
            .keyboardShortcut("f")
            // With no rig there's no board to focus, and the request would linger for a later visit.
            .disabled(store.rig == nil || sheetInFront)
        }
    }

    /// New Rig's sheet is over the front main window: its view, zoom and tile commands would act behind the sheet.
    private var sheetInFront: Bool { store.newRig != nil && store.newRigWindow == store.frontWindow }

    private var canStart: Bool {
        guard !sheetInFront, let rig = store.selectedRig, store.isUp, store.rigOps[rig.id] == nil else { return false }
        return isStopped(rig)
    }
}
