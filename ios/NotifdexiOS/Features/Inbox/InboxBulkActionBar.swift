import NotifdexCore
import SwiftUI
import UIKit

struct InboxBulkActionBar: View {
    let store: InboxStore
    let selectedEntries: [InboxEntry]
    let selectedItems: [HybridInboxItem]
    let onRequestDelete: ([HybridInboxItem]) -> Void
    let onClearSelection: () -> Void
    var onCreateHideRule: (([InboxEntry]) -> Void)? = nil
    var onManageHideRules: (() -> Void)? = nil

    private var summary: InboxBulkActionSummary {
        InboxBulkActionSummary(entries: selectedEntries)
    }

    var body: some View {
        let currentSummary = summary
        HStack(spacing: 4) {
            if store.filter == .hidden {
                if currentSummary.canRestore {
                    bulkBarButton(title: "Restore", systemImage: "arrow.uturn.backward", tint: NotifdexTheme.celadon) {
                        store.restoreAlerts(currentSummary.individuallyHiddenIDs)
                        onClearSelection()
                    }
                }
                bulkBarButton(title: "Delete", systemImage: "trash", tint: NotifdexTheme.vermilion) {
                    onRequestDelete(selectedItems)
                }
            } else {
                if currentSummary.canMarkRead && currentSummary.canMarkUnread {
                    Menu {
                        Button {
                            store.setRead(currentSummary.ids, read: true)
                            onClearSelection()
                        } label: {
                            Label(currentSummary.markReadTitle, systemImage: "envelope.open")
                        }
                        Button {
                            store.setRead(currentSummary.ids, read: false)
                            onClearSelection()
                        } label: {
                            Label(currentSummary.markUnreadTitle, systemImage: "envelope.badge")
                        }
                    } label: {
                        bulkBarLabel(title: "Read", systemImage: "envelope.open", tint: NotifdexTheme.prussian)
                    }
                } else {
                    bulkBarButton(
                        title: currentSummary.bulkReadTarget ? "Read" : "Unread",
                        systemImage: currentSummary.bulkReadTarget ? "envelope.open" : "envelope.badge",
                        tint: NotifdexTheme.prussian
                    ) {
                        store.setRead(currentSummary.ids, read: currentSummary.bulkReadTarget)
                        onClearSelection()
                    }
                }

                bulkBarButton(
                    title: currentSummary.bulkFlagTarget ? "Flag" : "Unflag",
                    systemImage: currentSummary.bulkFlagTarget ? "flag" : "flag.slash",
                    tint: NotifdexTheme.sienna
                ) {
                    store.setFlag(currentSummary.ids, flagged: currentSummary.bulkFlagTarget)
                    onClearSelection()
                }

                bulkBarButton(
                    title: currentSummary.bulkSaveTarget ? "Save" : "Unsave",
                    systemImage: currentSummary.bulkSaveTarget ? "bookmark" : "bookmark.slash",
                    tint: NotifdexTheme.celadon
                ) {
                    store.setSaved(currentSummary.ids, saved: currentSummary.bulkSaveTarget)
                    onClearSelection()
                }

                Menu {
                    ForEach(FollowUpSchedulePreset.allCases) { preset in
                        Button(preset.title) {
                            store.scheduleFollowUps(currentSummary.ids, preset: preset)
                            onClearSelection()
                        }
                    }
                    if currentSummary.canMarkDone {
                        Divider()
                        Button {
                            let openEntries = selectedEntries.filter { $0.dueAt != nil && !$0.done }
                            store.completeFollowUps(openEntries)
                            onClearSelection()
                        } label: {
                            Label(currentSummary.markDoneTitle, systemImage: "checkmark.circle")
                        }
                    }
                } label: {
                    bulkBarLabel(title: "Follow Up", systemImage: "calendar.badge.plus", tint: .primary)
                }

                Menu {
                    Button {
                        store.hideAlerts(currentSummary.ids)
                        onClearSelection()
                    } label: {
                        Label(currentSummary.hideTitle, systemImage: "eye.slash")
                    }
                    if currentSummary.canHideByTitle || currentSummary.canHideByBody {
                        Divider()
                    }
                    if currentSummary.canHideByTitle {
                        Button {
                            store.addHideRules(currentSummary.titleHideRules)
                            onClearSelection()
                        } label: {
                            Label(currentSummary.hideByTitleTitle, systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    if currentSummary.canHideByBody {
                        Button {
                            store.addHideRules(currentSummary.bodyHideRules)
                            onClearSelection()
                        } label: {
                            Label(currentSummary.hideByBodyTitle, systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    if onCreateHideRule != nil || onManageHideRules != nil {
                        Divider()
                    }
                    if let onCreateHideRule {
                        Button {
                            let targets = selectedEntries
                            onClearSelection()
                            onCreateHideRule(targets)
                        } label: {
                            Label("Create Hide Rule…", systemImage: "plus.circle")
                        }
                    }
                    if let onManageHideRules {
                        Button {
                            onClearSelection()
                            onManageHideRules()
                        } label: {
                            Label("Manage Hide Rules…", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                } label: {
                    bulkBarLabel(title: "Hide", systemImage: "eye.slash", tint: NotifdexTheme.vermilion)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func bulkBarButton(
        title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            bulkBarLabel(title: title, systemImage: systemImage, tint: tint)
        }
        .buttonStyle(.plain)
    }

    private func bulkBarLabel(title: String, systemImage: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
            Text(title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
