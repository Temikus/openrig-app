import RigDomain
import SwiftUI

/// A filtered list of the skills OpenRig can install, grouped by where each comes from, each with Add. New role's
/// skills use it; it matches the seat detail's Add Skill list.
struct SkillPicker: View {
    let offered: [SkillChoice]
    /// Ids already in, left out of the list.
    let taken: Set<String>
    let add: (SkillChoice) -> Void
    let close: () -> Void
    /// The filter has focus: Return and Esc are its own.
    let focused: (Bool) -> Void
    @State private var filter = ""
    @FocusState private var filterFocused: Bool

    static let sources: [(SkillChoice.Source, String)] = [
        (.openRig, "OpenRig's shared skills"), (.project, "This project"), (.library, "Your skills, ~/.openrig/skills"),
    ]

    var body: some View {
        let all = offered.filter { !taken.contains($0.id) }
        let choices = all.filter {
            filter.isEmpty || $0.id.localizedStandardContains(filter)
                || ($0.summary?.localizedStandardContains(filter) ?? false)
        }
        VStack(alignment: .leading, spacing: 6) {
            filterField(choices)
            if all.isEmpty {
                Text(
                    "No other skills found. Skills come from OpenRig's shared skills, this project's .claude/skills "
                        + "and .agents/skills folders, and ~/.openrig/skills. Put a folder holding a SKILL.md in one "
                        + "of those to offer it here."
                )
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else if choices.isEmpty {
                Text("No skills match \"\(filter)\".").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Self.sources, id: \.0) { source, title in
                        let inSource = choices.filter { $0.source == source }
                        if !inSource.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(inSource) { skill in row(skill) }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 220)
        }
        .onAppear { filterFocused = true }
        .onChange(of: filterFocused) { _, now in focused(now) }
        .onDisappear { focused(false) }
    }

    private func row(_ skill: SkillChoice) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(skill.id).lineLimit(1).truncationMode(.middle)
                if let summary = skill.summary {
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .help(skill.summary ?? "")
            Spacer()
            Button("Add") { add(skill) }
                .controlSize(.small)
                .accessibilityLabel("Add \(skill.id)")
        }
        .padding(.vertical, 3)
    }

    /// A search field's look; `.searchable` needs a toolbar. Return adds the only match; Esc clears, then closes.
    private func filterField(_ choices: [SkillChoice]) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Filter skills", text: $filter, prompt: Text("Filter by name or description"))
                .textFieldStyle(.plain)
                .focused($filterFocused)
                .onSubmit {
                    if choices.count == 1, let only = choices.first {
                        add(only)
                        filter = ""
                    }
                }
                .onKeyPress(.escape) {
                    if filter.isEmpty { close() } else { filter = "" }
                    return .handled
                }
            if !filter.isEmpty {
                Button {
                    filter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
    }
}
