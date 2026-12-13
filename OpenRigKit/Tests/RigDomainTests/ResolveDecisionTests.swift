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

    /// Shown and announced when ⌘↩ is refused: why, and what to do instead.
    @Test func shortcutHintSaysWhyEachRefusal() {
        #expect(ResolveDecision("").shortcutHint == "Type a decision or pick one above.")
        #expect(ResolveDecision(" \n").shortcutHint == "Type a decision or pick one above.")
        let short = "⌘↩ resolves from 3 characters. Click Resolve and Unblock to send this as it is."
        #expect(ResolveDecision("O").shortcutHint == short)
        #expect(ResolveDecision(" ok ").shortcutHint == short)
        #expect(ResolveDecision("yes").shortcutHint == nil)
    }

    @Test func quickDecisionFillsABlankField() {
        #expect(ResolveDecision.draft("", picking: .goAhead) == "Go ahead.")
        #expect(ResolveDecision.draft(" \n", picking: .wait) == "Wait. Don't start yet; I'll follow up here.")
        #expect(ResolveDecision.draft("", picking: .cancel) == "Cancel. Drop this work.")
    }

    /// Every phrase must pass ⌘↩'s minimum, or a tap then ⌘↩ would beep.
    @Test func everyQuickDecisionTakesTheShortcut() {
        for quick in ResolveDecision.Quick.allCases {
            #expect(ResolveDecision(quick.text).allowsShortcut)
        }
    }

    @Test func quickDecisionReplacesAnotherOne() {
        #expect(ResolveDecision.draft("Go ahead.", picking: .cancel) == "Cancel. Drop this work.")
        #expect(ResolveDecision.draft(" Cancel. Drop this work.\n", picking: .goAhead) == "Go ahead.")
        #expect(ResolveDecision.draft("Go ahead.", picking: .goAhead) == "Go ahead.")
    }

    @Test func quickDecisionGoesInFrontOfATypedNote() {
        let note = "Run it after 6pm, ops is still deploying"
        #expect(ResolveDecision.draft(note, picking: .goAhead) == "Go ahead. \(note)")
        #expect(ResolveDecision.draft("  \(note)\n", picking: .goAhead) == "Go ahead. \(note)")
        // Picking again swaps the phrase and keeps the note, never stacking two phrases.
        #expect(
            ResolveDecision.draft("Go ahead. \(note)", picking: .wait) == "\(ResolveDecision.Quick.wait.text) \(note)")
        #expect(ResolveDecision.draft("Go ahead. \(note)", picking: .goAhead) == "Go ahead. \(note)")
        // A note on the next line is still a note after the phrase.
        #expect(ResolveDecision.draft("Go ahead.\n\(note)", picking: .cancel) == "Cancel. Drop this work. \(note)")
    }

    /// A note that only starts like a phrase is the person's own text, not a phrase to swap.
    @Test func noteThatStartsLikeAPhraseIsKept() {
        #expect(
            ResolveDecision.draft("Go ahead.Then ping me", picking: .cancel)
                == "Cancel. Drop this work. Go ahead.Then ping me")
        #expect(ResolveDecision.draft("Wait for ops", picking: .goAhead) == "Go ahead. Wait for ops")
    }
}
