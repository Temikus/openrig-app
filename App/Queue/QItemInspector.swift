import RigDomain
import RigModel
import SwiftUI

struct QItemInspector: View {
    let item: QItem
    @Environment(RigStore.self) private var rig
    @Environment(SelectionStore.self) private var selection
    @Environment(AppStore.self) private var app
    /// Who finished a closed row, from its transitions: the row itself doesn't say.
    @State private var closedBy: String?
    /// Found off the main thread after the inspector shows; the view is rebuilt per row, so none carry over.
    @State private var images: RowImages?

    /// "Approved by you · 11:42".
    private func endedLine(_ ended: Outcome) -> String {
        var parts = [ended.label]
        if let closedBy {
            let who = rig.displayName(session: closedBy)
            parts[0] += " by \(who == "You" ? "you" : who)"
        }
        if let updated = item.updated { parts.append(closedAt(updated)) }
        return parts.joined(separator: " · ")
    }

    /// Without the whole replies while the panel below shows them, so they appear and read once.
    private var recordedAnswers: RecordedAnswers {
        var answers = RecordedAnswers(item)
        if let kind = forYou(item, me: rig.me), ForYouPanel.showsReplies(item, kind: kind) { answers.replies = [] }
        return answers
    }

    /// As the card and `StatusTag` read it: a closed row keeps its blocker but waits on nobody.
    private var needsYou: Bool {
        workStatus(item, me: rig.me).needsYou || forYou(item, me: rig.me) == .decision
    }

    var body: some View {
        // Redraws every 30 s so "Created 3 minutes ago" stays true.
        TimelineView(.periodic(from: .now, by: 30)) { _ in content }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        // The short id, as on the card; the full one is in its tooltip and Copy ID.
                        Text(shortQItemID(item.id)).font(.callout.monospaced()).foregroundStyle(.secondary)
                            .help(item.id)
                            .contextMenu {
                                Button("Copy ID") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(item.id, forType: .string)
                                }
                            }
                        Spacer()
                        StatusTag(
                            status: workStatus(item, me: rig.me), overdue: isOverdue(item, now: .now),
                            forYou: forYou(item, me: rig.me), outcome: outcome(item),
                            rigStopped: app.stoppedRig(of: item) != nil)
                    }
                    Text(item.summary.isEmpty ? "No summary" : item.summary)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                    if let ended = outcome(item) {
                        Text(endedLine(ended)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                // Keyed on the outcome too: answering the selected row closes it without changing its id.
                .task(id: "\(item.id) \(outcome(item)?.label ?? "open")") {
                    closedBy = nil
                    guard outcome(item) != nil else { return }
                    closedBy = try? await rig.client.closedBy(qitem: item.id)
                }

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    row("Owner", rig.displayName(session: item.destination))
                    row("From", rig.displayName(session: item.source))
                    if let closeBy = item.closeBy {
                        row("Close by", closeBy.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let priority = item.priority { row("Priority", priority) }
                    if let created = item.created { row("Created", relative(created)) }
                    if let updated = item.updated { row("Updated", relative(updated)) }
                    if let blocked = item.blockedOn {
                        GridRow {
                            Text("Blocked on").foregroundStyle(.secondary)
                            // As the person sees it: a row held on their own rig address is on them, not a seat.
                            switch Human.isYou(blocked, me: rig.me) ? .outside(blocked) : Blocker(ref: blocked) {
                            case .qitem(let id):
                                // A link, and the same short id the card's "on q-…" link uses.
                                Button(shortQItemID(id)) { selection.select(qitem: id) }
                                    .buttonStyle(.link)
                                    .help(id)
                            case .seat(let session):
                                Text(rig.displayName(session: session)).textSelection(.enabled).help(session)
                            case .outside(let ref):
                                // A person or event, not a row: shortQItemID would turn "artem@external" into "q-rnal".
                                let stopped = app.stoppedRig(of: item) != nil
                                Text(Human.isYou(ref, me: rig.me) ? "You" : ref)
                                    .foregroundStyle(needsYou && !stopped ? Color.attention : .primary)
                                    .textSelection(.enabled)
                                    .help(needsYou && stopped ? "\(ref)\nIts rig is stopped." : ref)
                            }
                        }
                    }
                    if let hop = rig.nextHop(for: item.id) {
                        row("Next", "\(hop.nextStepID) · \(rig.displayName(session: hop.owner))")
                    }
                    if let resolution = item.resolution { row("Resolution", resolution) }
                }
                .font(.callout)

                // The answers recorded on the row, under each full question; long questions would stretch the grid
                // above. A reply to the whole decision comes first, on its own.
                let answers = recordedAnswers
                if !answers.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Answers").font(.headline)
                        ForEach(answers.replies, id: \.filedUnder) { WholeReplyView(reply: $0) }
                        ForEach(answers.answered, id: \.question.id) { answered in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(answered.question.question).foregroundStyle(.secondary)
                                Text(answered.text).textSelection(.enabled)
                            }
                            .font(.callout)
                        }
                    }
                }

                // The images sit in the panel, above the questions they belong to; on any other row, here.
                if let kind = forYou(item, me: rig.me) {
                    ForYouPanel(item: item, kind: kind)
                } else {
                    if waitsOnAsker(item, me: rig.me) {
                        let asker = rig.displayName(session: item.source)
                        Text("In progress, so it takes no answers now. Waiting on \(asker).")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    RowEvidence(item: item, title: "Images", showsLine: false)
                    ActionStatusLine(key: ForYouPanel.key(item))
                }
                if workStatus(item).isActive {
                    QItemActions(item: item)
                }

                ChainOfRecordView(chain: rig.chains.chain(for: item.id))

                RowBody(item: item)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Margins on the scroll content, not padding inside it, so the inspector's own insets are respected.
        .contentMargins(16, for: .scrollContent)
        .task(id: item.id) {
            // Absolute and ~/ paths need no launch folder, so they show without waiting on the daemon.
            images = await rig.images(for: item, launchFolder: nil)
            if let folder = await rig.launchFolder(session: item.source) {
                images = await rig.images(for: item, launchFolder: folder)
            }
        }
        .environment(\.rowImages, images)
    }

    /// "3 minutes ago". Re-evaluated whenever the inspector redraws, which the 30 s timeline forces.
    private func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}

/// The item's handoffs, oldest first. The selected item is marked; ancestors not loaded show by id.
struct ChainOfRecordView: View {
    let chain: Chain
    @Environment(RigStore.self) private var rig
    @Environment(SelectionStore.self) private var selection
    @Environment(AppStore.self) private var app

    var body: some View {
        if chain.links.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Chain of record").font(.headline)
                    Text(chain.links.count == 2 ? "1 hop" : "\(chain.links.count - 1) hops").foregroundStyle(.secondary)
                    if chain.branchCount > 0 {
                        Text("· \(chain.branchCount) branch\(chain.branchCount == 1 ? "" : "es")")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(Array(chain.links.enumerated()), id: \.element.id) { index, link in
                    Button {
                        selection.select(qitem: link.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: index == chain.focusIndex ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(index == chain.focusIndex ? Color.accentColor : .secondary)
                                .imageScale(.small)
                            Text(shortQItemID(link.id)).font(.caption.monospaced())
                            switch link {
                            case .loaded(let item):
                                Text(rig.displayName(session: item.destination)).font(.callout)
                                Spacer()
                                StatusTag(
                                    status: workStatus(item, me: rig.me), outcome: outcome(item),
                                    rigStopped: app.stoppedRig(of: item) != nil)
                            case .missing:
                                Text("not loaded").font(.callout).foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(index == chain.focusIndex)
                    .help(link.id)
                }
            }
        }
    }
}

/// A row's body under a heading, when it has one.
struct RowBody: View {
    let item: QItem
    var title = "Body"

    var body: some View {
        if let body = item.body, !body.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                // Prose, not code: reflowed and in the body font, so it doesn't wrap twice into 35-column
                // lines. Inline Markdown (`code`, **bold**, links) still renders.
                Text(markdown(reflowedProse(body)))
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
            }
        }
    }
}

/// A typed reply to the whole decision, on its own rather than under the question the daemon filed it under. The caption
/// says what it answers in words; VoiceOver reads it before the reply.
struct WholeReplyView: View {
    let reply: RecordedAnswers.WholeReply

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "text.quote").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(reply.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text(reply.caption).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("\(reply.caption): \(reply.text)")
    }
}

private func markdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
}
