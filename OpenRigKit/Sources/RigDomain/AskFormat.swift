import Foundation
import RigModel

/// What an ask to the person is missing, against the `human-asks` skill's format: a summary, a body, and questions
/// with two to four options each, one of them recommended. Empty when it follows the format.
public struct AskGaps: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let summary = AskGaps(rawValue: 1 << 0)
    public static let body = AskGaps(rawValue: 1 << 1)
    /// No questions, or a question without two to four options.
    public static let options = AskGaps(rawValue: 1 << 2)
    /// A question with options but none marked recommended.
    public static let recommendation = AskGaps(rawValue: 1 << 3)

    public var followsFormat: Bool { isEmpty }
}

/// The gaps in an ask sent to the person, or none for an FYI, which isn't asking anything, and none for a row held on
/// the person or an outside gate, which is resolved, not answered with options.
public func askGaps(_ item: QItem, me: String) -> AskGaps {
    guard forYou(item, me: me) == .decision else { return [] }
    var gaps: AskGaps = []
    if item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { gaps.insert(.summary) }
    if (item.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { gaps.insert(.body) }
    let questions = item.humanQuestions
    if questions.isEmpty || questions.contains(where: { !(2...4).contains($0.options.count) }) {
        gaps.insert(.options)
    }
    if questions.contains(where: { !$0.options.isEmpty && !$0.options.contains { $0.recommended == true } }) {
        gaps.insert(.recommendation)
    }
    return gaps
}

/// The rigs Needs You offers to teach the format: each has an ask that doesn't follow it, and a seat without the
/// skill, and the person hasn't dismissed the offer for it. In the order their first such ask is listed.
/// `lacking` is each rig's seats without the skill; a rig that isn't in it is left out.
public func rigsToTeach(_ asks: [QItem], me: String, lacking: [String: [String]], dismissed: Set<String>) -> [String] {
    var rigs: [String] = []
    for item in asks where !askGaps(item, me: me).followsFormat {
        guard let rig = rigName(ofSession: askedBy(item, me: me)), !rigs.contains(rig), !dismissed.contains(rig),
            lacking[rig]?.isEmpty == false
        else { continue }
        rigs.append(rig)
    }
    return rigs
}
