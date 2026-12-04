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
        let five = HumanQuestion(
            id: "q3", question: "Which?",
            options: (1...5).map { .init(id: "o\($0)", label: "Option \($0)", recommended: $0 == 1) })
        #expect(askGaps(ask(questions: [five]), me: me) == .options, "more than four")
        let bare = HumanQuestion(id: "q4", question: "Or?", options: [.init(id: "z", label: "Z")])
        #expect(askGaps(ask(questions: [bare]), me: me) == [.options, .recommendation], "each gap on its own")
    }

    @Test func anFYIIsntChecked() {
        var fyi = ask(body: nil, questions: nil)
        fyi.humanIntent = "update"
        #expect(askGaps(fyi, me: me).followsFormat)
    }

    /// A row held on the person, or on an outside gate, is resolved in Needs You, not answered with options.
    @Test func aHeldRowIsntChecked() {
        let held = item("held", .blocked, from: "lead@kernel", to: "dev@kernel", blockedOn: "external:pr")
        #expect(askGaps(held, me: me).followsFormat)
        let onMe = item("on-me", .blocked, from: "lead@kernel", to: "dev@kernel", blockedOn: me)
        #expect(workStatus(onMe, me: me).needsYou, "held on the person")
        #expect(askGaps(onMe, me: me).followsFormat)
        #expect(rigsToTeach([held, onMe], me: me, lacking: ["kernel": ["dev@kernel"]], dismissed: []).isEmpty)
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
