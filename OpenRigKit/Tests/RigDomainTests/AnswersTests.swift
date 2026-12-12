import Foundation
import RigFixtures
import RigModel
import Testing

@testable import RigDomain

/// The daemon files a reply to the whole decision under the first open question (queue-repository.js `placeTypedReply`).
/// Shown under that question, it read as answering only that one, and the other questions vanished (#8).
@Suite struct AnswersTests {
    let builds = HumanQuestion(
        id: "builds", question: "Which builds start now?", options: [.init(id: "both", label: "Both")])
    let review = HumanQuestion(
        id: "review", question: "Who reviews?", options: [.init(id: "sec", label: "review-security")])
    let ship = HumanQuestion(id: "ship", question: "Ship it?", options: [.init(id: "yes", label: "Yes")])

    func row(_ questions: [HumanQuestion], _ answers: [String: HumanAnswer], state: QItemState = .done) -> QItem {
        var item = QItem(id: "q", source: "orch-lead@r", destination: "sam@external", state: state, asksHuman: true)
        item.humanQuestions = questions
        item.humanAnswers = answers
        return item
    }

    func row(_ answers: [String: HumanAnswer]) -> QItem { row([builds, review, ship], answers) }

    @Test func aWholeReplyCoversEveryQuestion() {
        let answers = RecordedAnswers(row(["builds": .typedReply("Hold both until Monday.")]))
        #expect(
            answers.replies == [
                .init(
                    text: "Hold both until Monday.", filedUnder: "builds", covers: [builds, review, ship],
                    caption: "Typed reply, for every question")
            ])
        #expect(answers.answered.isEmpty)
        #expect(answers.reply(covering: "builds") != nil)
        #expect(answers.reply(covering: "review")?.filedUnder == "builds")
    }

    @Test func aReplyAfterAPickCoversTheRestByName() {
        let answers = RecordedAnswers(row(["builds": "both", "review": .typedReply("Ask design first.")]))
        #expect(answers.replies.map(\.covers) == [[review, ship]])
        #expect(answers.replies.map(\.caption) == ["Typed reply, for: “Who reviews?” and “Ship it?”"])
        #expect(answers.answered == [.init(question: builds, text: "Both")])
    }

    /// A pick recorded after the reply, on a later question, stands on its own.
    @Test func aLaterPickLeavesTheReply() {
        let answers = RecordedAnswers(row(["builds": .typedReply("Hold both."), "ship": "yes"]))
        #expect(answers.replies.map(\.covers) == [[builds, review]])
        #expect(answers.replies.map(\.caption) == ["Typed reply, for: “Which builds start now?” and “Who reviews?”"])
        #expect(answers.answered == [.init(question: ship, text: "Yes")])
    }

    @Test func anExplicitReplyStaysUnderItsQuestion() {
        let answers = RecordedAnswers(
            row(["builds": "both", "review": .typedReply("Ask design first.", placement: .explicit)]))
        #expect(answers.replies.isEmpty)
        #expect(
            answers.answered == [
                .init(question: builds, text: "Both"), .init(question: review, text: "Ask design first."),
            ]
        )
    }

    @Test func picksOnlyKeepQuestionOrder() {
        let answers = RecordedAnswers(row(["ship": "yes", "builds": "both"]))
        #expect(answers.replies.isEmpty)
        #expect(answers.answered == [.init(question: builds, text: "Both"), .init(question: ship, text: "Yes")])
        #expect(RecordedAnswers(row([:])).isEmpty)
    }

    /// While the decision is pending, the other questions still wait for picks, so the reply covers only its own question.
    @Test func onAPendingDecisionTheReplyCoversOnlyItsQuestion() {
        let answers = RecordedAnswers(
            row([builds, review, ship], ["builds": .typedReply("Hold everything.")], state: .pending))
        #expect(answers.replies.map(\.covers) == [[builds]])
        #expect(answers.replies.map(\.caption) == ["Typed reply, for: “Which builds start now?”"])
        #expect(answers.reply(covering: "builds") != nil)
        let one = RecordedAnswers(row([ship], ["ship": .typedReply("Not this week.")], state: .pending))
        #expect(one.replies.map(\.caption) == ["Typed reply, for every question"])
    }

    /// The daemon takes picks only while a decision is pending. A parked decision answered in words moves to in progress
    /// with the reply filed (mission-control-write-contract.js, `recordParkedTypedReply`): it answered the whole decision.
    @Test func pastPendingTheReplyIsForTheWholeAsk() {
        for state in [QItemState.inProgress, .blocked] {
            let answers = RecordedAnswers(
                row([builds, review, ship], ["builds": .typedReply("Hold everything.")], state: state))
            #expect(answers.replies.map(\.caption) == ["Typed reply, for every question"])
            #expect(answers.reply(covering: "ship")?.filedUnder == "builds", "For You shows no picker for it")
        }
    }

    /// The phone reads the same rule from its request, which carries the placement and the state (#58).
    @Test func thePhonesRequestFollowsTheSameRule() throws {
        func request(_ edit: (String) -> String = { $0 }) throws -> RecordedAnswers {
            let json = try String(decoding: RigFixtures.data("app-request-typed-reply"), as: UTF8.self)
            return RecordedAnswers(try JSONDecoder().decode(AppRequest.self, from: Data(edit(json).utf8)))
        }
        let pending = try request()
        #expect(pending.replies.map(\.caption) == ["Typed reply, for: “Question two?”"])
        #expect(pending.answered.map(\.question.id) == ["reach"])
        #expect(try request { $0.replacingOccurrences(of: #""state": "pending","#, with: "") } == pending)

        let past = try request { $0.replacingOccurrences(of: #""state": "pending""#, with: #""state": "in-progress""#) }
        #expect(past.replies.map(\.caption) == ["Typed reply, for: “Question two?” and “Question three?”"])

        let relayed = try request {
            $0.replacingOccurrences(of: #""state": "pending""#, with: #""state": "done""#)
                .replacingOccurrences(of: #""unansweredCount": 1"#, with: #""unansweredCount": 0"#)
        }
        #expect(relayed.replies.map(\.caption) == ["Typed reply, for: “Question two?”"])

        let named = try request { $0.replacingOccurrences(of: "first-unanswered", with: "explicit") }
        #expect(named.replies.isEmpty)
        #expect(named.answered.map(\.text) == ["Option A", "Reply text."])
    }

    /// On the relay path the daemon files a reply only under the last open question. The relayed answers aren't in
    /// `humanAnswers`, so the questions around it look unanswered; its count says it covers none of them (#60).
    @Test func aReplyCoversNoMoreThanTheDaemonLeftUnanswered() {
        let answers = RecordedAnswers(
            row([builds, review, ship], ["review": .typedReply("Ask design first.", unansweredCount: 0)]))
        #expect(answers.replies.map(\.covers) == [[review]])
        #expect(answers.replies.map(\.caption) == ["Typed reply, for: “Who reviews?”"])
        #expect(answers.reply(covering: "ship") == nil)

        let one = RecordedAnswers(row(["builds": .typedReply("Hold.", unansweredCount: 1)]))
        #expect(one.replies.map(\.covers) == [[builds, review]])
    }

    @Test func whilePendingOnlyTheFiledUnderQuestionIsCovered() {
        let answers = RecordedAnswers(row([builds, review], ["builds": .typedReply("Hold.")], state: .pending))
        #expect(answers.reply(covering: "builds") != nil)
        #expect(answers.reply(covering: "review") == nil)
    }

    @Test func aReplyOnAOneQuestionAskIsForTheWholeAsk() {
        let answers = RecordedAnswers(row([ship], ["ship": .typedReply("Not this week.")]))
        #expect(answers.replies.map(\.caption) == ["Typed reply, for every question"])
        #expect(answers.answered.isEmpty)
    }

    /// Two replies: the second went under the next open question, so each covers from its own question on.
    @Test func twoRepliesEachCoverFromTheirOwnQuestion() {
        let answers = RecordedAnswers(row(["builds": .typedReply("Hold."), "review": .typedReply("Design.")]))
        #expect(answers.replies.map(\.covers) == [[builds, ship], [review, ship]])
        #expect(
            answers.replies.map(\.caption) == [
                "Typed reply, for: “Which builds start now?” and “Ship it?”",
                "Typed reply, for: “Who reviews?” and “Ship it?”",
            ])
    }

    @Test func threeQuestionsByNameReadAsAList() {
        let four = [builds, review, ship, HumanQuestion(id: "when", question: "When?", options: [])]
        let answers = RecordedAnswers(row(four, ["builds": "both", "review": .typedReply("Later.")]))
        #expect(answers.replies.map(\.caption) == ["Typed reply, for: “Who reviews?”, “Ship it?” and “When?”"])
    }
}
