import RigModel

/// The person's answers to a decision's questions, sent with the daemon's `answer` verb.
public struct QuestionAnswers: Sendable, Equatable {
    /// Question id → the option picked.
    public var picks: [String: String] = [:]
    /// Question id → the person's own words, where they chose "Other…" instead of an option.
    public var other: [String: String] = [:]

    public init(picks: [String: String] = [:], other: [String: String] = [:]) {
        self.picks = picks
        self.other = other
    }

    /// Questions still open on the row that have neither a pick nor words.
    public func missing(in item: QItem) -> [HumanQuestion] {
        item.openQuestions.filter { q in
            if let words = other[q.id] { return words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return picks[q.id] == nil
        }
    }

    /// One call per open question, in question order: a pick, or the person's own words for that question. Each is
    /// recorded on the row, and the one that completes the set returns them to the asker and closes the decision.
    /// Every call names its question. The daemon (0.7.28 and later) would file words with no question named under the
    /// first unanswered one and keep the decision open. Questions the row already records (an earlier, interrupted send) aren't sent again.
    /// A pending decision that records every answer was never returned to the asker: one `resume` call returns them.
    public func calls(for item: QItem) -> [AskAnswer] {
        if item.state == .pending, !item.humanQuestions.isEmpty, item.openQuestions.isEmpty { return [.resume] }
        return item.openQuestions.compactMap { q in
            if let words = other[q.id] {
                let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : .words(question: q.id, text: text)
            }
            return picks[q.id].map { .choice(question: q.id, option: $0) }
        }
    }

    /// Why this daemon can't take the answers, checked before the first call: a refusal after the picks would leave the
    /// decision half answered. Nil when it can, or when its version is unknown.
    public func refusal(for item: QItem, by health: DaemonHealth?) -> String? {
        guard case .tooOld(let version) = health?.compatibility else { return nil }
        let hasWords = calls(for: item).contains { if case .words = $0 { true } else { false } }
        guard hasWords else { return nil }
        return "Nothing was sent: rig \(version) can't take \"Other…\" answers. "
            + "Update OpenRig to \(DaemonHealth.minimum) or later, then send again."
    }

    /// Sends the calls in order and stops at the first failure; what was recorded stays on the row for a retry.
    public func run(
        on item: QItem, isolation: isolated (any Actor)? = #isolation, perform: (AskAnswer) async -> Bool
    ) async -> Bool {
        for call in calls(for: item) {
            guard await perform(call) else { return false }
        }
        return true
    }

    /// Only answers to questions still open on the row, and picks of options it still offers.
    func kept(for item: QItem) -> QuestionAnswers {
        let open = Dictionary(item.openQuestions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return QuestionAnswers(
            picks: picks.filter { id, option in open[id]?.options.contains { $0.id == option } == true },
            other: other.filter { open[$0.key] != nil })
    }
}

/// What the person set on a row's For You panel and hasn't sent yet. The typed note is in `ActionStore.drafts`.
public struct AnswerDraft: Sendable, Equatable {
    public var answers = QuestionAnswers()
    /// Also send the answer to the asker. Kept with the note: off, the note is for the row only.
    public var tell = true
    /// The message that already reached the asker, so a retry after a failed close doesn't send it twice.
    public var sent: RigAction?
    /// A reply went out from the panel, so Done can record the question as answered.
    public var replied = false

    public init(
        answers: QuestionAnswers = QuestionAnswers(), tell: Bool = true, sent: RigAction? = nil, replied: Bool = false
    ) {
        self.answers = answers
        self.tell = tell
        self.sent = sent
        self.replied = replied
    }
}

/// Half-answered rows, by the panel's action key, so they outlive the panel that showed them. Memory only.
public struct AnswerDrafts: Sendable, Equatable {
    private var byKey: [String: AnswerDraft] = [:]

    public init() {}

    /// The draft as the row stands now: a question it no longer asks, or already records, shows no pick.
    public func draft(_ key: String, on item: QItem) -> AnswerDraft {
        guard var draft = byKey[key] else { return AnswerDraft() }
        draft.answers = draft.answers.kept(for: item)
        return draft
    }

    public mutating func set(_ draft: AnswerDraft, for key: String) {
        byKey[key] = draft == AnswerDraft() ? nil : draft
    }

    public mutating func clear(_ key: String) { byKey[key] = nil }
}
