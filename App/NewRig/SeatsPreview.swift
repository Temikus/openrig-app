import RigCanvasLayout
import RigDomain
import RigModel
import SwiftUI

/// Seats' "who hands work to whom": the draft laid out and wired by the rig canvas's own engine (`layoutRig`,
/// `routeCanvas`, `WireLayer`), at a smaller size. Read-only: it follows the table as seats change.
struct SeatsPreview: View {
    let model: NewRigStore
    let draft: RigDraft
    /// The width it may take. A wider graph scrolls sideways: text is never scaled.
    let width: CGFloat

    /// The canvas's metrics, tightened for a side panel. The engine and the wire styles are the canvas's.
    static let metrics: LayoutMetrics = {
        var m = LayoutMetrics()
        m.seatWidth = 150
        // Name, then up to two lines of runtime and model.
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
        VStack(alignment: .leading, spacing: 8) {
            Text("Preview · who hands work to whom").font(.caption).foregroundStyle(.secondary)
            diagram(draft.previewGraph)
            legend
        }
        .frame(width: width, alignment: .leading)
    }

    private func diagram(_ graph: RigGraph) -> some View {
        let layout = layoutRig(layoutInput(for: graph), metrics: Self.metrics)
        let routes = routeCanvas(layout, spec: specWireRequests(for: graph), work: [])
        // Wires can run around a pod past the layout's margin: the frame takes them in too.
        let bounds = previewBounds(layout, routes: routes)
        let links = draft.previewLinksText
        return ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                ForEach(graph.pods) { pod in
                    if let frame = layout.pods[pod.id] {
                        PreviewPod(title: pod.label).frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
                WireLayer(routes: routes, selectedQItem: nil)
                ForEach(draft.seats) { seat in
                    if let frame = layout.seats[seat.id] {
                        PreviewSeat(name: seat.member, pod: seat.pod, line: line(seat))
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
            .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
            .offset(x: -bounds.minX, y: -bounds.minY)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // No wider than the graph, so a small one keeps a snug background.
        .frame(maxWidth: bounds.width, alignment: .leading)
        .frame(height: bounds.height)
        .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 10))
        .help(links)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview, who hands work to whom")
        // The wires are drawn, not elements: say them in the table's words.
        .accessibilityValue(links)
    }

    /// The card's second line, in the table's words: "Claude Code · Opus", "Claude Code default", "Terminal".
    private func line(_ seat: RigDraft.Seat) -> String {
        model.choices(for: seat.runtime).seatLine(
            runtime: seat.runtime, model: seat.model, roleModel: model.roleDefaults[seat.id]?.model)
    }

    /// The link words match the table's caption and Add Seat's Links ("lead hands work to build").
    private var legend: some View {
        HStack(spacing: 12) {
            let entries = [(WireKind.delegates, "hands work to"), (.observes, "can watch"), (.related, "other link")]
            ForEach(entries, id: \.0) { kind, label in
                HStack(spacing: 4) {
                    LegendSwatch(style: WireStyle.focused(kind))
                    Text(label)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Key: solid line, hands work to; dashed, can watch; dotted, other link")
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

/// A seat card: its name, then its runtime and model.
private struct PreviewSeat: View {
    let name: String
    let pod: String
    let line: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption.weight(.semibold)).lineLimit(1)
            Text(line).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
        .help(line)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) in pod \(pod), \(line.replacingOccurrences(of: " · ", with: ", "))")
    }
}
