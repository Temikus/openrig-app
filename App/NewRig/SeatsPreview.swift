import RigCanvasLayout
import RigDomain
import RigModel
import SwiftUI

/// Seats' "who hands work to whom": the draft laid out and wired by the rig canvas's own engine (`layoutRig`,
/// `routeCanvas`, `WireLayer`), at a smaller scale. Read-only: it follows the table as seats change.
struct SeatsPreview: View {
    let draft: RigDraft
    /// The width it may take.
    let width: CGFloat

    /// The canvas's metrics, shrunk for a side panel. The engine and the wire styles are the canvas's.
    static let metrics: LayoutMetrics = {
        var m = LayoutMetrics()
        m.seatWidth = 118
        m.defaultSeatHeight = 40
        m.podPadding = 8
        m.podHeader = 20
        m.seatGap = 8
        m.columnGap = 52
        m.podGap = 20
        m.margin = 10
        m.portInset = 14
        return m
    }()

    var body: some View {
        let graph = draft.previewGraph
        VStack(alignment: .leading, spacing: 8) {
            Text("Preview · who hands work to whom").font(.caption).foregroundStyle(.secondary)
            if graph.seats.isEmpty {
                Text("Seats appear here as you add them.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 10))
            } else {
                diagram(graph)
            }
            legend
        }
        .frame(width: width, alignment: .leading)
    }

    private func diagram(_ graph: RigGraph) -> some View {
        let layout = layoutRig(layoutInput(for: graph), metrics: Self.metrics)
        let routes = routeCanvas(layout, spec: specWireRequests(for: graph), work: [])
        // Wires can run around a pod past the layout's margin: the frame takes them in too.
        let bounds = previewBounds(layout, routes: routes)
        let size = bounds.size
        // Down to fit the panel, never up: at full size the text matches the table's captions.
        let scale = min(1, width / max(size.width, 1))
        return ZStack(alignment: .topLeading) {
            ForEach(graph.pods) { pod in
                if let frame = layout.pods[pod.id] {
                    PreviewPod(title: pod.label).frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
            }
            WireLayer(routes: routes, selectedQItem: nil)
            ForEach(graph.seats) { seat in
                if let frame = layout.seats[seat.id] {
                    PreviewSeat(seat: seat).frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .offset(x: -bounds.minX, y: -bounds.minY)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
        .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview")
        // The wires are drawn, not elements: say them, so VoiceOver (and a check through AX) can read them.
        .accessibilityValue(Self.describe(graph))
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach([(WireKind.delegates, "delegates to"), (.observes, "observes"), (.related, "other")], id: \.0) {
                kind, label in
                HStack(spacing: 4) {
                    LegendSwatch(style: WireStyle.focused(kind))
                    Text(label)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    /// "orch.lead delegates to dev.build; dev.qa is observed by review.r1".
    static func describe(_ graph: RigGraph) -> String {
        let lines = graph.edges.map { edge -> String in
            switch edge.kind {
            case .delegatesTo: "\(edge.source) delegates to \(edge.target)"
            case .canObserve: "\(edge.source) observes \(edge.target)"
            default: "\(edge.source) \(edge.kind.rawValue.replacingOccurrences(of: "_", with: " ")) \(edge.target)"
            }
        }
        return lines.isEmpty ? "No edges" : lines.joined(separator: "; ")
    }
}

/// A pod as the canvas draws one, smaller.
private struct PreviewPod: View {
    let title: String

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.quaternary.opacity(0.5))
            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            .overlay(alignment: .topLeading) {
                Text(title.uppercased()).font(.system(size: 9, weight: .semibold)).tracking(0.6)
                    .foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 8).frame(height: 20)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pod \(title)")
    }
}

/// A seat card: its id, then its model, or its runtime when the role picks the model.
private struct PreviewSeat: View {
    let seat: Seat

    var body: some View {
        let under = seat.model ?? seat.runtime.map(Runtime.label) ?? ""
        VStack(alignment: .leading, spacing: 1) {
            Text(seat.logicalId.split(separator: ".").last.map(String.init) ?? seat.logicalId)
                .font(.caption.weight(.semibold)).lineLimit(1)
            Text(under).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(seat.logicalId), \(under)")
    }
}
