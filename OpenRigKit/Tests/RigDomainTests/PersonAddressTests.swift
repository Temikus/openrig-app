import Foundation
import RigModel
import Testing

@testable import RigDomain

/// A row to `<person id>@<rig>` is a row to the person, as the daemon reads it (#21).
@Suite struct PersonAddressTests {
    let me = "artem@external"

    @Test func aRowToThePersonAtARigIsForYou() {
        let decision = item("decision", .pending, from: "orch-lead@openrig-app", to: "artem@openrig-app", updated: 2)
        var fyi = item("fyi", .pending, from: "orch-lead@openrig-app", to: "artem@kernel", updated: 1)
        fyi.humanIntent = "update"
        let seat = item("seat", .pending, from: "orch-lead@openrig-app", to: "artem-b1@openrig-app")
        #expect(forYou(decision, me: me) == .decision)
        #expect(forYou(fyi, me: me) == .update)
        #expect(forYou(seat, me: me) == nil)
        #expect(needsYou([fyi, decision, seat], me: me).map(\.id) == ["decision", "fyi"])
        #expect(forYou(decision, me: "human@host") == nil, "the unnamed person has no id to match")
    }

    @Test func aRowToThePersonAtAnotherRigIsListedElsewhere() {
        var fyi = item("fyi", .pending, from: "orch-lead@denkeeper", to: "artem@denkeeper", updated: 1)
        fyi.humanIntent = "update"
        let decision = item("decision", .pending, from: "orch-lead@denkeeper", to: "artem@denkeeper", updated: 2)
        #expect(forYouElsewhere([fyi, decision], me: me, excluding: "openrig-app").map(\.id) == ["decision", "fyi"])
        #expect(waiting(rows: [fyi, decision], me: me, attention: 0) == Waiting(decisions: 1, fyis: 1))
    }

    /// The selected rig's read returns rows to its own addresses, whoever sent them, and the person's rows from every
    /// rig include the same row: it is listed once, under the selected rig.
    @Test func aRowFromAnotherRigToThePersonAtTheSelectedRigShowsOnce() {
        let row = item("decision", .pending, from: "orch-lead@denkeeper", to: "artem@openrig-app")
        let rigs: Set = ["openrig-app", "denkeeper"]
        // The app's composition: the selected rig's Needs you, then the rows from other rigs.
        let listed =
            needsYou([row], me: me) + elsewhereRows([row], me: me, selected: "openrig-app", rigs: rigs)
        #expect(listed.map(\.id) == ["decision"])
        // The sidebar counts it under the selected rig only.
        #expect(
            waiting(inRig: "denkeeper", rowsForMe: [row], me: me, selected: "openrig-app", attention: 0) == Waiting())
        #expect(
            waiting(inRig: "denkeeper", rowsForMe: [row], me: me, selected: "kernel", attention: 2)
                == Waiting(decisions: 1, prompts: 2))
        #expect(elsewhereRows([row], me: me, selected: "kernel", rigs: rigs).map(\.id) == ["decision"])
        #expect(
            elsewhereRows([row], me: me, selected: "kernel", rigs: ["kernel"]).isEmpty, "a rig the app doesn't list")
        #expect(listedUnder(row, selected: "openrig-app") == "openrig-app")
        #expect(listedUnder(row, selected: "kernel") == "denkeeper", "otherwise under the sender's rig")
        #expect(listedUnder(row, selected: nil) == "denkeeper")
    }

    @Test func aRowToThePersonsGatewayAddressIsListedUnderTheSender() {
        let row = item("decision", .pending, from: "orch-lead@denkeeper", to: "artem@external")
        #expect(listedUnder(row, selected: "openrig-app") == "denkeeper")
        #expect(listedUnder(row, selected: "denkeeper") == "denkeeper")
    }
}
