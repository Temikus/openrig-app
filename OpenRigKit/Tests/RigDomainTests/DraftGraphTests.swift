import CoreGraphics
import Foundation
import RigCanvasLayout
import RigModel
import Testing

@testable import RigDomain

/// The Seats preview (rig builder, slice 5): the draft as the canvas sees a rig.
@Suite struct DraftGraphTests {
    func factory() throws -> RigDraft { try RigDraft(template: RigDraftTests.template, folder: RigDraftTests.folder) }

    func edges(_ graph: RigGraph) -> [String] { graph.edges.map { "\($0.source) \($0.kind.rawValue) \($0.target)" } }

    @Test func oneNodePerSeatInItsPod() throws {
        let graph = try factory().previewGraph
        #expect(graph.seats.map(\.id) == ["orch.lead", "dev.build", "dev.qa", "review.r1"])
        #expect(graph.pods.map(\.id) == ["orch", "dev", "review"])
        #expect(graph.seats(in: "dev").map(\.id) == ["dev.build", "dev.qa"])
        let build = try #require(graph.seats.first { $0.id == "dev.build" })
        #expect(build.runtime == "claude-code")
        #expect(build.model == "opus")
    }

    @Test func edgesKeepTheirKindsAndQualifiedEnds() throws {
        #expect(
            edges(try factory().previewGraph) == [
                "dev.build delegates_to dev.qa", "orch.lead delegates_to dev.build", "orch.lead delegates_to dev.qa",
                "review.r1 can_observe dev.qa",
            ])
    }

    @Test func aRemovedSeatTakesItsEdges() throws {
        var draft = try factory()
        draft.remove("dev.qa")
        let graph = draft.previewGraph
        #expect(!graph.seats.contains { $0.id == "dev.qa" })
        #expect(edges(graph) == ["orch.lead delegates_to dev.build"])
        draft.remove("review.r1")
        #expect(!draft.previewGraph.pods.contains { $0.id == "review" }, "an emptied pod goes")
    }

    @Test func anAddedSeatBringsItsEdgesAndANewPod() throws {
        var draft = try factory()
        let seat = RigDraft.Seat.added(pod: "checks", member: "r2", role: "/roles/reviewer", runtime: "codex")
        draft.add(
            seat,
            edges: [
                .init(kind: "delegates_to", from: "orch.lead", to: "checks.r2"),
                .init(kind: "can_observe", from: "checks.r2", to: "dev.build"),
            ])
        let graph = draft.previewGraph
        #expect(graph.pods.last?.id == "checks")
        #expect(graph.pods.last?.label == "checks")
        #expect(edges(graph).suffix(2) == ["orch.lead delegates_to checks.r2", "checks.r2 can_observe dev.build"])
        draft.remove("checks.r2")
        #expect(!edges(draft.previewGraph).contains { $0.contains("checks.r2") })
    }

    @Test func aTerminalSeatShowsNoModel() throws {
        var draft = try factory()
        let i = try #require(draft.seats.firstIndex { $0.id == "dev.build" })
        draft.seats[i].runtime = Runtime.terminal
        #expect(draft.previewGraph.seats.first { $0.id == "dev.build" }?.model == nil)
    }

    /// The canvas's own layout and wires take it: every seat placed, every edge a wire.
    @Test func theCanvasLaysItOut() throws {
        let graph = try factory().previewGraph
        let layout = layoutRig(layoutInput(for: graph))
        #expect(Set(layout.seats.keys) == Set(graph.seats.map(\.id)))
        let routes = routeCanvas(layout, spec: specWireRequests(for: graph), work: [])
        #expect(routes.wires.count == graph.edges.count)
        // can_observe runs from the watched seat to its observer, as on the canvas.
        #expect(specWireRequests(for: graph).contains { $0.source == "dev.qa" && $0.target == "review.r1" })
    }

    /// Seen live: a wire routed around a pod ran past the margin and was cut off at the preview's edge.
    @Test func theBoundsTakeInEveryWire() throws {
        let graph = try factory().previewGraph
        let layout = layoutRig(layoutInput(for: graph))
        var routes = routeCanvas(layout, spec: specWireRequests(for: graph), work: [])
        routes.wires[0].points.append(CGPoint(x: layout.bounds.minX - 40, y: layout.bounds.minY - 30))
        let bounds = previewBounds(layout, routes: routes, padding: 8)
        #expect(bounds.contains(layout.bounds))
        #expect(bounds.minX == layout.bounds.minX - 48)
        #expect(bounds.minY == layout.bounds.minY - 38)
    }

    /// The table names a pod by its id, so the preview does too, not by the template's `label`.
    @Test func aPodIsNamedByItsIdAsInTheTable() throws {
        let yaml = RigDraftTests.template.replacingOccurrences(
            of: "  - id: dev\n", with: "  - id: dev\n    label: Project\n")
        #expect(yaml.contains("label: Project"))
        let graph = try RigDraft(template: yaml, folder: RigDraftTests.folder).previewGraph
        #expect(graph.pods.map(\.label) == ["orch", "dev", "review"])
    }

    /// The same words as the table's caption and Add Seat's Links.
    @Test func linksReadInPlainWords() throws {
        var draft = try factory()
        #expect(
            draft.previewLinksText
                == "build hands work to qa; lead hands work to build; lead hands work to qa; r1 can watch qa")
        draft.remove("dev.qa")
        draft.remove("dev.build")
        #expect(draft.previewLinksText == "No links")
    }

    /// An added edge the template already has is said once.
    @Test func aRepeatedEdgeIsSaidOnce() throws {
        var draft = try factory()
        let seat = RigDraft.Seat.added(pod: "dev", member: "qa2", role: "/roles/qa", runtime: "codex")
        draft.add(
            seat,
            edges: [
                .init(kind: "delegates_to", from: "dev.build", to: "dev.qa"),
                .init(kind: "delegates_to", from: "dev.build", to: "dev.qa2"),
            ])
        #expect(draft.previewEdges.filter { $0.from == "dev.build" && $0.to == "dev.qa" }.count == 1)
        #expect(draft.previewEdges.last == .init(kind: "delegates_to", from: "dev.build", to: "dev.qa2"))
    }

    /// A card's second line, in the table's words: the model's label, never its bare id.
    @Test func aCardNamesRuntimeAndModelAsTheTableDoes() {
        let claude = ModelChoices(models: [.init(id: "opus", label: "Opus"), .init(id: "sonnet", label: "Sonnet")])
        #expect(claude.seatLine(runtime: "claude-code", model: "opus", roleModel: nil) == "Claude Code · Opus")
        #expect(
            claude.seatLine(runtime: "claude-code", model: nil, roleModel: "sonnet")
                == "Claude Code · Sonnet (role's model)")
        #expect(claude.seatLine(runtime: "claude-code", model: nil, roleModel: nil) == "Claude Code default")
        #expect(
            claude.seatLine(runtime: "claude-code", model: "claude-opus-5-5", roleModel: nil)
                == "Claude Code · claude-opus-5-5", "a typed ID shows as typed, as in the pop-up")
        #expect(ModelChoices().seatLine(runtime: "codex", model: nil, roleModel: nil) == "Codex default")
    }

    @Test func aTerminalOrStubCardNamesOnlyItsRuntime() {
        let claude = ModelChoices(models: [.init(id: "opus", label: "Opus")])
        #expect(claude.seatLine(runtime: Runtime.terminal, model: "opus", roleModel: "opus") == "Terminal")
        #expect(claude.seatLine(runtime: "stub", model: nil, roleModel: nil) == "Stub (test)")
    }

    @Test func aBlankDraftIsAnEmptyGraph() {
        #expect(RigDraft.blank().previewGraph == RigGraph())
    }
}
