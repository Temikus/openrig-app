import Foundation
import RigFixtures
import Testing

@testable import RigModel

@Suite struct HumanTests {
    @Test func humanAddressesMatchTheDaemon() {
        for address in ["human@host", "human@kernel", "human-artem@host", "human-a.b_c@kernel"] {
            #expect(Human.isAddress(address), "\(address)")
        }
        // operator-human@kernel is the TUI's pane, an ordinary seat: replies to it are typed into the TUI.
        for address in ["operator-human@kernel", "human@denkeeper", "humans@host", "human-@host", "sarah@external"] {
            #expect(!Human.isAddress(address), "\(address)")
        }
        #expect(Human.isAddress(Human.session))
        #expect(Human.isYou("human@kernel", me: "human@host") && !Human.isYou("human-sarah@host", me: "human@host"))
    }

    /// The daemon reads `<id>@<any rig>` as the registered person `<id>@external`.
    @Test func thePersonIsTheirIdAtAnyRig() {
        let me = "artem@external"
        for address in ["artem@external", "artem@openrig-app", "artem@kernel", "human@host", "human@kernel"] {
            #expect(Human.isYou(address, me: me), "\(address)")
        }
        for address in [
            "sam@external", "sam@openrig-app", "artem-b1@openrig-app", "orch-artem@openrig-app", "artem", "artem@",
            "@openrig-app",
        ] {
            #expect(!Human.isYou(address, me: me), "\(address)")
        }
    }

    /// Acting as the unnamed person, there is no id to match: only the unnamed addresses are the person.
    @Test func theUnnamedPersonHasNoIdAtOtherRigs() {
        for address in ["human@host", "human@kernel"] {
            #expect(Human.isYou(address, me: "human@host"), "\(address)")
        }
        for address in ["human@openrig-app", "artem@openrig-app", "human-artem@host"] {
            #expect(!Human.isYou(address, me: "human@host"), "\(address)")
        }
    }

    /// The daemon keeps a destination as the sender wrote it, so the person's rows are found at each address.
    @Test func thePersonIsReachedAtTheirAddressAndTheUnnamedOnes() {
        #expect(Human.addresses(of: "sam@external") == ["sam@external", "human@host", "human@kernel"])
        #expect(Human.addresses(of: "human@kernel") == ["human@kernel", "human@host"])
    }

    @Test func thePersonIsReadAtEachRig() {
        #expect(
            Human.addresses(of: "sam@external", rigs: ["openrig-app", "denkeeper", "openrig-app"]) == [
                "sam@external", "human@host", "human@kernel", "sam@openrig-app", "sam@denkeeper",
            ])
        // The unnamed person has no id, so no rig adds an address.
        #expect(Human.addresses(of: "human@host", rigs: ["openrig-app"]) == ["human@host", "human@kernel"])
    }
}

@Suite struct GatewayIdentityTests {
    /// Recorded from 0.7.11 after `rig gateway human add … --default` (name scrubbed).
    @Test func actsAsTheDefaultPerson() throws {
        let gateway = try RigFixtures.decode("gateway-participants", as: GatewayParticipants.self)
        #expect(gateway.defaultID == "sam")
        #expect(Human.address(in: gateway) == "sam@external")
    }

    @Test func fallsBackToTheUnnamedPerson() throws {
        let empty = try JSONDecoder().decode(
            GatewayParticipants.self, from: Data(#"{"ok":true,"participants":[],"default":null}"#.utf8))
        #expect(Human.address(in: empty) == "human@host")
        #expect(Human.address(in: nil) == "human@host")
        // A default whose row is missing still gets the gateway's address form.
        #expect(Human.address(in: GatewayParticipants(defaultID: "kim")) == "kim@external")
    }
}
