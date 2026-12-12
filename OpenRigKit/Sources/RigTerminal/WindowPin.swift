import Foundation

/// Sizes one seat's tmux window to the typing tile, so the agent in it redraws to fit, and gives the window back
/// after. It takes part in OpenRig's window pin (the daemon's `terminal/window-pin.js`): `@openrig-window-size-prior`
/// on the window holds the window's own `window-size` from before any pin ("inherit" for none), then the live holders
/// (`<pid>.<n>`). While the record is set, OpenRig's focus hooks leave the window's size alone, and the last holder to
/// let go gives the window back. A holder whose process is gone counts as gone, so a crash leaves a record the next
/// holder takes over.
///
/// The give-back restores the window's own `window-size` and, when that was `manual` (OpenRig's 80x24 pin), its size
/// from before this pin. Only the typed-into window is ever pinned; the attached client keeps `ignore-size`. A run
/// that was killed while typing can't give back; the next launch does (`giveBackAbandoned`).
public actor WindowPin {
    public static let option = "@openrig-window-size-prior"
    /// This app's note of the window's size before its pin ("WxH"), so a pin a crash left behind can be given back.
    public static let sizeOption = "@openrig-app-pin-size"
    private static let inherited = "inherit"
    nonisolated private static let counter = Counter()

    let tmux: Tmux
    /// This pin's name in the record.
    public nonisolated let holder: String
    private var held: Held?
    private var requested: (cols: Int, rows: Int)?

    private struct Held {
        var session: String
        var window: String
        var width: Int
        var height: Int
    }

    public init(tmux: Tmux, holder: String? = nil) {
        self.tmux = tmux
        self.holder = holder ?? "\(getpid()).\(Self.counter.next())"
    }

    /// The last step queued; each step waits for it. An actor runs other calls at every await, so without this a
    /// release arriving while a pin is still being taken would find nothing held, and the pin would then stay.
    private var tail: Task<Void, Never>?

    /// The session whose window this pin holds, if any.
    public var session: String? { held?.session }

    /// Pins `session`'s window (letting go of another window first) and sizes it to `cols` x `rows`.
    public func size(session: String, cols: Int, rows: Int) async {
        await serially { await $0.sizeNow(session: session, cols: cols, rows: rows) }
    }

    /// Lets go. As the last live holder, gives the window its own sizing back.
    public func release() async {
        await serially { await $0.releaseNow() }
    }

    /// Runs `step` after every step called before it, in call order.
    private func serially(_ step: @escaping @Sendable (WindowPin) async -> Void) async {
        let previous = tail
        let next = Task {
            await previous?.value
            await step(self)
        }
        tail = next
        await next.value
    }

    private func sizeNow(session: String, cols: Int, rows: Int) async {
        guard cols > 0, rows > 0 else { return }
        if let held, held.session != session { await releaseNow() }
        if held == nil {
            guard let taken = await take(session: session) else { return }
            held = taken
            requested = nil
        }
        guard let held, requested.map({ $0 != (cols, rows) }) ?? true else { return }
        requested = (cols, rows)
        _ = try? await tmux.run(["resize-window", "-t", held.window, "-x", String(cols), "-y", String(rows)])
    }

    private func releaseNow() async {
        guard let held else { return }
        self.held = nil
        requested = nil
        guard let record = await readRecord(held.window), record.holders.contains(holder) else { return }
        let others = record.holders.filter { $0 != holder && Self.isLive($0) }
        if !others.isEmpty {
            _ = try? await tmux.run([
                "set-option", "-w", "-t", held.window, Self.option, Self.record(record.prior, others),
            ])
            return
        }
        await Self.giveBack(
            tmux: tmux, window: held.window, prior: record.prior, width: held.width, height: held.height)
    }

    /// Gives back the windows an earlier run of this app pinned and never let go of (it was killed or crashed):
    /// those with this app's size note whose holders are all gone. Pins of OpenRig's own are left to OpenRig.
    public static func giveBackAbandoned(tmux: Tmux) async {
        guard
            let output = try? await tmux.run([
                "list-windows", "-a", "-F", "#{window_id}\t#{\(option)}\t#{\(sizeOption)}",
            ])
        else { return }
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, let size = parseSize(fields[2]) else { continue }
            if let record = parse(fields[1]) {
                guard !record.holders.contains(where: isLive) else { continue }
                await giveBack(
                    tmux: tmux, window: fields[0], prior: record.prior, width: size.width, height: size.height)
            } else {
                _ = try? await tmux.run(["set-option", "-wu", "-t", fields[0], sizeOption])
            }
        }
    }

    /// The window's own `window-size` back, and its size from before the pin when that was `manual`; then the
    /// record and the size note go.
    private static func giveBack(tmux: Tmux, window: String, prior: String?, width: Int, height: Int) async {
        if let prior {
            _ = try? await tmux.run(["set-option", "-w", "-t", window, "window-size", prior])
            if prior == "manual" {
                _ = try? await tmux.run(["resize-window", "-t", window, "-x", String(width), "-y", String(height)])
            }
        } else {
            _ = try? await tmux.run(["set-option", "-wu", "-t", window, "window-size"])
        }
        _ = try? await tmux.run(["set-option", "-wu", "-t", window, option])
        _ = try? await tmux.run(["set-option", "-wu", "-t", window, sizeOption])
    }

    static func parseSize(_ value: String) -> (width: Int, height: Int)? {
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "x")
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]), width > 0, height > 0 else {
            return nil
        }
        return (width, height)
    }

    /// Records this holder on the session's current window, keeping the window's own sizing as the prior.
    private func take(session: String) async -> Held? {
        guard
            let line = try? await tmux.run([
                "display-message", "-p", "-t", "=\(session):",
                "#{window_id} #{window_width} #{window_height} #{\(Self.sizeOption)}",
            ]),
            case let fields = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init),
            fields.count == 4,
            let width = Int(fields[1]), let height = Int(fields[2])
        else { return nil }
        let window = fields[0]
        // A note left by an earlier run that was killed while typing is the window's size from before that pin.
        let before = Self.parseSize(fields[3]) ?? (width, height)
        // Empty when the window has no value of its own: it inherits.
        guard let own = try? await tmux.run(["show-options", "-wqv", "-t", window, "window-size"]) else { return nil }
        let live = own.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = await readRecord(window)
        let prior: String?
        let holders: [String]
        if live == "manual", let record {
            prior = record.prior
            holders = record.holders.filter(Self.isLive)
        } else {
            prior = live.isEmpty ? nil : live
            holders = []
        }
        guard
            (try? await tmux.run([
                "set-option", "-w", "-t", window, Self.option, Self.record(prior, holders + [holder]),
            ])) != nil,
            (try? await tmux.run([
                "set-option", "-w", "-t", window, Self.sizeOption, "\(before.width)x\(before.height)",
            ])) != nil
        else { return nil }
        return Held(session: session, window: window, width: before.width, height: before.height)
    }

    private func readRecord(_ window: String) async -> (prior: String?, holders: [String])? {
        guard let value = try? await tmux.run(["show-options", "-wqv", "-t", window, Self.option]) else { return nil }
        return Self.parse(value)
    }

    static func parse(_ value: String) -> (prior: String?, holders: [String])? {
        let parts = value.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = parts.first else { return nil }
        return (first == inherited ? nil : first, Array(parts.dropFirst()))
    }

    static func record(_ prior: String?, _ holders: [String]) -> String {
        ([prior ?? inherited] + holders).joined(separator: " ")
    }

    /// A holder is live while its process runs (EPERM: running, as another user).
    static func isLive(_ holder: String) -> Bool {
        guard let pid = holder.split(separator: ".").first.flatMap({ Int32($0) }), pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int {
            lock.withLock {
                value += 1
                return value
            }
        }
    }
}
