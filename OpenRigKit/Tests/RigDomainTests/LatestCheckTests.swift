import Testing

@testable import RigDomain

@Suite struct LatestCheckTests {
    @Test func anOlderCheckFinishingLateIsDropped() {
        var check = LatestCheck<String>()
        let first = check.begin("a")
        let second = check.begin("b")
        #expect(!check.accepts(first))
        #expect(check.accepts(second))
    }

    @Test func aResultStandsOnlyForTheInputItChecked() {
        var check = LatestCheck<String>()
        #expect(!check.covers("a"), "nothing checked yet")
        _ = check.begin("a")
        #expect(check.covers("a"))
        #expect(!check.covers("b"), "edited since")
        #expect(!check.covers(nil))
    }
}
