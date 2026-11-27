import CoreGraphics
import Foundation
import RigCanvasLayout
import RigModel
import Yams

extension RigDraft {
    /// The draft as the rig canvas sees a live rig, for New Rig's Seats preview: one seat per draft seat, the pods
    /// they are in (with the template's labels), and every edge whose two seats are still in the draft, the
    /// template's and the added seats'. Feed it to `layoutInput` and `specWireRequests` as the canvas does.
    public var previewGraph: RigGraph {
        let labels = podLabels
        let pods = self.pods.map { RigModel.Pod(id: $0, logicalId: $0, label: labels[$0] ?? $0) }
        let seats = self.seats.map { seat in
            RigModel.Seat(
                id: seat.id, podID: seat.pod, logicalId: seat.id, runtime: seat.runtime,
                // A terminal seat runs no model, whatever the template said.
                model: seat.runtime == Runtime.terminal ? nil : seat.model)
        }
        let ids = Set(seats.map(\.id))
        var edges: [SpecEdge] = []
        var seen: Set<String> = []
        for edge in templateEdges + addedEdges where ids.contains(edge.from) && ids.contains(edge.to) {
            let id = "\(edge.from)>\(edge.kind)>\(edge.to)"
            guard seen.insert(id).inserted else { continue }
            edges.append(SpecEdge(id: id, source: edge.from, target: edge.to, kind: EdgeKind(rawValue: edge.kind)))
        }
        return RigGraph(pods: pods, seats: seats, edges: edges)
    }

    /// Each template pod's `label`.
    private var podLabels: [String: String] {
        guard let root = (try? Yams.compose(yaml: template))?.mapping else { return [:] }
        var labels: [String: String] = [:]
        for pod in root["pods"]?.sequence ?? [] {
            if let id = pod["id"]?.string, let label = pod["label"]?.string { labels[id] = label }
        }
        return labels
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
