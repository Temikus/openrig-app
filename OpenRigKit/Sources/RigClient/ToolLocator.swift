import Foundation
import Synchronization

// Mac only: it runs tools with Process.
#if os(macOS)
    /// Where a command-line tool was found, and whether the person picked it.
    public struct ToolLocation: Sendable, Equatable {
        public var url: URL
        public var chosen: Bool

        public init(url: URL, chosen: Bool) {
            self.url = url
            self.chosen = chosen
        }
    }

    /// Finds `rig`, `tmux` and `node` for an app opened from the Dock, which doesn't get the shell's PATH.
    public enum ToolLocator {
        /// The person's pick when there is one, else the first executable in `searchPaths`. A pick that is no longer
        /// executable gives nil rather than another install, so Settings can say the chosen file is missing.
        public static func resolve(
            override: URL?, searchPaths: [String], fileManager: FileManager = .default
        ) -> ToolLocation? {
            if let override {
                return fileManager.isExecutableFile(atPath: override.path)
                    ? ToolLocation(url: override, chosen: true) : nil
            }
            return searchPaths.first { fileManager.isExecutableFile(atPath: $0) }
                .map { ToolLocation(url: URL(filePath: $0), chosen: false) }
        }

        /// Where to look for `name`: each folder on the shell's PATH first, then the usual install places (`fallback`).
        public static func searchPaths(for name: String, shellPath: [String], fallback: [String]) -> [String] {
            var seen = Set<String>()
            return (shellPath.map { URL(filePath: $0).appending(path: name).path } + fallback)
                .filter { seen.insert($0).inserted }
        }

        /// The tool's version: the first word of its output that starts with a digit or "v<digit>" ("tmux 3.5a" gives
        /// "3.5a", "0.7.11 (6c8a6963)" gives "0.7.11"). tmux takes `-V`. Nil when it doesn't run or answer in `timeout`.
        /// `path` goes before the usual places on its PATH, so a `rig` from nvm finds its node.
        public static func version(
            of executable: URL, flag: String = "--version", path: [String] = [], timeout: Duration = .seconds(2)
        ) async -> String? {
            guard let output = await output(of: executable, arguments: [flag], path: path, timeout: timeout) else {
                return nil
            }
            let words = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isWhitespace)
            return words.first { $0.wholeMatch(of: /v?\d[\w.\-]*/) != nil }.map(String.init)
        }

        /// What the tool prints to stdout for `arguments`. Nil when it doesn't run, fails, or doesn't finish in
        /// `timeout`.
        public static func output(
            of executable: URL, arguments: [String], path: [String] = [], timeout: Duration = .seconds(2)
        ) async -> Data? {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let searched = path + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            process.environment = ["PATH": searched.joined(separator: ":"), "NO_COLOR": "1", "HOME": NSHomeDirectory()]
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            let output = PipeOutput(reading: out)
            defer { out.fileHandleForReading.readabilityHandler = nil }
            do { try process.run() } catch { return nil }

            // The deadline covers the read too: a child ignoring SIGTERM, or a background job it left holding stdout,
            // would otherwise keep the pipe open past it. A cancelled caller stops it at once.
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if !process.isRunning, output.closed { return process.terminationStatus == 0 ? output.data : nil }
                do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
            }
            await stop(process)
            return nil
        }

        /// SIGTERM, then SIGKILL after a short grace. `Process` starts the child in its own process group, so
        /// whatever it started goes too.
        static func stop(_ process: Process) async {
            let pid = process.processIdentifier
            if process.isRunning {
                process.terminate()
                let grace = ContinuousClock.now + .milliseconds(200)
                // Cancelled, the sleep throws at once: skip the grace rather than spin.
                while process.isRunning, ContinuousClock.now < grace {
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
                }
                if process.isRunning { kill(pid, SIGKILL) }
            }
            _ = kill(-pid, SIGKILL)
        }
    }

    /// A child's stdout, gathered as it arrives, so a reader can stop at a deadline instead of waiting for the pipe
    /// to close. The caller clears the pipe's readability handler when done.
    final class PipeOutput: Sendable {
        private let state = Mutex<(data: Data, closed: Bool)>((Data(), false))
        var data: Data { state.withLock { $0.data } }
        var text: String { String(decoding: data, as: UTF8.self) }
        var closed: Bool { state.withLock { $0.closed } }

        init(reading pipe: Pipe) {
            pipe.fileHandleForReading.readabilityHandler = { [self] handle in
                let chunk = handle.availableData
                state.withLock { if chunk.isEmpty { $0.closed = true } else { $0.data.append(chunk) } }
                if chunk.isEmpty { handle.readabilityHandler = nil }
            }
        }
    }
#endif
