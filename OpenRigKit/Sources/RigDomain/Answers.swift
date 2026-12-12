import RigModel

/// What a row's recorded answers show: replies to the whole decision on their own, then each other answer under its question.
public struct RecordedAnswers: Equatable, Sendable {
    /// A typed reply to the whole decision. The daemon files it under the first question with no answer, which is only
    /// bookkeeping: shown there, it read as answering that one question.
    public struct WholeReply: Equatable, Sendable {
        public var text: String
        /// The id of the question the daemon filed it under.
        public var filedUnder: String
        /// That question and, once the decision is no longer pending, the later ones with no recorded answer, up to the
        /// count the daemon left unanswered, in decision order.
        public var covers: [HumanQuestion]
        /// "Typed reply, for every question", or the questions it covers by name.
        public var caption: String

        public init(text: String, filedUnder: String, covers: [HumanQuestion], caption: String) {
            self.text = text
            self.filedUnder = filedUnder
            self.covers = covers
            self.caption = caption
        }
    }

    /// A pick, or a reply to one named question.
    public struct Answered: Equatable, Sendable {
        public var question: HumanQuestion
        public var text: String

        public init(question: HumanQuestion, text: String) {
            self.question = question
            self.text = text
        }
    }

    public var replies: [WholeReply] = []
    /// In question order.
    public var answered: [Answered] = []

    public var isEmpty: Bool { replies.isEmpty && answered.isEmpty }

    public init(_ item: QItem) {
        let questions = item.humanQuestions
        let open = item.openQuestions
        for (index, question) in questions.enumerated() {
            switch item.humanAnswers[question.id] {
            case nil: continue
            case .typedReply(let text, .wholeAsk, let unanswered):
                // Questions with no answer that aren't open: this reply answered them. No more than the daemon left
                // unanswered: the others were answered through a relay.
                let later = questions[(index + 1)...].filter { item.humanAnswers[$0.id] == nil && !open.contains($0) }
                    .prefix(unanswered ?? .max)
                let covers = [question] + later
                let caption =
                    covers.count == questions.count
                    ? "Typed reply, for every question"
                    : "Typed reply, for: " + listed(covers.map { "“\($0.question)”" })
                replies.append(WholeReply(text: text, filedUnder: question.id, covers: covers, caption: caption))
            case let answer?:
                answered.append(Answered(question: question, text: answer.text(in: question)))
            }
        }
    }

    /// The phone's copy of a decision. With no state it reads as pending: needs-me lists only those.
    public init(_ request: AppRequest) {
        var item = QItem(
            id: request.id, source: request.asker ?? "", destination: request.askedPerson ?? "",
            state: request.state ?? .pending, asksHuman: true)
        item.humanQuestions = request.questions
        item.humanAnswers = request.humanAnswers
        self.init(item)
    }

    /// The reply that answers this question, which then needs no pick.
    public func reply(covering questionID: String) -> WholeReply? {
        replies.first { $0.covers.contains { $0.id == questionID } }
    }
}

/// "A", "A and B", "A, B and C". Not ListFormatter: the app's copy is English whatever the locale.
private func listed(_ items: [String]) -> String {
    guard let last = items.last, items.count > 1 else { return items.first ?? "" }
    return items.dropLast().joined(separator: ", ") + " and " + last
}
