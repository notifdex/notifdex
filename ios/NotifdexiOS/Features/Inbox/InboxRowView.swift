import NotifdexCore
import SwiftUI
import UIKit

struct InboxRowView: View {
    let item: HybridInboxItem
    var isSelected: Bool = false
    var onTapAvatar: (() -> Void)? = nil
    var onTapBody: (() -> Void)? = nil

    var body: some View {
        let entry = item.primary
        HStack(alignment: .top, spacing: 10) {
            Button {
                onTapAvatar?()
            } label: {
                ZStack(alignment: .topTrailing) {
                    if isSelected {
                        Circle()
                            .fill(NotifdexTheme.prussian)
                            .frame(width: 34, height: 34)
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                    } else {
                        Circle()
                            .fill(NotifdexTheme.color(for: entry.app).opacity(0.14))
                            .frame(width: 34, height: 34)
                        Image(systemName: NotifdexTheme.symbol(for: entry.app))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(NotifdexTheme.color(for: entry.app))
                            .frame(width: 34, height: 34)
                        if !entry.isRead {
                            Circle()
                                .fill(NotifdexTheme.prussian)
                                .frame(width: 8, height: 8)
                                .offset(x: 1, y: -1)
                        }
                    }
                }
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Deselect \(entry.app) alert" : "Select \(entry.app) alert")

            Button {
                onTapBody?()
            } label: {
                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        Text(entry.app)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.color(for: entry.app))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        if let linkedPerson = entry.linkedPersonDisplayName {
                            HStack(spacing: 3) {
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                                Image(systemName: "person.fill")
                                    .font(.system(size: 9))
                                    .accessibilityHidden(true)
                                Text(linkedPerson)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(NotifdexTheme.prussian)
                            .layoutPriority(-1)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Linked to \(linkedPerson)")
                        }

                        ForEach(item.provenanceBadges, id: \.self) { badge in
                            Text(badge)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color(.secondarySystemFill)))
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 4)

                        if entry.isFlagged {
                            Image(systemName: "flag.fill")
                                .font(.caption2)
                                .foregroundStyle(NotifdexTheme.sienna)
                        }
                        if entry.saved {
                            Image(systemName: "bookmark.fill")
                                .font(.caption2)
                                .foregroundStyle(NotifdexTheme.celadon)
                        }

                        CalmRelativeTimeText(timestamp: entry.capturedAt)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(entry.title.isEmpty ? entry.app : entry.title)
                        .font(.subheadline.weight(entry.isRead ? .regular : .semibold))
                        .foregroundStyle(entry.isRead ? .secondary : .primary)
                        .lineLimit(1)

                    if !entry.subtitle.isEmpty {
                        Text(entry.subtitle)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Text(entry.body.isEmpty ? "No message body exposed" : entry.body)
                        .font(.subheadline)
                        .foregroundStyle(entry.isRead ? .tertiary : .secondary)
                        .lineLimit(2)

                    if let dueAt = entry.done ? nil : entry.dueAt {
                        Label(Date(timeIntervalSince1970: dueAt).formatted(date: .abbreviated, time: .shortened),
                              systemImage: "calendar.badge.clock")
                            .font(.caption2)
                            .foregroundStyle(NotifdexTheme.sienna)
                            .lineLimit(1)
                            .padding(.top, 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }
}

struct InboxRowContextMenu: View {
    let item: HybridInboxItem
    let store: InboxStore
    let isSelected: Bool
    let canOpenApp: Bool
    let onToggleSelection: () -> Void
    let onOpenApp: () -> Void
    let onRequestDelete: () -> Void
    var onCreateHideRule: (() -> Void)? = nil
    var onManageHideRules: (() -> Void)? = nil

    var body: some View {
        let entry = item.primary
        let summary = InboxBulkActionSummary(entries: [entry])

        Button(action: onToggleSelection) {
            Label(
                isSelected ? "Deselect" : "Select",
                systemImage: isSelected ? "checkmark.circle.fill" : "checkmark.circle"
            )
        }

        if store.filter != .hidden && canOpenApp {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onOpenApp()
            } label: {
                Label("Open in \(entry.app)", systemImage: "arrow.up.forward.app")
            }
        }

        Divider()

        Button {
            store.toggleRead(entry)
        } label: {
            Label(
                entry.isRead ? "Mark Unread" : "Mark Read",
                systemImage: entry.isRead ? "envelope.badge" : "envelope.open"
            )
        }

        Button {
            store.toggleFlag(entry)
        } label: {
            Label(
                entry.isFlagged ? "Remove Flag" : "Flag Alert",
                systemImage: entry.isFlagged ? "flag.slash" : "flag"
            )
        }

        Button {
            store.toggleSaved(entry)
        } label: {
            Label(
                entry.saved ? "Remove from Saved" : "Save for Later",
                systemImage: entry.saved ? "bookmark.slash" : "bookmark"
            )
        }

        if store.filter != .hidden {
            Divider()
            Menu {
                ForEach(FollowUpSchedulePreset.allCases) { preset in
                    Button(preset.title) {
                        store.scheduleFollowUps([entry.id], preset: preset)
                    }
                }
                if summary.canMarkDone {
                    Divider()
                    Button(summary.markDoneTitle) {
                        store.completeFollowUps([entry])
                    }
                }
            } label: {
                Label("Follow Up", systemImage: "calendar.badge.plus")
            }
        }

        Divider()

        if store.filter == .hidden {
            Button {
                store.restoreAlert(entry)
            } label: {
                Label("Restore Alert", systemImage: "arrow.uturn.backward")
            }
            if entry.customRuleFiltered, let onManageHideRules {
                Button(action: onManageHideRules) {
                    Label("Manage Hide Rules…", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        } else {
            Button {
                store.hideAlert(entry)
            } label: {
                Label("Hide Alert", systemImage: "eye.slash")
            }
            if summary.canHideByTitle {
                Button {
                    store.addHideRules(summary.titleHideRules)
                } label: {
                    Label(summary.hideByTitleTitle, systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            if summary.canHideByBody {
                Button {
                    store.addHideRules(summary.bodyHideRules)
                } label: {
                    Label(summary.hideByBodyTitle, systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            if onCreateHideRule != nil || onManageHideRules != nil {
                Divider()
            }
            if let onCreateHideRule {
                Button(action: onCreateHideRule) {
                    Label("Create Hide Rule…", systemImage: "plus.circle")
                }
            }
            if let onManageHideRules {
                Button(action: onManageHideRules) {
                    Label("Manage Hide Rules…", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }

        Button(role: .destructive, action: onRequestDelete) {
            Label("Delete Permanently…", systemImage: "trash")
        }
    }
}
