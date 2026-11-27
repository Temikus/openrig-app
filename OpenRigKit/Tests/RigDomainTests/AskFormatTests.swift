import Foundation
import RigModel
import Testing

@testable import RigDomain

@Suite struct AskFormatTests {
    let me = "human@host"

    func ask(
        _ id: String = "a", from: String = "dev@kernel", body: String? = "Why it matters.",
        questions: [HumanQuestion]? = [
            HumanQuestion(
                id: "q", question: "Ship?",
                options: [.init(id: "now", label: "Ship today", recommended: true), .init(id: "wait", label: "Wait")])
        ]
    ) -> QItem {
        var row = item(id, .pending, from: from, to: me)
        row.body = body
        row.humanQuestions = questions ?? []
        return row
    }

    @Test func aGoodAskFollowsTheFormat() {
        #expect(askGaps(ask(), me: me).followsFormat)
    }

    @Test func eachMissingPartIsNamed() {
        #expect(askGaps(ask(questions: nil), me: me) == .options, "no options")
        let one = HumanQuestion(
            id: "q", question: "Ship?", options: [.init(id: "now", label: "Ship", recommended: true)])
        #expect(askGaps(ask(questions: [one]), me: me) == .options, "one option")
        let unmarked = HumanQuestion(
            id: "q", question: "Ship?", options: [.init(id: "now", label: "Ship"), .init(id: "wait", label: "Wait")])
        #expect(askGaps(ask(questions: [unmarked]), me: me) == .recommendation, "no recommendation")
        #expect(askGaps(ask(body: "  \n"), me: me) == .body, "empty body")
        #expect(askGaps(ask(body: nil, questions: nil), me: me) == [.body, .options])
        var blank = ask()
        blank.summary = " "
        #expect(askGaps(blank, me: me) == .summary)
    }

    @Test func everyQuestionNeedsItsOwnOptions() {
        let good = ask().humanQuestions[0]
        let lone = HumanQuestion(id: "q2", question: "And?", options: [.init(id: "y", label: "Yes", recommended: true)])
        #expect(askGaps(ask(questions: [good, lone]), me: me) == .options)
    }

    @Test func anFYIIsntChecked() {
        var fyi = ask(body: nil, questions: nil)
        fyi.humanIntent = "update"
        #expect(askGaps(fyi, me: me).followsFormat)
    }

    @Test func rigsToTeachNeedAFlaggedAskAndASeatWithoutTheSkill() {
        let asks = [
            ask("good", from: "lead@kernel"), ask("bad1", from: "dev@apptest", questions: nil),
            ask("bad2", from: "qa@apptest", body: nil), ask("bad3", from: "dev@denkeeper", questions: nil),
            ask("bad4", from: "dev@taught", questions: nil),
        ]
        let lacking = [
            "kernel": ["lead@kernel"], "apptest": ["dev@apptest"], "denkeeper": ["dev@denkeeper"], "taught": [],
        ]
        #expect(rigsToTeach(asks, me: me, lacking: lacking, dismissed: []) == ["apptest", "denkeeper"])
        #expect(rigsToTeach(asks, me: me, lacking: lacking, dismissed: ["apptest"]) == ["denkeeper"], "dismissed")
        #expect(rigsToTeach(asks, me: me, lacking: [:], dismissed: []).isEmpty, "seats not known yet")
    }
}
