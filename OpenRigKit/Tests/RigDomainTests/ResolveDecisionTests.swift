import Testing

@testable import RigDomain

@Suite struct ResolveDecisionTests {
    @Test func blankSendsNothing() {
        for raw in ["", "   ", "\n\t "] {
            let decision = ResolveDecision(raw)
            #expect(decision.isBlank)
            #expect(decision.text.isEmpty)
            #expect(!decision.allowsShortcut)
            #expect(!decision.isTooShortForShortcut)
        }
    }

    @Test func oneOrTwoCharactersNeedAClick() {
        for raw in ["O", "ok", "no"] {
            let decision = ResolveDecision(raw)
            #expect(!decision.isBlank)
            #expect(!decision.allowsShortcut)
            #expect(decision.isTooShortForShortcut)
            #expect(decision.text == raw)
        }
    }

    @Test func threeCharactersTakeTheShortcut() {
        for raw in ["yes", "Go ahead"] {
            let decision = ResolveDecision(raw)
            #expect(decision.allowsShortcut)
            #expect(!decision.isTooShortForShortcut)
        }
    }

    @Test func surroundingWhitespaceDoesNotCount() {
        let decision = ResolveDecision("\n  ok \n")
        #expect(decision.text == "ok")
        #expect(decision.isTooShortForShortcut)
        #expect(!ResolveDecision("O   ").allowsShortcut)
        #expect(!ResolveDecision("   O").allowsShortcut)
    }

    @Test func spacesInsideCount() {
        #expect(ResolveDecision("o k").allowsShortcut)
    }

    /// One emoji is one character, however many scalars it has.
    @Test func countsCharactersNotScalars() {
        #expect(ResolveDecision("👍🏽").isTooShortForShortcut)
        // 2 characters but 4 scalars: counting scalars would allow it.
        #expect(!ResolveDecision("👍🏽👍🏽").allowsShortcut)
    }
}
