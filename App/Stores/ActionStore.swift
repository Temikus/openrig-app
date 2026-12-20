import Foundation
import Observation
import RigClient
import RigModel
import os

/// Runs `rig` commands for the UI and keeps each control's last outcome, shown next to that control.
/// Results reach the views through the event stream; nothing here refreshes state by hand.
@MainActor @Observable
final class ActionStore {
    enum Status: Equatable {
        case running
        case succeeded(String)
        case failed(String)
    }

    private(set) var cli: RigCLI?
    /// For the one write the CLI can't make: answering a decision's questions.
    var http: DaemonHTTP?
    /// The daemon's last health read, for its version.
    var health: DaemonHealth?
    /// Who the app acts as, for the CLI and the HTTP answer alike.
    private(set) var actor = Human.session
    private(set) var status: [String: Status] = [:] {
        // Results show next to their control, which VoiceOver may not be on; say them too.
        didSet {
            for (key, value) in status where oldValue[key] != value {
                switch value {
                case .succeeded(let message):
                    AppLog.action(key, "succeeded:", message)
                    announce(message)
                case .failed(let message):
                    AppLog.action(key, "failed:", message, level: .error)
                    announce("Failed: \(message)", urgent: true)
                case .running: AppLog.action(key, "running")
                }
            }
        }
    }
    /// Set while the daemon is unreachable: writes would fail, so their buttons disable.
    var offline = false
    /// Text typed into composers and forms, by "<action key>|<field>". It outlives the popover, panel or tile that
    /// showed it and goes when that action succeeds.
    var drafts: [String: String] = [:]
    /// The For You panel's picks, Tell and what already went out, by its key; they go with the drafts.
    var answers = AnswerDrafts()

    func clearDrafts(for key: String) {
        drafts = drafts.filter { !$0.key.hasPrefix(key + "|") }
        answers.clear(key)
    }

    init(cli: RigCLI? = nil) {
        self.cli = cli
    }

    /// Swaps in a CLI built from Settings, keeping who the app acts as.
    func use(_ cli: RigCLI?) {
        self.cli = cli
        self.cli?.actor = actor
    }

    /// Stamps later writes with `session` as the actor.
    func act(as session: String) {
        actor = session
        cli?.actor = session
    }

    /// Whether the daemon can take `answers`. When it can't, says why under `key`.
    func canSend(_ answers: QuestionAnswers, on item: QItem, key: String) -> Bool {
        guard let refusal = answers.refusal(for: item, by: health) else { return true }
        fail(refusal, key: key)
        return false
    }

    /// Records one answer on a decision through the daemon's HTTP API, under `key` like `perform`.
    @discardableResult
    func answer(_ answer: AskAnswer, on id: QItem.ID, key: String, success: String) async -> Bool {
        if MadeUpRows.isMadeUp(id) {
            status[key] = .failed(Self.madeUp)
            return false
        }
        if offline {
            status[key] = .failed("The daemon isn't running. Start it from the sidebar, then try again.")
            return false
        }
        guard let http else {
            status[key] = .failed("Not connected to the daemon yet.")
            return false
        }
        // A result stays until the next action starts, so nobody misses it by looking away (no timeout).
        status = status.filter { if case .succeeded = $0.value { false } else { true } }
        status[key] = .running
        do {
            try await http.answer(qitem: id, answer, as: actor)
            status[key] = .succeeded(success)
            return true
        } catch {
            status[key] = .failed(error.userMessage)
            return false
        }
    }

    static let madeUp = "A made-up row (OPENRIG_DEBUG_ROW or _ASKS): nothing is sent or changed."

    func isRunning(_ key: String) -> Bool { status[key] == .running }

    /// Runs `action`, recording the outcome under `key` (one key per control). Returns true on success.
    @discardableResult
    func perform(_ action: RigAction, key: String, success: String = "Done", allowOffline: Bool = false) async -> Bool {
        await result(of: action, key: key, success: success, allowOffline: allowOffline) != nil
    }

    /// `perform`, returning what the CLI printed when it succeeded: nil when it failed or was refused.
    /// A `.startDaemon` whose Studio isn't ready returns its result with the status left running: the caller records
    /// the outcome, as `AppStore.startDaemon` does.
    func result(
        of action: RigAction, key: String, success: String = "Done", allowOffline: Bool = false
    ) async -> CLIResult? {
        // Its source is often a real seat: a Tell or a reply would type into that seat's terminal.
        if MadeUpRows.launch.refuses(action, key: key) || MadeUpRows.asks.refuses(action, key: key) {
            status[key] = .failed(Self.madeUp)
            return nil
        }
        if offline && !allowOffline {
            status[key] = .failed("The daemon isn't running. Start it from the sidebar, then try again.")
            return nil
        }
        guard let cli else {
            status[key] = .failed("rig not found. Pick it in Settings › Connection.")
            return nil
        }
        status = status.filter { if case .succeeded = $0.value { false } else { true } }
        status[key] = .running
        do {
            let result = try await cli.run(action)
            if result.succeeded {
                status[key] = .succeeded(success)
                return result
            }
            // `rig send` exits 1 when it can't confirm delivery: the keys may still have landed.
            // A refusal also exits 1, so trust only the JSON's own "sent" flag.
            switch action {
            case .send, .answerPrompt:
                if result.status == 1, Self.reportsSent(result) {
                    status[key] = .succeeded("\(success), not confirmed")
                    return result
                }
            case .clearAttention where result.hadNothingToClear:
                status[key] = .succeeded(success)
                return result
            case .startDaemon:
                // Left running: `AppStore.startDaemon` records the outcome once it has read health again.
                if case .studioNotReady = DaemonStart(result) { return result }
            default: break
            }
            status[key] = .failed(Self.message(from: result))
        } catch {
            status[key] = .failed(error.localizedDescription)
        }
        return nil
    }

    func clear(_ key: String) { status[key] = nil }

    /// Records a success the caller had to confirm after the command finished.
    func succeed(_ message: String, key: String) { status[key] = .succeeded(message) }

    /// Records a refusal the app made itself, before running anything, as a failed result under `key`. Cleared
    /// first, so the same refusal twice is announced twice. Earlier successes go, as in `perform`.
    func fail(_ message: String, key: String) {
        status = status.filter { if case .succeeded = $0.value { false } else { true } }
        status[key] = nil
        status[key] = .failed(message)
    }

    static func reportsSent(_ result: CLIResult) -> Bool {
        struct Envelope: Decodable {
            var ok: Bool?
            var sent: Bool?
        }
        guard let data = result.stdout.data(using: .utf8),
            let env = try? JSONDecoder().decode(Envelope.self, from: data)
        else { return false }
        return env.sent == true || (env.sent == nil && env.ok == true)
    }

    /// The CLI's own explanation: its JSON `error`, else stderr, else stdout.
    static func message(from result: CLIResult) -> String {
        struct Envelope: Decodable {
            var error: String?
            var message: String?
        }
        for text in [result.stdout, result.stderr] {
            if let data = text.data(using: .utf8), let env = try? JSONDecoder().decode(Envelope.self, from: data),
                let message = env.error ?? env.message
            {
                return message
            }
        }
        let text = result.stderr.isEmpty ? result.stdout : result.stderr
        return text.isEmpty ? "rig exited with status \(result.status)" : String(text.prefix(400))
    }
}
