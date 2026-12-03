import Foundation
import RigModel
import Testing

@testable import RigDomain

/// A row to `<person id>@<rig>` is a row to the person, as the daemon reads it (#21).
@Suite struct PersonAddressTests {
    let me = "artem@external"

    @Test func aRowToThePersonAtARigIsForYou() {
        let ask = item("ask", .pending, from: "orch-lead@openrig-app", to: "artem@openrig-app", updated: 2)
        var fyi = item("fyi", .pending, from: "orch-lead@openrig-app", to: "artem@kernel", updated: 1)
        fyi.humanIntent = "update"
        let seat = item("seat", .pending, from: "orch-lead@openrig-app", to: "artem-b1@openrig-app")
        #expect(forYou(ask, me: me) == .decision)
        #expect(forYou(fyi, me: me) == .update)
        #expect(forYou(seat, me: me) == nil)
        #expect(needsYou([fyi, ask, seat], me: me).map(\.id) == ["ask", "fyi"])
        #expect(forYou(ask, me: "human@host") == nil, "the unnamed person has no id to match")
    }

    @Test func aRowToThePersonAtAnotherRigIsListedElsewhere() {
        var fyi = item("fyi", .pending, from: "orch-lead@denkeeper", to: "artem@denkeeper", updated: 1)
        fyi.humanIntent = "update"
        let ask = item("ask", .pending, from: "orch-lead@denkeeper", to: "artem@denkeeper", updated: 2)
        #expect(forYouElsewhere([fyi, ask], me: me, excluding: "openrig-app").map(\.id) == ["ask", "fyi"])
        #expect(waiting(rows: [fyi, ask], me: me, attention: 0) == Waiting(asks: 1, fyis: 1))
    }

    /// The selected rig's read returns rows to its own addresses, whoever sent them, and the person's rows from every
    /// rig include the same row: it is listed once, under the selected rig.
    @Test func aRowFromAnotherRigToThePersonAtTheSelectedRigShowsOnce() {
        let row = item("ask", .pending, from: "orch-lead@denkeeper", to: "artem@openrig-app")
        let rigs: Set = ["openrig-app", "denkeeper"]
        // The app's composition: the selected rig's Needs you, then the rows from other rigs.
        let listed =
            needsYou([row], me: me) + elsewhereRows([row], me: me, selected: "openrig-app", rigs: rigs)
        #expect(listed.map(\.id) == ["ask"])
        // The sidebar counts it under the selected rig only.
        #expect(
            waiting(inRig: "denkeeper", rowsForMe: [row], me: me, selected: "openrig-app", attention: 0) == Waiting())
        #expect(
            waiting(inRig: "denkeeper", rowsForMe: [row], me: me, selected: "kernel", attention: 2)
                == Waiting(asks: 1, prompts: 2))
        #expect(elsewhereRows([row], me: me, selected: "kernel", rigs: rigs).map(\.id) == ["ask"])
        #expect(
            elsewhereRows([row], me: me, selected: "kernel", rigs: ["kernel"]).isEmpty, "a rig the app doesn't list")
        #expect(listedUnder(row, selected: "openrig-app") == "openrig-app")
        #expect(listedUnder(row, selected: "kernel") == "denkeeper", "otherwise under the sender's rig")
        #expect(listedUnder(row, selected: nil) == "denkeeper")
    }

    /// Each row counts in one rig's sidebar: a row to the person where Needs you lists it, a held row in its owner's.
    @Test func eachRowCountsInOneRig() {
        let toHere = item("to-here", .pending, from: "orch-lead@denkeeper", to: "artem@openrig-app")
        let held = item("held", .blocked, from: "lead@openrig-app", to: "dev@kernel", blockedOn: "external:pr")
        let rows = [toHere, held]
        #expect(waiting(rows.map { .qitem($0) }, me: me, rig: "openrig-app") == Waiting(asks: 1))
        for rig in ["denkeeper", "kernel"] {
            #expect(
                waiting(inRig: rig, rowsForMe: rows, me: me, selected: "openrig-app", attention: 0)
                    == (rig == "kernel" ? Waiting(asks: 1) : Waiting()), "\(rig)")
        }
        #expect(countedUnder(held, me: me, selected: "openrig-app") == "kernel")
        #expect(countedUnder(toHere, me: me, selected: "kernel") == "denkeeper")
    }

    @Test func aRowToThePersonsGatewayAddressIsListedUnderTheSender() {
        let row = item("ask", .pending, from: "orch-lead@denkeeper", to: "artem@external")
        #expect(listedUnder(row, selected: "openrig-app") == "denkeeper")
        #expect(listedUnder(row, selected: "denkeeper") == "denkeeper")
    }
}
