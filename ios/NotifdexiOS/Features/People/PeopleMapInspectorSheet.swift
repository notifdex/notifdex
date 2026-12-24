import NotifdexCore
import SwiftUI

struct PeopleMapControlsBar: View {
    @Bindable var store: PeopleStore
    let categories: [String]
    let visibleCount: Int

    var body: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(IOSPeopleMapActivityFilter.allCases) { filter in
                        FilterChip(
                            title: filter.rawValue,
                            count: nil,
                            color: activityChipColor(filter),
                            isSelected: store.mapActivityFilter == filter
                        ) {
                            store.mapActivityFilter = filter
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            HStack(spacing: 8) {
                Menu {
                    ForEach(RelationshipActivityWindow.allCases) { window in
                        Button {
                            store.mapActivityWindow = window
                        } label: {
                            if store.mapActivityWindow == window {
                                Label(window.displayName, systemImage: "checkmark")
                            } else {
                                Text(window.displayName)
                            }
                        }
                    }
                } label: {
                    Label(store.mapActivityWindow.shortLabel, systemImage: "calendar")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(.secondarySystemBackground)))
                        .foregroundStyle(.primary)
                }

                if !categories.isEmpty {
                    Menu {
                        Button {
                            store.mapCategoryFilter = nil
                        } label: {
                            if store.mapCategoryFilter == nil {
                                Label("All Categories", systemImage: "checkmark")
                            } else {
                                Text("All Categories")
                            }
                        }
                        Divider()
                        ForEach(categories, id: \.self) { category in
                            Button {
                                store.mapCategoryFilter = category
                            } label: {
                                if store.mapCategoryFilter == category {
                                    Label(category, systemImage: "checkmark")
                                } else {
                                    Text(category)
                                }
                            }
                        }
                    } label: {
                        Label(store.mapCategoryFilter ?? "Category", systemImage: "tag")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(
                                    store.mapCategoryFilter != nil
                                        ? NotifdexTheme.prussian
                                        : Color(.secondarySystemBackground)
                                )
                            )
                            .foregroundStyle(store.mapCategoryFilter != nil ? .white : .primary)
                    }
                }

                Spacer()

                Text("\(visibleCount) shown")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
    }

    private func activityChipColor(_ filter: IOSPeopleMapActivityFilter) -> Color {
        switch filter {
        case .all: NotifdexTheme.prussian
        case .active: NotifdexTheme.celadon
        case .goneQuiet: .secondary
        case .pinned: NotifdexTheme.sienna
        case .needsFollowUp: NotifdexTheme.vermilion
        }
    }
}

struct PeopleMapInspectorSheet: View {
    let node: RelationshipNode
    let store: PeopleStore
    let onOpenProfile: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var personWorkspaces: [WorkspaceRecord] {
        let idSet = Set(node.workspaceIDs)
        return store.workspaces.filter { idSet.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        ContactAvatarView(
                            personID: node.personID,
                            initials: ContactSuggestions.initials(for: node.displayName),
                            size: 44,
                            fillOpacity: 0.16,
                            font: .headline,
                            cache: store.avatarCache,
                            cacheRevision: store.avatarCacheRevision
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(node.displayName)
                                    .font(.headline)
                                if node.pinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption)
                                        .foregroundStyle(NotifdexTheme.sienna)
                                }
                            }
                            HStack(spacing: 6) {
                                Text(node.effectiveRing.displayName)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                if !node.category.isEmpty {
                                    Text("· \(node.category)")
                                        .font(.caption)
                                        .foregroundStyle(NotifdexTheme.prussian)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)

                    Button {
                        onOpenProfile()
                    } label: {
                        Label("Open Full Profile", systemImage: "person.text.rectangle")
                            .font(.body.weight(.semibold))
                    }
                }

                Section("Activity (\(store.mapActivityWindow.displayName))") {
                    LabeledContent("Interactions") {
                        HStack(spacing: 6) {
                            Text("\(node.interactionCount)")
                                .font(.body.monospacedDigit().weight(.semibold))
                            Label(node.trend.displayName, systemImage: node.trend.symbol)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let lastAt = node.lastInteractionAt {
                        LabeledContent("Last Seen") {
                            CalmRelativeTimeText(timestamp: lastAt)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if node.openFollowUpCount > 0 {
                        LabeledContent("Open Follow-ups", value: "\(node.openFollowUpCount)")
                    }
                    if !node.topApps.isEmpty {
                        LabeledContent("Top Apps") {
                            Text(node.topApps.prefix(3).map { "\($0.app) (\($0.count))" }.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !personWorkspaces.isEmpty {
                        LabeledContent("Workspaces") {
                            Text(personWorkspaces.map(\.name).joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                    }
                }

                Section("Quick Map Controls") {
                    Toggle("Pin on Map", isOn: Binding(
                        get: { node.pinned },
                        set: { newValue in
                            Task {
                                await store.setRelationshipProfile(
                                    for: node.personID,
                                    pinned: newValue,
                                    manualRing: node.manualRing,
                                    category: node.category,
                                    excludedFromNetwork: node.excludedFromNetwork
                                )
                            }
                        }
                    ))

                    Picker("Ring Placement", selection: Binding<RelationshipRing?>(
                        get: { node.manualRing },
                        set: { newRing in
                            Task {
                                await store.setRelationshipProfile(
                                    for: node.personID,
                                    pinned: node.pinned,
                                    manualRing: newRing,
                                    category: node.category,
                                    excludedFromNetwork: node.excludedFromNetwork
                                )
                            }
                        }
                    )) {
                        Text("Automatic (\(node.computedRing.shortLabel))").tag(Optional<RelationshipRing>.none)
                        ForEach(RelationshipRing.allCases) { ring in
                            Text(ring.displayName).tag(Optional(ring))
                        }
                    }
                }
            }
            .navigationTitle("Relationship")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
