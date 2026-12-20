import Foundation

#if os(macOS)
    /// How a finished `rig daemon start` went.
    public enum DaemonStart: Equatable, Sendable {
        case started
        /// The daemon is up, but Studio isn't: what to tell the person.
        case studioNotReady(String)
        /// The daemon died while the CLI waited for Studio.
        case stoppedAnswering
        case failed

        /// From 0.8.0 the CLI waits up to two minutes for Studio, then exits 1 with the daemon running. It prints
        /// the Studio line only after the daemon has started (`dist/commands/daemon.js`).
        public init(_ result: CLIResult) {
            if result.succeeded {
                self = .started
                return
            }
            guard let line = result.stderr.range(of: "Core is running, but Studio ") else {
                self = .failed
                return
            }
            var said = String(result.stderr[line.upperBound...])
            if let end = said.range(of: "Core remains available.", options: .backwards) {
                said = String(said[..<end.lowerBound])
            }
            var command = ""
            if let run = said.range(of: "\nRun: ", options: .backwards) {
                command = said[run.lowerBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                said = String(said[..<run.lowerBound])
            }
            said = said.trimmingCharacters(in: CharacterSet(charactersIn: ";").union(.whitespacesAndNewlines))
            if let pointer = said.range(of: " See the daemon log for its result", options: [.anchored, .backwards]) {
                said = String(said[..<pointer.lowerBound])
                command = "Run: rig daemon logs"
            }
            if said.count > 400 { said = said.prefix(400) + "…" }
            self = .studioNotReady("Daemon started, but Studio \(said)" + (command.isEmpty ? "" : "\n\(command)"))
        }

        /// The outcome once health has been read again. The CLI prints the Studio line for a daemon that died during
        /// the wait too, so only that read tells them apart. Studio can also get ready just after the CLI gives up.
        public func confirmed(daemonUp: Bool, studioReady: Bool) -> DaemonStart {
            guard case .studioNotReady = self else { return self }
            if !daemonUp { return .stoppedAnswering }
            return studioReady ? .started : self
        }
    }
#endif
