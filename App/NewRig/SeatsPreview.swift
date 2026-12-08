import RigCanvasLayout
import RigDomain
import RigModel
import SwiftUI

/// How the seats link: the draft laid out and wired by the rig canvas's own engine (`layoutRig`, `routeCanvas`,
/// `WireLayer`), at a smaller size, with arrows. Read-only: it follows the table as seats change.
struct SeatsPreview: View {
    let model: NewRigStore
    let draft: RigDraft
    /// The width it has. A wider graph scrolls sideways: text is never scaled.
    @State private var room: CGFloat = 0
    /// Scrolled to the right end: no fade there.
    @State private var atEnd = false

    static let title = "How these seats work together"

    /// The canvas's metrics, tightened for the step. The engine is the canvas's.
    static let metrics: LayoutMetrics = {
        var m = LayoutMetrics()
        m.seatWidth = 150
        // Name, runtime, model: one line each.
        m.defaultSeatHeight = 52
        m.podPadding = 8
        m.podHeader = 22
        m.seatGap = 8
        m.columnGap = 44
        m.podGap = 16
        m.margin = 10
        m.portInset = 14
        return m
    }()

    var body: some View {
        let graph = draft.previewGraph
        let layout = layoutRig(layoutInput(for: graph), metrics: Self.metrics)
        let routes = routeCanvas(layout, spec: previewWireRequests(for: graph), work: [])
        // Wires can run around a pod past the layout's margin: the frame takes them in too.
        let bounds = previewBounds(layout, routes: routes)
        let overflows = room > 0 && bounds.width > room + 0.5
        VStack(alignment: .leading, spacing: 8) {
            Text(Self.title).font(.headline)
            diagram(graph, layout: layout, routes: routes, bounds: bounds, fades: overflows && !atEnd)
            if overflows {
                Text("Scroll sideways to see every pod.").font(.caption).foregroundStyle(.secondary)
            }
            legend
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            room = $0
        }
    }

    private func diagram(
        _ graph: RigGraph, layout: CanvasLayout, routes: RouteResult, bounds: CGRect, fades: Bool
    ) -> some View {
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                ForEach(graph.pods) { pod in
                    if let frame = layout.pods[pod.id] {
                        PreviewPod(title: pod.label).frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
                WireLayer(routes: routes, selectedQItem: nil, arrowheads: previewArrowheads(for: graph), legible: true)
                ForEach(draft.seats) { seat in
                    if let frame = layout.seats[seat.id] {
                        PreviewSeat(name: seat.member, pod: seat.pod, lines: lines(seat))
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
            .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
            .offset(x: -bounds.minX, y: -bounds.minY)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentOffset.x + $0.containerSize.width >= $0.contentSize.width - 1
        } action: { _, end in
            atEnd = end
        }
        // Overlay scrollers stay hidden until scrolled: the fade says there is more to the right.
        .mask {
            HStack(spacing: 0) {
                Rectangle()
                if fades {
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 24)
                }
            }
        }
        // No wider than the graph, so a small one keeps a snug background.
        .frame(maxWidth: bounds.width, alignment: .leading)
        .frame(height: bounds.height)
        .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.title)
        // The wires are drawn, not elements: say them in the table's words.
        .accessibilityValue(draft.previewLinksText)
    }

    private func lines(_ seat: RigDraft.Seat) -> SeatCardLines {
        model.choices(for: seat.runtime).seatCard(
            runtime: seat.runtime, model: seat.model, roleModel: model.roleDefaults[seat.id]?.model)
    }

    /// Only the line styles this rig has, named by their verbs here, in the words of the table's links.
    @ViewBuilder private var legend: some View {
        let key = draft.previewKey
        if key.isEmpty {
            Text(RigDraft.noLinks).font(.caption).foregroundStyle(.secondary)
        } else {
            HStack(spacing: 12) {
                ForEach(key, id: \.words) { entry in
                    HStack(spacing: 4) {
                        LegendSwatch(style: WireStyle.legible(entry.kind), arrow: entry.arrow)
                        Text(entry.words)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Key: " + key.map { "\(Self.lineName($0)), \($0.words)" }.joined(separator: "; "))
        }
    }

    /// "Solid arrow", "dashed arrow", "dotted line".
    private static func lineName(_ entry: PreviewKeyEntry) -> String {
        let dash =
            switch entry.kind {
            case .delegates: "solid"
            case .observes: "dashed"
            default: "dotted"
            }
        return "\(dash) \(entry.arrow ? "arrow" : "line")"
    }
}

/// A pod as the canvas draws one, smaller, named as the table names it.
private struct PreviewPod: View {
    let title: String

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.quaternary.opacity(0.5))
            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            .overlay(alignment: .topLeading) {
                Text(title).font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary).lineLimit(1)
                    .padding(.horizontal, 8).frame(height: 22)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pod \(title)")
    }
}

/// A seat card: its name, its runtime, then its model, one line each.
private struct PreviewSeat: View {
    let name: String
    let pod: String
    let lines: SeatCardLines

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.caption.weight(.semibold))
            Group {
                Text(lines.runtime)
                if let model = lines.model { Text(model) }
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        // A long typed model ID keeps its start and its date.
        .truncationMode(.middle)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
        .help(lines.spoken)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) in pod \(pod), \(lines.spoken)")
    }
}
