import Foundation
import Testing

@testable import RigModel

/// The fields the app shows, decoded from answers recorded from rig 0.8.0. The decoders turn a renamed field into nil,
/// so each test names the value it expects.
@Suite struct Rig08Decoding {
    @Test func healthAndBind() throws {
        let health: DaemonHealth = try fixture("healthz-0.8")
        #expect(health.semver == "0.8.0")
        #expect(health.commit == "08516bc754890bf2eb87d6ea7f3de7384303d5ed")
        #expect(health.eventLoopHealthy == true)
        #expect(health.isHealthy)
        #expect(health.bind == .init(mode: "default", hosts: ["127.0.0.1"], tailscaleDetected: false))
        #expect(health.studioState == "ready")
        #expect(health.isStudioReady)
        #expect(health.compatibility == .tested)
    }

    @Test func rigList() throws {
        let rigs: [RigSummary] = try fixture("ps-0.8")
        #expect(rigs.map(\.name) == ["denkeeper", "kernel", "openrig-app", "demo"])
        #expect(rigs.map(\.status) == [.running, .stopped, .partial, .stopped])
        #expect(rigs.map(\.lifecycle) == [.attentionRequired, .stopped, .running, .recoverable])
        #expect(rigs.map(\.nodeCount) == [8, 4, 7, 9])
        #expect(rigs.map(\.runningCount) == [8, 0, 4, 0])
        #expect(rigs.map(\.activeCount) == [0, 0, 2, 0])
        #expect(rigs.map(\.attentionCount) == [8, 0, 0, 0])
        #expect(rigs[2].uptime == "8d 16h")
        #expect(rigs[2].latestSnapshot == "33s ago")
        #expect(rigs.allSatisfy { !$0.isArchived })
    }

    @Test func gatewayPeople() throws {
        let gateway: GatewayParticipants = try fixture("gateway-participants-0.8")
        #expect(gateway.participants == [.init(id: "sam", address: "sam@external", kind: "person")])
        #expect(gateway.defaultAddress == "sam@external")
    }
}

/// The app's own rig: four running seats and three stopped ones.
@Suite struct Rig08GraphDecoding {
    func seat(_ logicalId: String) throws -> Seat {
        let graph: RigGraph = try fixture("graph-openrig-app-0.8")
        return try #require(graph.seats.first { $0.logicalId == logicalId })
    }

    @Test func topology() throws {
        let graph: RigGraph = try fixture("graph-openrig-app-0.8")
        #expect(graph.pods.map(\.label).sorted() == ["Builders", "Merge queue", "Orchestration", "Reviewers"])
        #expect(graph.seats.count == 7)
        #expect(graph.edges.count { $0.kind == .delegatesTo } == 6)
        #expect(graph.edges.count { $0.kind == .canObserve } == 4)
        let podIDs = Set(graph.pods.map(\.id))
        #expect(graph.seats.allSatisfy { $0.podID.map(podIDs.contains) == true })
    }

    @Test func aWorkingSeat() throws {
        let b1 = try seat("dev.b1")
        #expect(b1.sessionName == "dev-b1@openrig-app")
        #expect(b1.kind == .agent)
        #expect(b1.runtime == "claude-code")
        #expect(b1.model == "claude-opus-5-5")
        #expect(b1.status == .running)
        #expect(b1.startupStatus == "ready")
        #expect(b1.tmuxPane == "%39")
        #expect(!b1.needsAttention)
        #expect(b1.resumeToken != nil)
        #expect(b1.work == WorkCounts(inProgress: 1))
        #expect(b1.currentQItems == [QItemRef(id: "qitem-20261220014659-6e988901", bodyExcerpt: "Body text.")])
        let activity = try #require(b1.activity)
        #expect(activity.state == .running)
        #expect(activity.reason == "user_prompt_submit")
        #expect(!activity.stale)
        #expect(activity.since == parseDaemonDate("2026-12-20T01:47:05.102Z"))
    }

    @Test func idleAndStaleSeats() throws {
        let lead = try seat("orch.lead")
        #expect(lead.activity?.state == .idle)
        #expect(lead.activity?.stale == false)
        let merge = try seat("merge.queue")
        #expect(merge.activity?.state == .unknown)
        #expect(merge.activity?.stale == true)
    }

    /// 0.8.0 sends no percentage for a running seat whose own status line is kept; a stopped one keeps its last.
    @Test func stoppedSeatsAndContextPercentage() throws {
        let review = try seat("review.code")
        #expect(review.status == .exited)
        #expect(review.startupStatus == nil)
        #expect(review.tmuxPane == nil)
        #expect(review.sessionName == "review-code@openrig-app", "named without a binding")
        #expect(review.contextUsedPercent == 10)
        #expect(try seat("dev.b1").contextUsedPercent == nil)
    }
}

@Suite struct Rig08QueueDecoding {
    func row(_ suffix: String) throws -> QItem {
        let rows: [QItem] = try fixture("queue-0.8")
        return try #require(rows.first { $0.id.hasSuffix(suffix) })
    }

    @Test func states() throws {
        let rows: [QItem] = try fixture("queue-0.8")
        #expect(rows.map(\.state) == [.inProgress, .pending, .handedOff, .done, .done, .blocked, .blocked])
    }

    @Test func aClaimedHandoff() throws {
        let row = try row("6e988901")
        #expect(row.source == "orch-lead@openrig-app")
        #expect(row.destination == "dev-b1@openrig-app")
        #expect(row.priority == "routine")
        #expect(row.summary == "Summary of 8901")
        #expect(row.body == "Body text.")
        #expect(row.tags == ["goal:rig-0.8"])
        #expect(row.handedOffFrom == "qitem-20261220014551-da1aaa86")
        #expect(row.chainOfRecord == ["qitem-20261220013859-35a6d3ec3e5c2a03", "qitem-20261220014551-da1aaa86"])
        #expect(row.created == parseDaemonDate("2026-12-20T01:46:59.252Z"))
        #expect(row.updated == parseDaemonDate("2026-12-20T01:47:04.674Z"))
        #expect(row.claimedAt == parseDaemonDate("2026-12-20T01:47:04.674Z"))
        #expect(!row.asksHuman)
    }

    @Test func aRowHandedOn() throws {
        let row = try row("da1aaa86")
        #expect(row.handedOffTo == "dev-b1@openrig-app")
        #expect(row.closureReason == "handed_off_to")
        #expect(row.closureTarget == "dev-b1@openrig-app")
    }

    @Test func anOpenQuestion() throws {
        let row = try row("6e39bf023c451835")
        #expect(row.destination == "sam@external")
        #expect(row.asksHuman)
        #expect(row.evidenceRef == "/Users/me/evidence.md")
        let question = try #require(row.openQuestions.first)
        #expect(row.openQuestions.count == 1)
        #expect(question.question == "Question 1?")
        #expect(question.options.map(\.id) == ["o1", "o2", "o3", "o4"])
        #expect(question.options.map(\.label) == ["Option 1", "Option 2", "Option 3", "Option 4"])
        #expect(question.options.map(\.recommended) == [true, nil, nil, nil])
    }

    @Test func answers() throws {
        let picked = try row("36cdff19d937edd3")
        #expect(picked.humanAnswers == ["q1": "o1", "q2": "o1"])
        #expect(picked.openQuestions.isEmpty)
        #expect(picked.closureReason == "no-follow-on")

        let typed = try row("c22e377fcc7b1303")
        #expect(typed.humanAnswers.count == 4)
        #expect(typed.humanAnswers["q1"] == .typedReply("Typed words.", placement: .wholeAsk, unansweredCount: 0))
        #expect(typed.humanAnswers["q2"] == .option("o3"))
        #expect(typed.openQuestions.isEmpty)
    }

    @Test func blockers() throws {
        #expect(try row("f963e5f7").blockedOn == "external:person-decision-pr602")
        #expect(try row("09bc8e468c7ad439").blockedOn == "qitem-20261111110308-f963e5f7")
    }
}

@Suite struct Rig08SeatStatusDecoding {
    /// No prompt was waiting on any seat when this was recorded, so the block is the daemon's "unavailable".
    @Test func seatStatus() throws {
        let report: SeatStatusReport = try fixture("seat-status-0.8")
        #expect(report.launchCwd == "/Users/me/Code/openrig-app")
        #expect(report.runtimeHome == "/Users/me/.claude")
        #expect(report.permissionStop == .unavailable)
    }

    /// A missing block also decodes as unavailable, so check that the daemon sent one.
    @Test func permissionStopIsSent() throws {
        let raw: [String: JSONValue] = try fixture("seat-status-0.8")
        guard case .object(let stop)? = raw["permission_stop"] else {
            Issue.record("no permission_stop")
            return
        }
        #expect(stop["state"] == .string("unavailable"))
        #expect(stop["command"] == .string("unavailable"))
    }
}

@Suite struct Rig08SpecDecoding {
    @Test func rigSpecs() throws {
        let specs: [SpecEntry] = try fixture("specs-rig-0.8")
        #expect(
            specs.map(\.name) == ["code-review", "pm", "research", "factory", "kernel", "secrets-manager", "starter"])
        #expect(specs.allSatisfy { $0.kind == "rig" && $0.isBuiltin && $0.summary?.isEmpty == false })
        #expect(specs.filter { $0.hasServices == true }.map(\.name) == ["secrets-manager"])
        #expect(specs[0].sourcePath.hasSuffix("/specs/rigs/focused/code-review/rig.yaml"))
    }

    @Test func agentSpecs() throws {
        let specs: [SpecEntry] = try fixture("specs-agent-0.8")
        #expect(specs.count == 16)
        #expect(specs.allSatisfy { $0.kind == "agent" && $0.isBuiltin })
        // New Rig finds OpenRig's shared resources by this name.
        #expect(specs.contains { $0.name == "shared" && $0.sourcePath.hasSuffix("/agents/shared/agent.yaml") })
    }

    @Test func specReview() throws {
        let review: SpecReview = try fixture("spec-review-0.8")
        #expect(review.name == "code-review")
        #expect(review.summary?.hasPrefix("Dual independent reviewers") == true)
        #expect(review.raw.hasPrefix("version: \"0.2\"\nname: code-review\n"))
        #expect(review.sourcePath.hasSuffix("/specs/rigs/focused/code-review/rig.yaml"))
    }
}
