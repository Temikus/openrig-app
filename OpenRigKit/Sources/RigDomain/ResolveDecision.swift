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
        if isBlank { return "Type a decision first." }
        guard isTooShortForShortcut else { return nil }
        return "⌘↩ resolves from \(Self.shortcutMinimum) characters. Click Resolve and Unblock to send this as it is."
    }
}
