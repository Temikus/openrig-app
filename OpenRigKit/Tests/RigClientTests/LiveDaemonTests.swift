import Foundation
import Testing

@testable import RigClient
@testable import RigModel

// Contract tests against the local daemon. The HTTP API is internal and undocumented,
// so these catch shape drift that the recorded fixtures cannot. They only read.
enum LiveDaemon {
    static let client = DaemonHTTP(baseURL: DaemonLocator().locate().baseURL, timeout: 2)

    static func isRunning() async -> Bool {
        (try? await client.health()) != nil
    }

    /// An answer as sent. The decoders turn a renamed field into nil, so only the raw answer shows it is gone.
    static func raw(_ path: String, query: [String: String] = [:]) async throws -> JSONValue {
        try await client.get(path, query: query)
    }

    /// The fields `QItem` reads. The daemon sends each one on every row, null when it has no value.
    static let rowKeys: Set<String> = [
        "qitemId", "sourceSession", "destinationSession", "state", "priority", "summary", "body", "tags", "blockedOn",
        "handedOffFrom", "handedOffTo", "closureReason", "closureTarget", "closureRequiredAt", "claimedAt", "tsCreated",
        "tsUpdated", "chainOfRecord", "resolution", "humanQuestions", "humanAnswers", "humanIntent", "evidenceRef",
    ]
    /// The fields `Seat` reads from a graph node's `data`.
    static let seatKeys: Set<String> = [
        "logicalId", "podLabel", "canonicalSessionName", "nodeKind", "runtime", "model", "status", "startupStatus",
        "agentActivity", "binding", "needsAttention", "heldReason", "contextUsedPercentage", "currentQitems",
        "pendingWorkCount", "inProgressWorkCount", "blockedWorkCount", "resumeToken",
    ]
    static let rigKeys: Set<String> = [
        "rigId", "name", "status", "lifecycleState", "nodeCount", "runningCount", "activeCount", "attentionCount",
        "uptime", "latestSnapshot", "isArchived",
    ]
}

extension JSONValue {
    fileprivate subscript(key: String) -> JSONValue? {
        if case .object(let fields) = self { fields[key] } else { nil }
    }
    fileprivate var items: [JSONValue] {
        if case .array(let items) = self { items } else { [] }
    }
    fileprivate var string: String? {
        if case .string(let text) = self { text } else { nil }
    }
    /// Which of `keys` this object doesn't have.
    fileprivate func missing(_ keys: Set<String>) -> [String] {
        guard case .object(let fields) = self else { return keys.sorted() }
        return keys.subtracting(fields.keys).sorted()
    }
}

@Suite(.enabled("needs a running rig daemon") { await LiveDaemon.isRunning() })
struct LiveDaemonTests {
    let client = LiveDaemon.client

    @Test func health() async throws {
        let health = try await client.health()
        #expect(health.isHealthy)
        #expect(health.semver?.isEmpty == false)
    }

    /// New Rig offers these as runtimes. A daemon older than the route has none, as New Rig reads it.
    @Test func communityHarnessesDecode() async throws {
        let found: CommunityHarnesses
        do {
            found = try await client.communityHarnesses()
        } catch .http(status: 404, _) {
            return
        }
        #expect(found.dir.hasSuffix("/community-harnesses"))
        for harness in found.harnesses {
            #expect(harness.usable == (harness.problem == nil), "\(harness.name)")
        }
    }

    @Test func everyRigAndItsGraphDecode() async throws {
        let rigs = try await client.rigs()
        for rig in rigs where !rig.isArchived {
            let graph = try await client.graph(rigID: rig.id)
            #expect(graph.seats.count == rig.nodeCount, "\(rig.name)")
            let podIDs = Set(graph.pods.map(\.id))
            for seat in graph.seats {
                #expect(seat.podID.map(podIDs.contains) == true, "\(rig.name)/\(seat.logicalId) has no pod")
                #expect(seat.sessionName != nil, "\(rig.name)/\(seat.logicalId) has no session name")
            }
            let seatIDs = Set(graph.seats.map(\.id))
            #expect(graph.edges.allSatisfy { seatIDs.contains($0.source) && seatIDs.contains($0.target) })
        }
    }

    /// The app's rig refresh relies on the daemon applying `rig` and `state` together.
    @Test func openRowsOfARigAreOpenAndInTheRig() async throws {
        let open: Set<QItemState> = [.pending, .inProgress, .blocked]
        for rig in try await client.rigs() where !rig.isArchived {
            let rows = try await client.openRows(rig: rig.name)
            for row in rows {
                #expect(open.contains(row.state), "\(rig.name): \(row.id) is \(row.state.rawValue)")
                #expect(
                    row.source.hasSuffix("@\(rig.name)") || row.destination.hasSuffix("@\(rig.name)"),
                    "\(rig.name): \(row.id) is \(row.source) → \(row.destination)")
            }
        }
    }

    /// History is topped up with `updatedSince`: every row returned is closed and updated at or after the time asked.
    @Test func closedRowsAreClosedAndUpdatedSinceTheTimeAsked() async throws {
        let since = Date.now.addingTimeInterval(-24 * 3600)
        for rig in try await client.rigs() where !rig.isArchived {
            let rows = try await client.closedRows(rig: rig.name, since: since)
            for row in rows {
                #expect(
                    !([.pending, .inProgress, .blocked] as Set<QItemState>).contains(row.state),
                    "\(rig.name): \(row.id) is \(row.state.rawValue)")
                #expect(
                    row.updated.map { $0 >= since.addingTimeInterval(-0.001) } == true,
                    "\(rig.name): \(row.id) updated \(String(describing: row.updated))")
            }
            let updated = rows.compactMap(\.updated)
            #expect(updated == updated.sorted(by: >), "\(rig.name): not newest-updated first")
        }
    }

    @Test func rigsAndSeatsCarryEveryFieldTheAppReads() async throws {
        for rig in try await LiveDaemon.raw("/api/ps").items {
            let id = try #require(rig["rigId"]?.string)
            #expect(rig.missing(LiveDaemon.rigKeys) == [], "\(id)")
            if rig["isArchived"] == .bool(true) { continue }
            let graph = try await LiveDaemon.raw("/api/rigs/\(id)/graph")
            for node in graph["nodes"]?.items ?? [] where node["type"] == .string("rigNode") {
                let data = try #require(node["data"])
                #expect(data.missing(LiveDaemon.seatKeys) == [], "\(data["canonicalSessionName"]?.string ?? id)")
            }
        }
    }

    @Test func blockedRowsAreBlocked() async throws {
        for row in try await client.blockedRows() { #expect(row.state == .blocked, "\(row.id)") }
    }

    @Test func activeRowsArePendingOrInProgress() async throws {
        for row in try await client.activeRows() {
            #expect([.pending, .inProgress].contains(row.state), "\(row.id) is \(row.state.rawValue)")
            #expect(!row.source.isEmpty && !row.destination.isEmpty && row.created != nil, "\(row.id)")
        }
    }

    @Test func rowsCarryEveryFieldTheAppReads() async throws {
        for state in ["blocked", "pending,in-progress", DaemonHTTP.closedStates] {
            let rows = try await LiveDaemon.raw("/api/queue/list", query: ["state": state, "limit": "50"]).items
            for row in rows {
                #expect(row.missing(LiveDaemon.rowKeys) == [], "\(row["qitemId"]?.string ?? "no id")")
            }
        }
    }

    /// The person's rows, and those of each address with an active row now.
    @Test func openRowsToAnAddressAreOpenAndToIt() async throws {
        let person = Human.address(in: try await client.participants())
        let addresses = Set(try await client.activeRows().map(\.destination)).union([person])
        for address in addresses {
            for row in try await client.openRows(to: address) {
                #expect(row.destination == address, "\(row.id)")
                #expect([.pending, .inProgress, .blocked].contains(row.state), "\(row.id) is \(row.state.rawValue)")
            }
        }
    }

    /// Closed rows, because an open one can change between the two reads.
    @Test func oneRowReadsAsItDoesInTheListAndSaysWhoClosedIt() async throws {
        let since = Date.now.addingTimeInterval(-30 * 24 * 3600)
        for rig in try await client.rigs() where !rig.isArchived {
            guard let listed = try await client.closedRows(rig: rig.name, since: since, limit: 1).first else {
                continue
            }
            let row = try await client.qitem(id: listed.id)
            #expect(row == listed)
            let raw = try await LiveDaemon.raw("/api/queue/\(listed.id)")
            #expect(raw.missing(LiveDaemon.rowKeys) == [], "\(listed.id)")
            #expect(try await client.closedBy(qitem: listed.id) != nil, "\(listed.id)")
        }
    }

    @Test func everySeatStatusDecodes() async throws {
        for rig in try await client.rigs() where !rig.isArchived {
            for seat in try await client.graph(rigID: rig.id).seats {
                let session = try #require(seat.sessionName)
                let status = try await client.seatStatus(session: session)
                #expect(status.launchCwd?.hasPrefix("/") == true, "\(session)")
                if seat.runtime == "claude-code" {
                    #expect(status.runtimeHome?.hasPrefix("/") == true, "\(session)")
                }
                // A missing block decodes as unavailable, so look at the answer itself.
                let raw = try await LiveDaemon.raw("/api/seat/status/\(session)")
                #expect(raw["permission_stop"]?.missing(["state", "command"]) == [], "\(session)")
            }
        }
    }

    @Test func everyWorkflowDecodesWhole() async throws {
        let raw = try await LiveDaemon.raw("/api/workflow/list").items
        let workflows = try await client.workflows()
        #expect(workflows.count == raw.count)
        let rawByID = Dictionary(raw.map { ($0["instanceId"]?.string, $0) }) { first, _ in first }
        for workflow in workflows {
            guard let sent = rawByID[workflow.id] else { continue }
            #expect(sent.missing(["status", "boundRig", "frontierPackets"]) == [], "\(workflow.id)")
            // A step that doesn't decode is dropped, so count them.
            let spec = sent["startedSpec"]?["spec"]
            #expect(!workflow.spec.steps.isEmpty, "\(workflow.id)")
            #expect(workflow.spec.steps.count == spec?["steps"]?.items.count, "\(workflow.id)")
            #expect(workflow.spec.steps.allSatisfy { workflow.spec.roles[$0.role] != nil }, "\(workflow.id)")
        }
    }

    @Test func participantsDecode() async throws {
        let raw = try await LiveDaemon.raw("/api/gateway/participants")
        #expect(raw.missing(["participants", "default"]) == [])
        let gateway = try await client.participants()
        #expect(gateway.participants.count == raw["participants"]?.items.count)
        #expect(gateway.defaultID == raw["default"]?["id"]?.string)
    }

    /// New Rig starts from these: it hides managed apps and reads each rig spec's text.
    @Test func everyRigSpecAndItsReviewDecode() async throws {
        let specs = try await client.rigSpecs()
        #expect(specs.contains { $0.isBuiltin && $0.hasServices == true }, "no managed app among the built-in rigs")
        for spec in specs {
            #expect(spec.kind == "rig", "\(spec.name)")
            let review = try await client.specReview(id: spec.id)
            #expect(review.name == spec.name)
            #expect(review.sourcePath == spec.sourcePath, "\(spec.name)")
            #expect(!review.raw.isEmpty, "\(spec.name)")
        }
    }

    /// New Rig offers these as roles, and finds OpenRig's shared resources by the built-in spec named "shared".
    @Test func agentSpecsDecode() async throws {
        let specs = try await client.agentSpecs()
        #expect(specs.contains { $0.isBuiltin && $0.name == "shared" })
        for spec in specs {
            #expect(spec.kind == "agent", "\(spec.name)")
            #expect(spec.sourcePath.hasPrefix("/"), "\(spec.name)")
        }
    }

    @Test func unknownRigIs404() async throws {
        await #expect(throws: DaemonError.http(status: 404, path: "/api/rigs/no-such-rig/graph")) {
            try await client.graph(rigID: "no-such-rig")
        }
    }
}
