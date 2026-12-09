import Foundation
import RigModel

/// A coding harness New Rig looks for on the PATH. A seat can run one only once a community harness preset for it
/// is installed, so New Rig lists one found without a preset as needing one.
public struct KnownHarness: Sendable, Equatable, Identifiable {
    /// The name its preset usually takes; also its example folder's name when the daemon ships one.
    public var name: String
    /// The executable looked for.
    public var tool: String
    /// The daemon ships an example preset in `docs/reference/community-harness-examples/<name>`.
    public var hasExample: Bool
    /// What follows the tool's path in a preset New Rig can write; nil when no plain preset was tested.
    var presetArguments: [String]?
    /// The preset's limits, as checked.
    public var presetLimits: [String] = []

    public var id: String { name }

    public init(
        name: String, tool: String, hasExample: Bool, presetArguments: [String]? = nil, presetLimits: [String] = []
    ) {
        self.name = name
        self.tool = tool
        self.hasExample = hasExample
        self.presetArguments = presetArguments
        self.presetLimits = presetLimits
    }

    /// The daemon's examples (rig 0.7.30), then other coding agents' CLIs. A name another program also uses (goose,
    /// dsh, amp) can be named by mistake; that only adds it to a caption.
    public static let all: [KnownHarness] = [
        // Checked 2026-12-09 with agy 1.5.24 on a Google sign-in: launch, send, reply and `rig down`. A folder agy
        // hasn't seen stops at its trust prompt, which OpenRig won't type into and shows as working.
        KnownHarness(
            name: "agy", tool: "agy", hasExample: true, presetArguments: [],
            presetLimits: [
                "launch-only: OpenRig gets no conversation id, so a seat can't be resumed",
                "agy asks once whether to trust a folder it hasn't opened: answer it in the seat's pane",
                "runs on your own agy sign-in, model and agent mode; OpenRig places no guidance, skills or startup "
                    + "files",
                "activity is read from the screen only",
            ]),
        KnownHarness(name: "cursor", tool: "cursor-agent", hasExample: true),
        KnownHarness(name: "hermes", tool: "hermes", hasExample: true),
        KnownHarness(name: "openclaw", tool: "openclaw", hasExample: true),
        KnownHarness(name: "omo", tool: "omo", hasExample: true),
        KnownHarness(name: "dsh", tool: "dsh", hasExample: true),
        // Checked 2026-12-09 with OpenCode 2.4.5 on rig 0.7.30: launch, send, reply and `rig down`. Without
        // --standalone the seat's sessions run in the person's shared OpenCode service, outside the seat's pane.
        KnownHarness(
            name: "opencode", tool: "opencode", hasExample: false, presetArguments: ["--standalone"],
            presetLimits: [
                "launch-only: OpenRig gets no conversation id, so a seat can't be resumed",
                "OpenRig places no guidance, skills or startup files, and passes no model: set the model in OpenCode",
                "activity is read from the screen only",
            ]),
        KnownHarness(name: "amp", tool: "amp", hasExample: false),
        KnownHarness(name: "goose", tool: "goose", hasExample: false),
        KnownHarness(name: "gemini", tool: "gemini", hasExample: false),
        KnownHarness(name: "qwen", tool: "qwen", hasExample: false),
        KnownHarness(name: "crush", tool: "crush", hasExample: false),
    ]

    /// The harnesses whose tool was `found` and that no installed preset, usable or not, covers.
    public static func needingPresets(found: Set<String>, installed: [CommunityHarness]) -> [KnownHarness] {
        all.filter { found.contains($0.tool) && !installed.contains(where: $0.isCovered) }
    }

    /// A preset covers the harness when it is named after it (agy, agy-plain), or its command runs the tool or an
    /// OpenRig launcher for it (`/opt/homebrew/bin/agy`, `openrig-agy-runner.mjs`).
    func isCovered(by preset: CommunityHarness) -> Bool {
        if preset.name == name || preset.name.hasPrefix(name + "-") { return true }
        let words = (preset.command ?? "").split(whereSeparator: \.isWhitespace)
        return words.contains { word in
            let file = word.split(separator: "/").last.map(String.init) ?? ""
            return file == tool || file.hasPrefix("openrig-\(name)-")
        }
    }

    public var writesPreset: Bool { presetArguments != nil }

    /// A YAML double-quoted scalar.
    static func quoted(_ text: String) -> String {
        let escaped = text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
            .replacing("\n", with: "\\n").replacing("\t", with: "\\t")
        return "\"\(escaped)\""
    }

    /// The command a written preset runs. Nil without a tested preset, or when `path` has a character the daemon
    /// would read as shell syntax or an argument break: it types the command into the pane's shell.
    public func presetCommand(path: String) -> String? {
        guard let presetArguments, path.hasPrefix("/"),
            path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._+-".contains($0)) })
        else { return nil }
        return ([path] + presetArguments).joined(separator: " ")
    }

    /// `$OPENRIG_HOME/community-harnesses/<name>.yaml`, starting the tool at `path`.
    public func preset(path: String) -> String? {
        guard let command = presetCommand(path: path) else { return nil }
        // Every limit is a double-quoted scalar, so a colon stays text; escaped, so a quote or line break can't end it.
        let limits = presetLimits.map { "  - \(Self.quoted($0))" }.joined(separator: "\n")
        return """
            # Written by OpenRig's New Rig. Edit or remove it as you like; New Rig won't change it.
            format: 1
            name: \(name)
            command: \(command)
            maintainer: "OpenRig app (New Rig)"
            limits:
            \(limits)

            """
    }
}
