import NotifdexCore
import SwiftUI
import UIKit

struct InboxAppGroupHeader: View {
    let app: String
    let count: Int
    let expanded: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Circle()
                    .fill(NotifdexTheme.color(for: app))
                    .frame(width: 8, height: 8)
                Text(app)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct InboxOverflowMenu: View {
    @Bindable var store: InboxStore
    let onBeginSelection: () -> Void
    let onOpenHideRules: () -> Void
    var captureSetupIncomplete: Bool = false
    var onOpenUtility: ((GlobalUtilityDestination) -> Void)? = nil

    var body: some View {
        Menu {
            if !store.items.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onBeginSelection()
                } label: {
                    Label("Select Alerts", systemImage: "checkmark.circle")
                }
            }

            if store.supportsScopedMarkAllRead && store.scopedUnreadCount > 0 {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    store.markAllScopedRead()
                } label: {
                    Label(store.scopedMarkAllReadTitle, systemImage: "envelope.open")
                }
            }

            Menu {
                Picker("Group by", selection: $store.presentation.order) {
                    Text("None").tag(InboxPresentation.Order.recent)
                    Text("App").tag(InboxPresentation.Order.byApp)
                }
                Picker("Sort", selection: $store.captureOrder) {
                    Text("Newest first").tag(InboxQuery.Order.newestFirst)
                    Text("Oldest first").tag(InboxQuery.Order.oldestFirst)
                }
                if store.presentation.order == .byApp && !store.items.isEmpty {
                    Divider()
                    if store.presentation.hasCollapsedApps {
                        Button("Expand All App Groups") {
                            store.expandAllAppSections()
                        }
                    }
                    Button("Collapse All App Groups") {
                        store.collapseAllAppSections()
                    }
                }
            } label: {
                Label("Sort & Group", systemImage: "arrow.up.arrow.down")
            }

            Divider()

            Button(action: onOpenHideRules) {
                let count = store.hideRules.count + store.customHideRules.count
                Label(
                    count > 0 ? "Hide Rules (\(count))" : "Hide Rules",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            }

            Button {
                store.reload()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }

            if let onOpenUtility {
                GlobalUtilityMenuSections(
                    captureSetupIncomplete: captureSetupIncomplete,
                    onSelect: onOpenUtility
                )
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .accessibilityLabel("Inbox options")
        }
    }
}

struct InboxSelectionPresetMenu: View {
    let filter: InboxTabFilter
    let visibleEntries: [InboxEntry]
    let visibleIDs: Set<Int64>
    @Binding var selectedIDs: Set<Int64>
    @Binding var isSelecting: Bool

    var body: some View {
        let selectedVisibleCount = selectedIDs.intersection(visibleIDs).count
        let allSelected = !visibleIDs.isEmpty && selectedVisibleCount == visibleIDs.count
        let someSelected = selectedVisibleCount > 0 && !allSelected
        let symbol = allSelected ? "checkmark.square.fill" : (someSelected ? "minus.square.fill" : "square")
        let presets: [InboxSelectionPreset] = (filter == .flagged || filter == .hidden)
            ? [.all, .none, .unread, .read]
            : InboxSelectionPreset.allCases

        Menu {
            ForEach(presets) { preset in
                Button(preset.title) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    selectedIDs = preset.matchingIDs(in: visibleEntries)
                    if preset == .none {
                        isSelecting = false
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text("Select")
                    .font(.subheadline.weight(.medium))
            }
        }
        .disabled(visibleIDs.isEmpty)
        .accessibilityLabel("Selection options")
    }
}

struct InboxLoadMoreRow: View {
    let store: InboxStore

    var body: some View {
        VStack(spacing: 6) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                store.loadMore()
            } label: {
                HStack(spacing: 8) {
                    if store.isLoadingMore {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(store.isLoadingMore ? "Loading more…" : "Load more")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(NotifdexTheme.prussian.opacity(0.10))
                )
                .foregroundStyle(NotifdexTheme.prussian)
            }
            .buttonStyle(.plain)
            .disabled(store.isLoadingMore)

            if store.scopedMatchingCount > store.items.count {
                Text("Showing \(store.items.count.formatted()) of \(store.scopedMatchingCount.formatted())")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

struct InboxEmptyStateView: View {
    let store: InboxStore
    let onOpenCapture: () -> Void
    let onLoadSamples: () -> Void
    let onOpenHideRules: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(
                store.searchText.isEmpty && store.selectedApp == nil && store.filter == .all
                    ? "No Captured Notifications"
                    : "No Matching Alerts",
                systemImage: "tray"
            )
        } description: {
            if store.searchText.isEmpty && store.selectedApp == nil && store.filter == .all {
                Text("Connect an iOS 27 / iPadOS 27 Shortcuts Notification automation or pair iCloud Sync with your Mac to view alerts here.")
            } else if store.filter == .hidden && store.searchText.isEmpty && store.selectedApp == nil {
                Text("No hidden alerts stored on this iPhone yet. Alerts already hidden on your Mac stay local by design; synced hide rules still apply to iPhone alerts.")
            } else {
                Text("Try switching scopes or clearing your search filter.")
            }
        } actions: {
            if store.filter == .all && store.searchText.isEmpty && store.selectedApp == nil {
                VStack(spacing: 10) {
                    Button("Set Up Capture & Sync", action: onOpenCapture)
                        .buttonStyle(.borderedProminent)

                    Button("Try Sample Alerts", action: onLoadSamples)
                        .buttonStyle(.bordered)
                }
            } else if store.filter == .hidden {
                let totalRules = store.hideRules.count + store.customHideRules.count
                Button(
                    totalRules > 0 ? "Manage Hide Rules (\(totalRules))" : "Create Hide Rule",
                    action: onOpenHideRules
                )
                .buttonStyle(.borderedProminent)
            } else {
                Button("Reset Filters") {
                    store.resetFilters()
                }
                .buttonStyle(.bordered)
            }
        }
    }
}
