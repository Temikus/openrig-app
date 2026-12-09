import CoreGraphics
import Foundation
import RigCanvasLayout
import RigModel

extension RigDraft {
    /// The draft as the rig canvas sees a live rig, for New Rig's Seats preview: one seat per draft seat, the pods
    /// they are in, and `previewEdges`. Feed it to `layoutInput` and `specWireRequests` as the canvas does.
    /// A pod's label is its id, as the Seats table shows it, not the template's `label`.
    public var previewGraph: RigGraph {
        let pods = self.pods.map { RigModel.Pod(id: $0, logicalId: $0, label: $0) }
        let seats = self.seats.map { seat in
            RigModel.Seat(
                id: seat.id, podID: seat.pod, logicalId: seat.id, runtime: seat.runtime,
                // A terminal seat runs no model, whatever the template said.
                model: seat.runtime == Runtime.terminal ? nil : seat.model)
        }
        let edges = previewEdges.map { edge in
            SpecEdge(
                id: "\(edge.from)>\(edge.kind)>\(edge.to)", source: edge.from, target: edge.to,
                kind: EdgeKind(rawValue: edge.kind))
        }
        return RigGraph(pods: pods, seats: seats, edges: edges)
    }

    /// The template's and the added seats' edges whose two seats are still in the draft, each once. A seat's link to
    /// itself is left out, as `specWireRequests` draws no wire for it.
    public var previewEdges: [Edge] {
        let ids = Set(seats.map(\.id))
        var seen: Set<Edge> = []
        return (templateEdges + addedEdges).filter {
            $0.from != $0.to && ids.contains($0.from) && ids.contains($0.to) && seen.insert($0).inserted
        }
    }

    /// The preview's links in plain words, as VoiceOver reads them: "lead hands work to build; …".
    public var previewLinksText: String {
        let edges = previewEdges
        return edges.isEmpty ? Self.noLinks : edges.map(\.plainWords).joined(separator: "; ")
    }

    public static let noLinks = "No links between these seats yet."

    /// The preview's key: one entry per line style present, named by the verbs it stands for here.
    /// Dotted lines split in two: with an arrow ("takes problems to / is started by") and without ("works with").
    public var previewKey: [PreviewKeyEntry] {
        var entries: [PreviewKeyEntry] = []
        for edge in previewEdges {
            let kind = edge.wireKind
            let arrow = edge.hasArrow
            if let i = entries.firstIndex(where: { $0.kind == kind && $0.arrow == arrow }) {
                if !entries[i].verbs.contains(edge.verb) { entries[i].verbs.append(edge.verb) }
            } else {
                entries.append(PreviewKeyEntry(kind: kind, arrow: arrow, verbs: [edge.verb]))
            }
        }
        let order: [WireKind] = [.delegates, .observes, .related]
        let rank = { (entry: PreviewKeyEntry) in
            (order.firstIndex(of: entry.kind) ?? order.count, entry.arrow ? 0 : 1)
        }
        return entries.sorted { rank($0) < rank($1) }
    }
}

/// A line style in the preview's key and the verbs it stands for.
public struct PreviewKeyEntry: Sendable, Equatable, Identifiable {
    public var kind: WireKind
    public var arrow: Bool
    public var verbs: [String]

    /// The key has one entry per line style: kind and arrow.
    public var id: String { "\(kind.rawValue)-\(arrow)" }

    /// "takes problems to / is started by".
    public var words: String { verbs.joined(separator: " / ") }
}

extension RigDraft.Edge {
    /// The canvas's line style for this kind (`specWireRequests`).
    var wireKind: WireKind {
        switch kind {
        case "delegates_to": .delegates
        case "can_observe": .observes
        default: .related
        }
    }

    /// Every kind reads one way but `collaborates_with`, which runs both ways.
    var hasArrow: Bool { kind != "collaborates_with" }
}

/// The preview's wires: the canvas's, except a watch line runs from the watcher to the seat it watches, so its arrow
/// reads as the table's "r1 can watch qa". The canvas runs it the other way (`specWireRequests`).
public func previewWireRequests(for graph: RigGraph) -> [WireRequest] {
    specWireRequests(for: graph).map { request in
        guard request.kind == .observes else { return request }
        return WireRequest(id: request.id, source: request.target, target: request.source, kind: request.kind)
    }
}

/// The wires the preview ends with an arrow: every edge but `collaborates_with`.
public func previewArrowheads(for graph: RigGraph) -> Set<String> {
    Set(graph.edges.filter { $0.kind.rawValue != "collaborates_with" }.map(\.id))
}

/// A seat card's lines under its name, in the Seats table's words: the runtime ("Claude Code"), then the model
/// ("Opus", "Opus (role's model)"). With no model to name, the runtime line is the table's ("Claude Code default").
public struct SeatCardLines: Sendable, Equatable {
    public var runtime: String
    public var model: String?

    public init(runtime: String, model: String? = nil) {
        self.runtime = runtime
        self.model = model
    }

    /// Both lines, as VoiceOver reads them: "Claude Code, Opus".
    public var spoken: String { [runtime, model].compactMap { $0 }.joined(separator: ", ") }
}

extension ModelChoices {
    /// `roleModel` is the role's own model, which the seat runs when it sets none.
    public func seatCard(runtime: String, model: String?, roleModel: String?) -> SeatCardLines {
        let name = Runtime.label(runtime)
        if ["stub", Runtime.terminal].contains(runtime) { return SeatCardLines(runtime: name) }
        if let model {
            let label = models(including: model).first { $0.id == model }?.label ?? model
            return SeatCardLines(runtime: name, model: label)
        }
        if roleModel != nil {
            return SeatCardLines(runtime: name, model: roleDefault(model: roleModel, runtime: runtime))
        }
        return SeatCardLines(runtime: roleDefault(model: nil, runtime: runtime))
    }
}

/// The area a laid-out preview needs: the pods and seats, and every wire, which the router can send around a pod
/// past the layout's margin. `padding` keeps a wire off the edge.
public func previewBounds(_ layout: CanvasLayout, routes: RouteResult, padding: CGFloat = 8) -> CGRect {
    var bounds = layout.bounds
    for point in routes.wires.flatMap(\.points) {
        bounds = bounds.union(
            CGRect(x: point.x - padding, y: point.y - padding, width: padding * 2, height: padding * 2))
    }
    return bounds
}

/// A laid-out preview moved so `previewBounds` starts at the origin. The wires are drawn in a view that starts there,
/// so a wire routed past the margin, at a negative x or y, would otherwise be cut off.
public struct PlacedPreview: Sendable, Equatable {
    public var layout: CanvasLayout
    public var routes: RouteResult
    public var size: CGSize

    public init(_ layout: CanvasLayout, routes: RouteResult, padding: CGFloat = 8) {
        let bounds = previewBounds(layout, routes: routes, padding: padding)
        let dx = -bounds.minX
        let dy = -bounds.minY
        func move(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
        var layout = layout
        layout.pods = layout.pods.mapValues { $0.offsetBy(dx: dx, dy: dy) }
        layout.seats = layout.seats.mapValues { $0.offsetBy(dx: dx, dy: dy) }
        layout.bounds = layout.bounds.offsetBy(dx: dx, dy: dy)
        var routes = routes
        for i in routes.wires.indices { routes.wires[i].points = routes.wires[i].points.map(move) }
        routes.junctions = routes.junctions.map(move)
        self.layout = layout
        self.routes = routes
        size = bounds.size
    }
}
