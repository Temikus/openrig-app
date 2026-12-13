import Foundation

/// A decision typed to resolve a held row. A resolve can't be taken back, so ⌘↩ sends it only from
/// `shortcutMinimum` characters: a stray key then ⌘↩ must not resolve. A click sends any decision that isn't blank.
public struct ResolveDecision: Sendable, Equatable {
    public static let shortcutMinimum = 3

    /// The decision as sent: trimmed of whitespace and newlines.
    public let text: String

    public init(_ raw: String) {
        text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isBlank: Bool { text.isEmpty }
    public var allowsShortcut: Bool { text.count >= Self.shortcutMinimum }
    /// Sendable by a click but not by ⌘↩.
    public var isTooShortForShortcut: Bool { !isBlank && !allowsShortcut }

    /// Why ⌘↩ won't send this decision, shown and announced when it is pressed. Nil when ⌘↩ sends it.
    public var shortcutHint: String? {
        if isBlank { return "Type a decision or pick one above." }
        guard isTooShortForShortcut else { return nil }
        return "⌘↩ resolves from \(Self.shortcutMinimum) characters. Click Resolve and Unblock to send this as it is."
    }

    /// A one-tap decision (#54). It fills the field and never sends: a resolve can't be taken back.
    public enum Quick: String, CaseIterable, Sendable {
        case goAhead = "Go ahead"
        case wait = "Wait"
        case cancel = "Cancel"

        /// What the agent reads. A resolve always unparks the row, so Wait and Cancel say what to do next.
        public var text: String {
            switch self {
            case .goAhead: "Go ahead."
            case .wait: "Wait. Don't start yet; I'll follow up here."
            case .cancel: "Cancel. Drop this work."
            }
        }
    }

    /// The field after picking `quick`: its phrase replaces a phrase already there, and goes in front of a typed note.
    public static func draft(_ raw: String, picking quick: Quick) -> String {
        var note = ResolveDecision(raw).text
        if let old = Quick.allCases.first(where: {
            note.hasPrefix($0.text) && note.dropFirst($0.text.count).first?.isWhitespace != false
        }) {
            note = String(note.dropFirst(old.text.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return note.isEmpty ? quick.text : "\(quick.text) \(note)"
    }
}
