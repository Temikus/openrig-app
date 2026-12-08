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

    /// The template's and the added seats' edges whose two seats are still in the draft, each once.
    public var previewEdges: [Edge] {
        let ids = Set(seats.map(\.id))
        var seen: Set<Edge> = []
        return (templateEdges + addedEdges).filter {
            ids.contains($0.from) && ids.contains($0.to) && seen.insert($0).inserted
        }
    }

    /// The preview's links in plain words, as VoiceOver and its tooltip read them: "lead hands work to build; …".
    public var previewLinksText: String {
        let edges = previewEdges
        return edges.isEmpty ? "No links" : edges.map(\.plainWords).joined(separator: "; ")
    }
}

extension ModelChoices {
    /// A seat's runtime and model as the preview's card shows them, in the Seats table's words: "Claude Code · Opus",
    /// "Claude Code · Opus (role's model)", "Claude Code default", "Terminal". `roleModel` is the role's own model.
    public func seatLine(runtime: String, model: String?, roleModel: String?) -> String {
        let name = Runtime.label(runtime)
        if ["stub", Runtime.terminal].contains(runtime) { return name }
        if let model { return "\(name) · \(models(including: model).first { $0.id == model }?.label ?? model)" }
        if roleModel != nil { return "\(name) · \(roleDefault(model: roleModel, runtime: runtime))" }
        return roleDefault(model: nil, runtime: runtime)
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
