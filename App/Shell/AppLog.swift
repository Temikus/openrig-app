import os

/// The app's unified-log channels, in Release builds too. Read them after a crash or spin with
/// `/usr/bin/log show --last 10m --info --predicate 'subsystem == "dev.openrig.app"'`.
/// Info lines are not kept long: read them soon after a crash.
enum AppLog {
    /// Pane widths, banner sizes and the toolbar subtitle: the inputs to a split-view layout loop.
    static let layout = Logger(subsystem: "dev.openrig.app", category: "layout")
    /// Each `rig` command's outcome, with the CLI's error text when it fails.
    static let actions = Logger(subsystem: "dev.openrig.app", category: "actions")

    /// Logs a command's outcome to `actions`. Its text shows as `<private>` in Release builds: CLI output can hold
    /// paths or secrets. Debug builds log it readable.
    static func action(_ key: String, _ outcome: String, _ text: String = "", level: OSLogType = .info) {
        #if DEBUG
            actions.log(level: level, "\(key, privacy: .public) \(outcome, privacy: .public) \(text, privacy: .public)")
        #else
            actions.log(
                level: level, "\(key, privacy: .public) \(outcome, privacy: .public) \(text, privacy: .private)")
        #endif
    }
}
