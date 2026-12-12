import Foundation
import RigModel
import Testing

@testable import RigClient

struct QuestionAnswersTests {
    /// As the daemon sends it: two questions, one option recommended, one answer already recorded on another row.
    let item: QItem = {
        let json = """
            {"qitemId": "qitem-1", "sourceSession": "orch-lead@denkeeper", "destinationSession": "sam@external",
             "state": "pending", "summary": "Two picks",
             "humanQuestions": [
               {"id": "builds", "question": "Which builds start now?",
                "options": [{"id": "both", "label": "Both", "recommended": true}, {"id": "b1", "label": "dev-b1 only"}]},
               {"id": "review", "question": "Who reviews?",
                "options": [{"id": "sec", "label": "review-security"}, {"id": "both", "label": "security, then design"}]}
             ],
             "humanAnswers": {}}
            """
        return try! JSONDecoder().decode(QItem.self, from: Data(json.utf8))
    }()

    @Test func decodesQuestionsAndAnswers() {
        #expect(item.asksHuman)
        #expect(item.humanQuestions.map(\.id) == ["builds", "review"])
        #expect(item.humanQuestions[0].options[0].recommended == true)
        #expect(item.humanQuestions[0].options[1].recommended == nil)
    }

    @Test func choicesInQuestionOrder() {
        let answers = QuestionAnswers(picks: ["review": "both", "builds": "both"])
        #expect(answers.missing(in: item).isEmpty)
        #expect(
            answers.calls(for: item) == [
                .choice(question: "builds", option: "both"), .choice(question: "review", option: "both"),
            ])
    }

    /// Joined in one unnamed call, the daemon (0.7.28 and later) files them all under the first question and keeps the
    /// decision open, so the person had to send again.
    @Test func otherWordsNameTheirQuestion() {
        let one = QuestionAnswers(picks: ["builds": "b1"], other: ["review": "  ask design first "])
        #expect(
            one.calls(for: item) == [
                .choice(question: "builds", option: "b1"), .words(question: "review", text: "ask design first"),
            ])

        let two = QuestionAnswers(other: ["builds": "none yet", "review": "you decide"])
        #expect(
            two.calls(for: item) == [
                .words(question: "builds", text: "none yet"), .words(question: "review", text: "you decide"),
            ])
    }

    @Test func anOldDaemonIsRefusedOnlyWordsAndBeforeAnySend() throws {
        let words = QuestionAnswers(picks: ["builds": "b1"], other: ["review": "ask design first"])
        let old = DaemonHealth(status: "ok", semver: "0.7.27")
        let refusal = try #require(words.refusal(for: item, by: old))
        #expect(refusal.contains("0.7.27") && refusal.contains("0.7.28"))

        let picks = QuestionAnswers(picks: ["builds": "b1", "review": "sec"])
        #expect(picks.refusal(for: item, by: old) == nil, "an old daemon still takes picks")
        #expect(words.refusal(for: item, by: DaemonHealth(status: "ok", semver: "0.7.28")) == nil)
        #expect(words.refusal(for: item, by: DaemonHealth(status: "ok")) == nil, "version unknown: let it try")
        #expect(words.refusal(for: item, by: nil) == nil)
    }

    @Test func emptyOtherWordsStillMissing() {
        let answers = QuestionAnswers(picks: ["builds": "both", "review": "sec"], other: ["review": " "])
        #expect(answers.missing(in: item).map(\.id) == ["review"], "Other was chosen but nothing written")
    }

    @Test func aRetrySkipsWhatTheRowAlreadyRecords() {
        var partly = item
        partly.humanAnswers = ["builds": "both"]
        let answers = QuestionAnswers(picks: ["builds": "both", "review": "sec"])
        #expect(answers.calls(for: partly) == [.choice(question: "review", option: "sec")])
    }

    /// The daemon counts a typed reply as an answer, so a retry neither asks for it again nor sends it again. Still
    /// pending with every answer recorded, the return to the asker didn't finish: the retry resumes it (#64).
    @Test func aTypedReplyCountsAsAnswered() {
        var answered = item
        answered.humanAnswers = ["builds": "both", "review": .typedReply("ask design first")]
        let answers = QuestionAnswers(picks: ["builds": "b1", "review": "sec"])
        #expect(answers.missing(in: answered).isEmpty)
        #expect(answers.calls(for: answered) == [.resume])
    }

    /// Past pending the daemon takes no picks (queue-repository.js `recordHumanAnswer`), so a reply to the whole decision
    /// answers every later question with no answer.
    @Test func pastPendingAWholeReplyLeavesNothingToSend() {
        var replied = item
        replied.state = .inProgress
        replied.humanAnswers = ["builds": .typedReply("Hold everything.")]
        let answers = QuestionAnswers(picks: ["review": "sec"])
        #expect(replied.openQuestions.isEmpty)
        #expect(answers.missing(in: replied).isEmpty)
        #expect(answers.calls(for: replied).isEmpty)
    }

    /// While pending, the daemon still takes picks for the other questions.
    @Test func whilePendingAWholeReplyLeavesTheOtherQuestionsOpen() {
        var replied = item
        replied.humanAnswers = ["builds": .typedReply("Hold everything.")]
        #expect(replied.openQuestions.map(\.id) == ["review"])
        #expect(QuestionAnswers().missing(in: replied).map(\.id) == ["review"])
        #expect(
            QuestionAnswers(picks: ["review": "sec"]).calls(for: replied) == [
                .choice(question: "review", option: "sec")
            ])
    }

    /// An explicit reply answers its own question only.
    @Test func pastPendingAnExplicitReplyLeavesTheOthersOpen() {
        var replied = item
        replied.state = .inProgress
        replied.humanAnswers = ["builds": .typedReply("Hold.", placement: .explicit)]
        #expect(replied.openQuestions.map(\.id) == ["review"])
    }

    @Test func rowsAnsweredInTurnKeepTheirOwnPicks() {
        var other = item
        other.id = "qitem-2"
        var drafts = AnswerDrafts()
        drafts.set(AnswerDraft(answers: QuestionAnswers(picks: ["builds": "b1"])), for: "answer:qitem-1")
        drafts.set(
            AnswerDraft(answers: QuestionAnswers(picks: ["builds": "both"], other: ["review": "ask"])),
            for: "answer:qitem-2")
        #expect(drafts.draft("answer:qitem-1", on: item).answers == QuestionAnswers(picks: ["builds": "b1"]))
        #expect(
            drafts.draft("answer:qitem-2", on: other).answers
                == QuestionAnswers(picks: ["builds": "both"], other: ["review": "ask"]))

        drafts.clear("answer:qitem-1")
        #expect(drafts.draft("answer:qitem-1", on: item) == AnswerDraft())
        #expect(drafts.draft("answer:qitem-2", on: other).answers.picks == ["builds": "both"])
    }

    /// The person unticks Tell, writes a note for the row only and looks at another row. Back on this one, Tell must
    /// still be off, or Approve sends the note to the asker.
    @Test func tellAndWhatWasSentSurviveARowSwitch() {
        var other = item
        other.id = "qitem-2"
        var drafts = AnswerDrafts()
        let message = RigAction.send(session: "orch-lead@denkeeper", text: "Approved")
        drafts.set(AnswerDraft(tell: false, sent: message, replied: true), for: "answer:qitem-1")
        #expect(drafts.draft("answer:qitem-2", on: other) == AnswerDraft(), "another row starts with Tell on")
        #expect(drafts.draft("answer:qitem-1", on: item) == AnswerDraft(tell: false, sent: message, replied: true))

        drafts.clear("answer:qitem-1")
        #expect(drafts.draft("answer:qitem-1", on: item).tell, "sent: the next decision starts with Tell on")
    }

    @Test func anEmptyDraftIsNotKept() {
        var drafts = AnswerDrafts()
        drafts.set(AnswerDraft(answers: QuestionAnswers(picks: ["builds": "b1"]), tell: false), for: "answer:qitem-1")
        drafts.set(AnswerDraft(), for: "answer:qitem-1")
        #expect(drafts == AnswerDrafts())
    }

    /// Another device answered "builds", and a new revision dropped option "sec" and added a question.
    @Test func aDraftShowsNoPickForAQuestionTheRowNoLongerAsks() {
        var drafts = AnswerDrafts()
        drafts.set(
            AnswerDraft(answers: QuestionAnswers(picks: ["builds": "b1", "review": "sec", "gone": "x"])), for: "k")
        var changed = item
        changed.humanAnswers = ["builds": "both"]
        changed.humanQuestions[1].options.removeAll { $0.id == "sec" }
        #expect(drafts.draft("k", on: changed).answers == QuestionAnswers())

        drafts.set(
            AnswerDraft(answers: QuestionAnswers(picks: ["review": "both"], other: ["builds": "later", "gone": "y"])),
            for: "k")
        #expect(drafts.draft("k", on: changed).answers == QuestionAnswers(picks: ["review": "both"]))
        #expect(
            drafts.draft("k", on: item).answers
                == QuestionAnswers(picks: ["review": "both"], other: ["builds": "later"]))
    }

    @Test func runStopsAtTheFirstFailure() async {
        var sent: [AskAnswer] = []
        let ok = await QuestionAnswers(picks: ["builds": "both", "review": "sec"]).run(on: item) { call in
            sent.append(call)
            return false
        }
        #expect(!ok && sent.count == 1)
    }
}
