import NotifdexCore
import SwiftUI
import UIKit

struct PersonProfileRelationshipSection: View {
    let profile: RelationshipProfile
    let node: RelationshipNode?
    let mapActivityWindow: RelationshipActivityWindow
    @Binding var isExpanded: Bool
    let onSelectCategory: (String) -> Void
    let onPromptCustomCategory: () -> Void
    let onSetPinned: (Bool) -> Void
    let onSetManualRing: (RelationshipRing?) -> Void
    let onSetExcluded: (Bool) -> Void

    private static let categoryPresets = ["Friend", "Family", "Coworker", "Founder", "Client", "Investor"]

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $isExpanded) {
                if let node {
                    LabeledContent("Activity (\(mapActivityWindow.shortLabel))") {
                        HStack(spacing: 6) {
                            Text("\(node.interactionCount)")
                                .font(.body.monospacedDigit().weight(.semibold))
                            Label(node.trend.displayName, systemImage: node.trend.symbol)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Menu {
                    ForEach(Self.categoryPresets, id: \.self) { preset in
                        Button {
                            onSelectCategory(preset)
                        } label: {
                            if profile.category.caseInsensitiveCompare(preset) == .orderedSame {
                                Label(preset, systemImage: "checkmark")
                            } else {
                                Text(preset)
                            }
                        }
                    }
                    Divider()
                    Button(action: onPromptCustomCategory) {
                        Label("Custom Category…", systemImage: "pencil")
                    }
                    if !profile.category.isEmpty {
                        Button(role: .destructive) {
                            onSelectCategory("")
                        } label: {
                            Label("Clear Category", systemImage: "xmark.circle")
                        }
                    }
                } label: {
                    LabeledContent("Category") {
                        Text(profile.category.isEmpty ? "None" : profile.category)
                            .foregroundStyle(profile.category.isEmpty ? .secondary : NotifdexTheme.prussian)
                    }
                }

                Toggle("Pin on People Map", isOn: Binding(
                    get: { profile.pinned },
                    set: onSetPinned
                ))

                Picker("Map Ring", selection: Binding<RelationshipRing?>(
                    get: { profile.manualRing },
                    set: onSetManualRing
                )) {
                    Text(node.map { "Automatic (\($0.computedRing.shortLabel))" } ?? "Automatic")
                        .tag(Optional<RelationshipRing>.none)
                    ForEach(RelationshipRing.allCases) { ring in
                        Text(ring.displayName).tag(Optional(ring))
                    }
                }

                Toggle("Exclude from People Map", isOn: Binding(
                    get: { profile.excludedFromNetwork },
                    set: onSetExcluded
                ))
            } label: {
                HStack {
                    Text("Relationship Map & Category")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if let node {
                        Text("\(node.interactionCount) in \(mapActivityWindow.shortLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct PersonProfileLinkedAlertsSection: View {
    let alerts: [HybridInboxItem]
    var isLoading: Bool = false
    let alertActions: PersonProfileAlertActions
    let onInspect: (HybridInboxItem) -> Void

    var body: some View {
        Section("Linked Alerts (\(alerts.count))") {
            if isLoading && alerts.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Loading linked alerts…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if alerts.isEmpty {
                Text("No linked notifications yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(alerts) { item in
                    let entry = item.primary
                    Button {
                        if alertActions.makeAlertDetailSheet != nil {
                            onInspect(item)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.app)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(NotifdexTheme.color(for: entry.app))
                                ForEach(item.provenanceBadges, id: \.self) { badge in
                                    Text(badge)
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color(.secondarySystemFill)))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                CalmRelativeTimeText(timestamp: entry.capturedAt)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.title.isEmpty ? entry.app : entry.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(entry.body.isEmpty ? "No message body exposed" : entry.body)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if alertActions.canOpenAlertApp(entry.app) {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                alertActions.openAlertApp(entry.app)
                            } label: {
                                Label("Open in \(entry.app)", systemImage: "arrow.up.forward.app")
                            }
                            Divider()
                        }
                        Button {
                            alertActions.toggleRead(entry)
                        } label: {
                            Label(entry.isRead ? "Mark Unread" : "Mark Read",
                                  systemImage: entry.isRead ? "envelope.badge" : "envelope.open")
                        }
                        Button {
                            alertActions.toggleFlag(entry)
                        } label: {
                            Label(entry.isFlagged ? "Remove Flag" : "Flag Alert",
                                  systemImage: entry.isFlagged ? "flag.slash" : "flag")
                        }
                        Button {
                            alertActions.toggleSaved(entry)
                        } label: {
                            Label(entry.saved ? "Remove from Saved" : "Save for Later",
                                  systemImage: entry.saved ? "bookmark.slash" : "bookmark")
                        }
                    }
                }
            }
        }
    }
}
