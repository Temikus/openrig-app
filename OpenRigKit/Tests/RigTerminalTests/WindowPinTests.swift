import Foundation
import Testing

@testable import RigTerminal

@Suite struct WindowPinRecordTests {
    @Test func recordRoundTrips() throws {
        #expect(WindowPin.record(nil, ["12.1"]) == "inherit 12.1")
        #expect(WindowPin.record("manual", ["12.1", "13.2"]) == "manual 12.1 13.2")
        let parsed = try #require(WindowPin.parse("manual 12.1 13.2\n"))
        #expect(parsed.prior == "manual" && parsed.holders == ["12.1", "13.2"])
        #expect(try #require(WindowPin.parse("inherit")).prior == nil)
        #expect(WindowPin.parse("") == nil)
    }

    @Test func aHolderIsLiveWhileItsProcessRuns() {
        #expect(WindowPin.isLive("\(getpid()).1"))
        #expect(!WindowPin.isLive("999999.1"))
        #expect(!WindowPin.isLive("garbage"))
    }
}

/// Runs against a throwaway tmux server on a private socket, never the user's.
@Suite(
    .serialized,
    .enabled("needs tmux") { Tmux.searchPaths.contains { FileManager.default.isExecutableFile(atPath: $0) } })
struct WindowPinIntegrationTests {
    let tmux: Tmux
    let dir: URL

    init() async throws {
        dir = URL(filePath: "/tmp").appending(path: "openrig-pin-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = try #require(Tmux.searchPaths.first { FileManager.default.isExecutableFile(atPath: $0) })
        tmux = Tmux(executable: URL(filePath: path), socketPath: dir.appending(path: "s").path())
        try await tmux.run([
            "-f", "/dev/null", "new-session", "-d", "-s", "seat@test", "-x", "80", "-y", "24", "sleep 600",
        ])
    }

    func cleanUp() async {
        _ = try? await tmux.run(["kill-server"])
        try? FileManager.default.removeItem(at: dir)
    }

    func window(_ format: String) async throws -> String {
        try await tmux.run(["display-message", "-p", "-t", "=seat@test:", format])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func ownWindowSize() async throws -> String {
        try await tmux.run(["show-options", "-wqv", "-t", "=seat@test:", "window-size"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func record() async throws -> String {
        try await tmux.run(["show-options", "-wqv", "-t", "=seat@test:", WindowPin.option])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// OpenRig's seats: `window-size manual` at 80x24. Typing sizes the window; letting go puts back both.
    @Test func aPinnedWindowGetsItsSizeAndManualBack() async throws {
        try await tmux.run(["set-option", "-w", "-t", "=seat@test:", "window-size", "manual"])
        let pin = WindowPin(tmux: tmux, holder: "\(getpid()).1")

        await pin.size(session: "seat@test", cols: 120, rows: 40)
        #expect(try await window("#{window_width}x#{window_height}") == "120x40")
        #expect(try await record() == "manual \(getpid()).1")

        await pin.size(session: "seat@test", cols: 100, rows: 30)
        #expect(try await window("#{window_width}x#{window_height}") == "100x30", "follows the tile")

        await pin.release()
        #expect(try await window("#{window_width}x#{window_height}") == "80x24")
        #expect(try await ownWindowSize() == "manual")
        #expect(try await record() == "", "the record is dropped")
        let note = try await tmux.run(["show-options", "-wqv", "-t", "=seat@test:", WindowPin.sizeOption])
        #expect(note.trimmingCharacters(in: .whitespacesAndNewlines) == "", "and the size note")
        await cleanUp()
    }

    @Test func aWindowWithNoSizeOfItsOwnInheritsAgainAfter() async throws {
        #expect(try await ownWindowSize() == "")
        let pin = WindowPin(tmux: tmux, holder: "\(getpid()).2")
        await pin.size(session: "seat@test", cols: 120, rows: 40)
        #expect(try await record() == "inherit \(getpid()).2")
        await pin.release()
        #expect(try await ownWindowSize() == "", "no window-size of its own, as before")
        #expect(try await record() == "")
        await cleanUp()
    }

    /// Another live holder (here, the daemon's web terminal) keeps the window pinned; only this holder is dropped.
    @Test func anotherLiveHolderKeepsThePin() async throws {
        try await tmux.run(["set-option", "-w", "-t", "=seat@test:", "window-size", "manual"])
        let other = "\(getppid()).7"
        try await tmux.run(["set-option", "-w", "-t", "=seat@test:", WindowPin.option, "inherit \(other)"])
        let pin = WindowPin(tmux: tmux, holder: "\(getpid()).3")
        await pin.size(session: "seat@test", cols: 120, rows: 40)
        #expect(try await record() == "inherit \(other) \(getpid()).3", "the prior from the earlier pin is kept")
        await pin.release()
        #expect(try await record() == "inherit \(other)")
        #expect(try await ownWindowSize() == "manual", "still pinned by the other holder")
        await cleanUp()
    }

    /// Regression: a release called while the pin was still being taken found nothing held, and the pin stayed.
    @Test func aReleaseDuringATakeStillGivesBack() async throws {
        try await tmux.run(["set-option", "-w", "-t", "=seat@test:", "window-size", "manual"])
        for i in 1...5 {
            let pin = WindowPin(tmux: tmux, holder: "\(getpid()).\(10 + i)")
            let sizing = Task { await pin.size(session: "seat@test", cols: 120, rows: 40) }
            try await Task.sleep(for: .milliseconds(5))
            await pin.release()
            await sizing.value
            #expect(try await window("#{window_width}x#{window_height}") == "80x24", "trial \(i)")
            #expect(try await record() == "", "trial \(i)")
            #expect(await pin.session == nil, "trial \(i)")
        }
        await cleanUp()
    }

    /// A run killed while typing leaves its pin; the next launch gives back its windows, and no one else's.
    @Test func aKilledRunsPinIsGivenBackAtLaunch() async throws {
        try await tmux.run(["set-option", "-w", "-t", "=seat@test:", "window-size", "manual"])
        try await tmux.run([
            "-f", "/dev/null", "new-session", "-d", "-s", "other@test", "-x", "80", "-y", "24", "sleep 600",
        ])
        let pin = WindowPin(tmux: tmux, holder: "999999.1")  // as if its process had gone
        await pin.size(session: "seat@test", cols: 120, rows: 40)
        // OpenRig's own pin, also from a gone process, without this app's size note: left alone.
        try await tmux.run(["set-option", "-w", "-t", "=other@test:", WindowPin.option, "inherit 999998.1"])

        await WindowPin.giveBackAbandoned(tmux: tmux)
        #expect(try await window("#{window_width}x#{window_height}") == "80x24")
        #expect(try await ownWindowSize() == "manual")
        #expect(try await record() == "")
        let other = try await tmux.run(["show-options", "-wqv", "-t", "=other@test:", WindowPin.option])
        #expect(other.trimmingCharacters(in: .whitespacesAndNewlines) == "inherit 999998.1")
        await cleanUp()
    }

    /// A live holder's pin is never given back from under it.
    @Test func aLivePinIsNotGivenBackAtLaunch() async throws {
        let pin = WindowPin(tmux: tmux, holder: "\(getpid()).5")
        await pin.size(session: "seat@test", cols: 120, rows: 40)
        await WindowPin.giveBackAbandoned(tmux: tmux)
        #expect(try await window("#{window_width}x#{window_height}") == "120x40")
        await pin.release()
        await cleanUp()
    }

    /// A holder left behind by a crash is not live: its record is taken over, and given back on release.
    @Test func aDeadHoldersRecordIsTakenOver() async throws {
        try await tmux.run(["set-option", "-w", "-t", "=seat@test:", "window-size", "manual"])
        try await tmux.run(["set-option", "-w", "-t", "=seat@test:", WindowPin.option, "inherit 999999.1"])
        let pin = WindowPin(tmux: tmux, holder: "\(getpid()).4")
        await pin.size(session: "seat@test", cols: 120, rows: 40)
        #expect(try await record() == "inherit \(getpid()).4")
        await pin.release()
        #expect(try await ownWindowSize() == "", "the crashed pin's prior: inherited")
        #expect(try await record() == "")
        await cleanUp()
    }
}
