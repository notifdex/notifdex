import NotifdexCore
import SwiftUI
import UIKit

struct InboxScrollMetrics: Equatable, Sendable {
    let offsetY: CGFloat
    let contentHeight: CGFloat
    let containerHeight: CGFloat

    var scrollableDistance: CGFloat {
        max(0, contentHeight - containerHeight)
    }

    init(offsetY: CGFloat, contentHeight: CGFloat, containerHeight: CGFloat) {
        self.offsetY = offsetY
        self.contentHeight = contentHeight
        self.containerHeight = containerHeight
    }

    init(geometry: ScrollGeometry) {
        let normalizedOffset = geometry.contentOffset.y + geometry.contentInsets.top
        let viewportHeight = max(
            0,
            geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
        )
        self.offsetY = normalizedOffset
        self.contentHeight = geometry.contentSize.height
        self.containerHeight = viewportHeight
    }
}

struct InboxScopeBarScrollState: Equatable, Sendable {
    static let topRevealThreshold: CGFloat = 12
    static let collapseOffsetThreshold: CGFloat = 36
    static let collapseTravelThreshold: CGFloat = 24
    static let revealTravelThreshold: CGFloat = 20
    static let minScrollableDistanceToCollapse: CGFloat = 120
    static let bottomBounceGuard: CGFloat = 4

    private(set) var isCollapsed = false
    private var lastOffsetY: CGFloat?
    private var directionAnchorY: CGFloat?
    private var lastDirection: ScrollDirection = .none
    private var lastContainerHeight: CGFloat?

    private enum ScrollDirection: Equatable, Sendable {
        case none
        case down
        case up
    }

    mutating func reveal() {
        isCollapsed = false
        lastOffsetY = nil
        directionAnchorY = nil
        lastDirection = .none
    }

    mutating func update(with metrics: InboxScrollMetrics) {
        let offsetY = metrics.offsetY
        let scrollableDistance = metrics.scrollableDistance

        // Non-scrollable or empty lists always keep the scope bar visible.
        if metrics.contentHeight <= 0 || scrollableDistance <= 1 {
            isCollapsed = false
            lastOffsetY = offsetY
            directionAnchorY = offsetY
            lastDirection = .none
            lastContainerHeight = metrics.containerHeight
            return
        }

        // At or above the top (including pull-to-refresh / top rubber-band bounce), always reveal.
        if offsetY <= Self.topRevealThreshold {
            isCollapsed = false
            lastOffsetY = offsetY
            directionAnchorY = max(0, offsetY)
            lastDirection = .none
            lastContainerHeight = metrics.containerHeight
            return
        }

        // First observation or container height change (e.g., scope bar collapse/expand resize,
        // keyboard, or rotation): re-anchor without interpreting layout-shift offset adjustments
        // as user scroll gestures.
        guard let previousOffsetY = lastOffsetY,
              let previousContainerHeight = lastContainerHeight,
              abs(metrics.containerHeight - previousContainerHeight) <= 0.5 else {
            lastOffsetY = offsetY
            directionAnchorY = offsetY
            lastDirection = .none
            lastContainerHeight = metrics.containerHeight
            return
        }

        let delta = offsetY - previousOffsetY
        lastOffsetY = offsetY
        lastContainerHeight = metrics.containerHeight

        if abs(delta) < 0.5 {
            return
        }

        if delta > 0 {
            if lastDirection != .down {
                lastDirection = .down
                directionAnchorY = previousOffsetY
            }
            let anchor = directionAnchorY ?? previousOffsetY
            if !isCollapsed,
               scrollableDistance >= Self.minScrollableDistanceToCollapse,
               offsetY >= Self.collapseOffsetThreshold,
               (offsetY - anchor) >= Self.collapseTravelThreshold {
                isCollapsed = true
                directionAnchorY = offsetY
            }
        } else {
            // Ignore upward bounce-back from bottom overscroll.
            let inBottomOverscroll = previousOffsetY > scrollableDistance
                || offsetY >= scrollableDistance - Self.bottomBounceGuard
            if inBottomOverscroll {
                directionAnchorY = offsetY
                return
            }

            if lastDirection != .up {
                lastDirection = .up
                directionAnchorY = previousOffsetY
            }
            let anchor = directionAnchorY ?? previousOffsetY
            if isCollapsed, (anchor - offsetY) >= Self.revealTravelThreshold {
                isCollapsed = false
                directionAnchorY = offsetY
            }
        }
    }
}

/// Non-observing holder so scroll-tick bookkeeping never triggers 60/120Hz SwiftUI body invalidations;
/// `InboxView` only updates `@State private var isScopeBarCollapsed` when `isCollapsed` actually flips.
@MainActor
private final class InboxScopeBarScrollDriver {
    private var state = InboxScopeBarScrollState()

    func update(with metrics: InboxScrollMetrics) -> Bool {
        state.update(with: metrics)
        return state.isCollapsed
    }

    func reveal() {
        state.reveal()
    }
}

struct InboxView: View {
    private static let topAnchorID = "inbox-top-anchor"

    @ObservedObject var viewModel: AppViewModel
    var scrollToTopToken: Int = 0
    let onOpenCapture: () -> Void
    @State private var inspectedItem: HybridInboxItem?
    @State private var itemsPendingDelete: [HybridInboxItem] = []
    @State private var showingHideRules = false
    @State private var selectedIDs: Set<Int64> = []
    @State private var isSelecting = false
    @State private var isScopeBarCollapsed = false
    @State private var scopeBarScrollDriver = InboxScopeBarScrollDriver()

    private var isInSelectionMode: Bool {
        isSelecting || !selectedIDs.isEmpty
    }

    private var visibleEntries: [InboxEntry] {
        viewModel.hybridItems.map(\.primary)
    }

    private var visibleIDs: Set<Int64> {
        Set(visibleEntries.map(\.id))
    }

    private var selectedEntries: [InboxEntry] {
        InboxSelectionState.resolveTargets(ids: selectedIDs, visibleEntries: visibleEntries)
    }

    private var selectedItems: [HybridInboxItem] {
        viewModel.hybridItems.filter { selectedIDs.contains($0.id) }
    }

    private var bulkSummary: InboxBulkActionSummary {
        InboxBulkActionSummary(entries: selectedEntries)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !isScopeBarCollapsed {
                    scopePicker
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                ScrollViewReader { proxy in
                    List {
                        inboxHeaderControls
                            .id(Self.topAnchorID)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)

                        if viewModel.hybridItems.isEmpty {
                            emptyState
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 36)
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        } else {
                            ForEach(viewModel.inboxSections) { section in
                                if let app = section.app {
                                    Section {
                                        if section.expanded {
                                            sectionRows(section.items)
                                        }
                                    } header: {
                                        appGroupHeader(app: app, count: section.items.count, expanded: section.expanded)
                                    }
                                } else {
                                    sectionRows(section.items)
                                }
                            }

                            if viewModel.hasMoreInboxItems {
                                loadMoreRow
                            }
                        }
                    }
                    .listStyle(.plain)
                    .onScrollGeometryChange(for: InboxScrollMetrics.self) { geometry in
                        InboxScrollMetrics(geometry: geometry)
                    } action: { _, newMetrics in
                        let collapsed = scopeBarScrollDriver.update(with: newMetrics)
                        if collapsed != isScopeBarCollapsed {
                            isScopeBarCollapsed = collapsed
                        }
                    }
                    .refreshable {
                        viewModel.reload()
                    }
                    .onChange(of: scrollToTopToken) { _, _ in
                        withAnimation(.snappy(duration: 0.24)) {
                            revealScopeBar()
                            proxy.scrollTo(Self.topAnchorID, anchor: .top)
                        }
                    }
                }
            }
            .clipped()
            .animation(.snappy(duration: 0.24), value: isScopeBarCollapsed)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !selectedIDs.isEmpty {
                    bulkActionBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: selectedIDs.isEmpty)
            .onChange(of: viewModel.hybridItems.map(\.id)) { _, newIDs in
                if newIDs.isEmpty {
                    revealScopeBar()
                }
                let pruned = InboxSelectionState.pruningUnavailable(selection: selectedIDs, visibleIDs: Set(newIDs))
                if pruned != selectedIDs {
                    selectedIDs = pruned
                    if pruned.isEmpty { isSelecting = false }
                }
            }
            .onChange(of: viewModel.inboxFilter) { _, _ in
                revealScopeBar()
                if isInSelectionMode {
                    clearSelection()
                }
            }
            .navigationTitle(isInSelectionMode ? "\(selectedIDs.count) selected" : "Inbox")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $viewModel.searchText, prompt: "Search app, title, or message")
            .toolbar {
                if isInSelectionMode {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") {
                            clearSelection()
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        selectionPresetMenu
                    }
                } else {
                    if viewModel.settings.paused {
                        ToolbarItem(placement: .topBarLeading) {
                            Label("Paused", systemImage: "pause.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NotifdexTheme.sienna)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        inboxOverflowMenu
                    }
                }
            }
            .sheet(item: $inspectedItem) { item in
                HybridNotificationDetailSheet(item: item, viewModel: viewModel)
            }
            .sheet(isPresented: $showingHideRules) {
                HideRulesSheet(viewModel: viewModel)
            }
            .confirmationDialog(
                itemsPendingDelete.count == 1 ? "Delete alert permanently?" : "Delete \(itemsPendingDelete.count) alerts permanently?",
                isPresented: Binding(
                    get: { !itemsPendingDelete.isEmpty },
                    set: { if !$0 { itemsPendingDelete = [] } }
                ),
                titleVisibility: .visible
            ) {
                if !itemsPendingDelete.isEmpty {
                    Button(
                        itemsPendingDelete.count == 1 ? "Delete Permanently" : "Delete \(itemsPendingDelete.count) Permanently",
                        role: .destructive
                    ) {
                        let targets = itemsPendingDelete
                        itemsPendingDelete = []
                        viewModel.deleteAlerts(targets)
                        clearSelection()
                    }
                }
                Button("Cancel", role: .cancel) {
                    itemsPendingDelete = []
                }
            } message: {
                Text("This device only: permanently removes the selected notification(s) from this iPhone. People, Notes, and your paired Mac are not affected.")
            }
        }
    }

    @ViewBuilder
    private func sectionRows(_ items: [HybridInboxItem]) -> some View {
        ForEach(items) { item in
            let isSelected = selectedIDs.contains(item.id)
            HybridInboxRowView(
                item: item,
                isSelected: isSelected,
                onTapAvatar: {
                    toggleRowSelection(item.id)
                },
                onTapBody: {
                    if isInSelectionMode {
                        toggleRowSelection(item.id)
                    } else {
                        inspectedItem = item
                    }
                }
            )
            .listRowBackground(isSelected ? NotifdexTheme.prussian.opacity(0.10) : Color.clear)
            .id(item.id)
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.25)) {
                        viewModel.toggleRead(item.primary)
                    }
                } label: {
                    Label(item.primary.isRead ? "Unread" : "Read",
                          systemImage: item.primary.isRead ? "envelope.badge" : "envelope.open")
                }
                .tint(NotifdexTheme.prussian)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.25)) {
                        viewModel.toggleFlag(item.primary)
                    }
                } label: {
                    Label(item.primary.isFlagged ? "Unflag" : "Flag",
                          systemImage: item.primary.isFlagged ? "flag.slash" : "flag")
                }
                .tint(NotifdexTheme.sienna)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if viewModel.inboxFilter == .hidden {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(.snappy(duration: 0.25)) {
                            viewModel.restoreAlert(item.primary)
                        }
                    } label: {
                        Label("Restore", systemImage: "arrow.uturn.backward")
                    }
                    .tint(NotifdexTheme.celadon)
                } else {
                    Button(role: .destructive) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(.snappy(duration: 0.25)) {
                            viewModel.hideAlert(item.primary)
                        }
                    } label: {
                        Label("Hide", systemImage: "eye.slash")
                    }
                }
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.25)) {
                        viewModel.toggleSaved(item.primary)
                    }
                } label: {
                    Label(item.primary.saved ? "Unsave" : "Save",
                          systemImage: item.primary.saved ? "bookmark.slash" : "bookmark")
                }
                .tint(NotifdexTheme.celadon)
            }
            .contextMenu {
                rowContextMenu(for: item)
            }
        }
    }

    @ViewBuilder
    private func rowContextMenu(for item: HybridInboxItem) -> some View {
        let entry = item.primary
        let summary = InboxBulkActionSummary(entries: [entry])
        Button {
            toggleRowSelection(item.id)
        } label: {
            Label(selectedIDs.contains(item.id) ? "Deselect" : "Select",
                  systemImage: selectedIDs.contains(item.id) ? "checkmark.circle.fill" : "checkmark.circle")
        }
        if viewModel.inboxFilter != .hidden && viewModel.canOpenAlertApp(entry.app) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.openAlertApp(entry.app)
            } label: {
                Label("Open in \(entry.app)", systemImage: "arrow.up.forward.app")
            }
        }
        Divider()
        Button {
            viewModel.toggleRead(entry)
        } label: {
            Label(entry.isRead ? "Mark Unread" : "Mark Read",
                  systemImage: entry.isRead ? "envelope.badge" : "envelope.open")
        }
        Button {
            viewModel.toggleFlag(entry)
        } label: {
            Label(entry.isFlagged ? "Remove Flag" : "Flag Alert",
                  systemImage: entry.isFlagged ? "flag.slash" : "flag")
        }
        Button {
            viewModel.toggleSaved(entry)
        } label: {
            Label(entry.saved ? "Remove from Saved" : "Save for Later",
                  systemImage: entry.saved ? "bookmark.slash" : "bookmark")
        }
        if viewModel.inboxFilter != .hidden {
            Divider()
            Menu {
                ForEach(FollowUpSchedulePreset.allCases) { preset in
                    Button(preset.title) {
                        viewModel.scheduleFollowUps([entry.id], preset: preset)
                    }
                }
                if summary.canMarkDone {
                    Divider()
                    Button(summary.markDoneTitle) {
                        viewModel.completeFollowUps([entry])
                    }
                }
            } label: {
                Label("Follow Up", systemImage: "calendar.badge.plus")
            }
        }
        Divider()
        if viewModel.inboxFilter == .hidden {
            Button {
                viewModel.restoreAlert(entry)
            } label: {
                Label("Restore Alert", systemImage: "arrow.uturn.backward")
            }
        } else {
            Button {
                viewModel.hideAlert(entry)
            } label: {
                Label("Hide Alert", systemImage: "eye.slash")
            }
            if summary.canHideByTitle {
                Button {
                    viewModel.addHideRules(summary.titleHideRules)
                } label: {
                    Label(summary.hideByTitleTitle, systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            if summary.canHideByBody {
                Button {
                    viewModel.addHideRules(summary.bodyHideRules)
                } label: {
                    Label(summary.hideByBodyTitle, systemImage: "line.3.horizontal.decrease.circle")
                }
            }
        }
        Button(role: .destructive) {
            itemsPendingDelete = [item]
        } label: {
            Label("Delete Permanently…", systemImage: "trash")
        }
    }

    private func appGroupHeader(app: String, count: Int, expanded: Bool) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) {
                viewModel.toggleAppSection(app)
            }
        } label: {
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

    private var inboxOverflowMenu: some View {
        Menu {
            if !viewModel.hybridItems.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.2)) {
                        isSelecting = true
                    }
                } label: {
                    Label("Select Alerts", systemImage: "checkmark.circle")
                }
            }

            if viewModel.supportsScopedMarkAllRead && viewModel.scopedUnreadCount > 0 {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    viewModel.markAllScopedRead()
                } label: {
                    Label(viewModel.scopedMarkAllReadTitle, systemImage: "envelope.open")
                }
            }

            Menu {
                Picker("Group by", selection: $viewModel.inboxPresentation.order) {
                    Text("None").tag(InboxPresentation.Order.recent)
                    Text("App").tag(InboxPresentation.Order.byApp)
                }
                Picker("Sort", selection: $viewModel.inboxCaptureOrder) {
                    Text("Newest first").tag(InboxQuery.Order.newestFirst)
                    Text("Oldest first").tag(InboxQuery.Order.oldestFirst)
                }
                if viewModel.inboxPresentation.order == .byApp && !viewModel.hybridItems.isEmpty {
                    Divider()
                    if viewModel.inboxPresentation.hasCollapsedApps {
                        Button("Expand All App Groups") {
                            viewModel.expandAllAppSections()
                        }
                    }
                    Button("Collapse All App Groups") {
                        viewModel.collapseAllAppSections()
                    }
                }
            } label: {
                Label("Sort & Group", systemImage: "arrow.up.arrow.down")
            }

            Divider()

            if !viewModel.hideRules.isEmpty {
                Button {
                    showingHideRules = true
                } label: {
                    Label("Hide Rules (\(viewModel.hideRules.count))", systemImage: "line.3.horizontal.decrease.circle")
                }
            }

            Button {
                viewModel.reload()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .accessibilityLabel("Inbox options")
        }
    }

    private var selectionPresetMenu: some View {
        let selectedVisibleCount = selectedIDs.intersection(visibleIDs).count
        let allSelected = !visibleIDs.isEmpty && selectedVisibleCount == visibleIDs.count
        let someSelected = selectedVisibleCount > 0 && !allSelected
        let symbol = allSelected ? "checkmark.square.fill" : (someSelected ? "minus.square.fill" : "square")
        let presets: [InboxSelectionPreset] = (viewModel.inboxFilter == .flagged || viewModel.inboxFilter == .hidden)
            ? [.all, .none, .unread, .read]
            : InboxSelectionPreset.allCases

        return Menu {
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

    private var bulkActionBar: some View {
        let summary = bulkSummary
        return HStack(spacing: 4) {
            if viewModel.inboxFilter == .hidden {
                if summary.canRestore {
                    bulkBarButton(title: "Restore", systemImage: "arrow.uturn.backward", tint: NotifdexTheme.celadon) {
                        viewModel.restoreAlerts(summary.individuallyHiddenIDs)
                        clearSelection()
                    }
                }
                bulkBarButton(title: "Delete", systemImage: "trash", tint: NotifdexTheme.vermilion) {
                    itemsPendingDelete = selectedItems
                }
            } else {
                if summary.canMarkRead && summary.canMarkUnread {
                    Menu {
                        Button {
                            viewModel.setRead(summary.ids, read: true)
                            clearSelection()
                        } label: {
                            Label(summary.markReadTitle, systemImage: "envelope.open")
                        }
                        Button {
                            viewModel.setRead(summary.ids, read: false)
                            clearSelection()
                        } label: {
                            Label(summary.markUnreadTitle, systemImage: "envelope.badge")
                        }
                    } label: {
                        bulkBarLabel(title: "Read", systemImage: "envelope.open", tint: NotifdexTheme.prussian)
                    }
                } else {
                    bulkBarButton(
                        title: summary.bulkReadTarget ? "Read" : "Unread",
                        systemImage: summary.bulkReadTarget ? "envelope.open" : "envelope.badge",
                        tint: NotifdexTheme.prussian
                    ) {
                        viewModel.setRead(summary.ids, read: summary.bulkReadTarget)
                        clearSelection()
                    }
                }

                bulkBarButton(
                    title: summary.bulkFlagTarget ? "Flag" : "Unflag",
                    systemImage: summary.bulkFlagTarget ? "flag" : "flag.slash",
                    tint: NotifdexTheme.sienna
                ) {
                    viewModel.setFlag(summary.ids, flagged: summary.bulkFlagTarget)
                    clearSelection()
                }

                bulkBarButton(
                    title: summary.bulkSaveTarget ? "Save" : "Unsave",
                    systemImage: summary.bulkSaveTarget ? "bookmark" : "bookmark.slash",
                    tint: NotifdexTheme.celadon
                ) {
                    viewModel.setSaved(summary.ids, saved: summary.bulkSaveTarget)
                    clearSelection()
                }

                Menu {
                    ForEach(FollowUpSchedulePreset.allCases) { preset in
                        Button(preset.title) {
                            viewModel.scheduleFollowUps(summary.ids, preset: preset)
                            clearSelection()
                        }
                    }
                    if summary.canMarkDone {
                        Divider()
                        Button {
                            let openEntries = selectedEntries.filter { $0.dueAt != nil && !$0.done }
                            viewModel.completeFollowUps(openEntries)
                            clearSelection()
                        } label: {
                            Label(summary.markDoneTitle, systemImage: "checkmark.circle")
                        }
                    }
                } label: {
                    bulkBarLabel(title: "Follow Up", systemImage: "calendar.badge.plus", tint: .primary)
                }

                Menu {
                    Button {
                        viewModel.hideAlerts(summary.ids)
                        clearSelection()
                    } label: {
                        Label(summary.hideTitle, systemImage: "eye.slash")
                    }
                    if summary.canHideByTitle || summary.canHideByBody {
                        Divider()
                    }
                    if summary.canHideByTitle {
                        Button {
                            viewModel.addHideRules(summary.titleHideRules)
                            clearSelection()
                        } label: {
                            Label(summary.hideByTitleTitle, systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                    if summary.canHideByBody {
                        Button {
                            viewModel.addHideRules(summary.bodyHideRules)
                            clearSelection()
                        } label: {
                            Label(summary.hideByBodyTitle, systemImage: "line.3.horizontal.decrease.circle")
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

    private func toggleRowSelection(_ id: Int64) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.18)) {
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
                if selectedIDs.isEmpty {
                    isSelecting = false
                }
            } else {
                selectedIDs.insert(id)
                isSelecting = true
            }
        }
    }

    private func clearSelection() {
        withAnimation(.snappy(duration: 0.18)) {
            selectedIDs.removeAll()
            isSelecting = false
        }
    }

    private func revealScopeBar() {
        scopeBarScrollDriver.reveal()
        if isScopeBarCollapsed {
            isScopeBarCollapsed = false
        }
    }

    private var inboxHeaderControls: some View {
        VStack(spacing: 0) {
            if !viewModel.availableAppsInInbox.isEmpty
                || viewModel.inboxPresentation.order == .byApp
                || viewModel.inboxCaptureOrder == .oldestFirst
                || (viewModel.inboxFilter == .unread && viewModel.scopedUnreadCount > 0) {
                filterBar
            }
            if viewModel.inboxFilter == .hidden && !viewModel.hideRules.isEmpty {
                hideRulesBanner
            }
            if !viewModel.hybridItems.isEmpty {
                Divider()
            }
        }
    }

    private var hideRulesBanner: some View {
        Button {
            showingHideRules = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .foregroundStyle(NotifdexTheme.prussian)
                Text("\(viewModel.hideRules.filter(\.enabled).count) active hide rules (\(viewModel.hideRules.count) total)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text("Manage")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.prussian)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground))
        }
        .buttonStyle(.plain)
    }

    private var scopePicker: some View {
        Picker("Filter", selection: $viewModel.inboxFilter) {
            ForEach(InboxTabFilter.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if viewModel.inboxFilter == .unread && viewModel.scopedUnreadCount > 0 && !isInSelectionMode {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        viewModel.markAllScopedRead()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "envelope.open")
                                .font(.caption2.weight(.semibold))
                            Text("Mark all read")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.14)))
                        .foregroundStyle(NotifdexTheme.prussian)
                    }
                    .buttonStyle(.plain)
                }

                if viewModel.inboxPresentation.order == .byApp {
                    Button {
                        viewModel.inboxPresentation.order = .recent
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.grid.2x2")
                                .font(.caption2)
                            Text("By App")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(NotifdexTheme.sienna.opacity(0.16)))
                        .foregroundStyle(NotifdexTheme.sienna)
                    }
                    .buttonStyle(.plain)
                }

                if viewModel.inboxCaptureOrder == .oldestFirst {
                    Button {
                        viewModel.inboxCaptureOrder = .newestFirst
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up")
                                .font(.caption2)
                            Text("Oldest first")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(NotifdexTheme.sienna.opacity(0.16)))
                        .foregroundStyle(NotifdexTheme.sienna)
                    }
                    .buttonStyle(.plain)
                }

                if !viewModel.availableAppsInInbox.isEmpty {
                    FilterChip(
                        title: "All",
                        count: viewModel.scopedAllAppsCount,
                        color: NotifdexTheme.prussian,
                        isSelected: viewModel.selectedAppFilter == nil
                    ) {
                        viewModel.selectedAppFilter = nil
                    }

                    ForEach(viewModel.availableAppsInInbox, id: \.self) { app in
                        FilterChip(
                            title: app,
                            count: viewModel.scopedAppCounts[app] ?? 0,
                            color: NotifdexTheme.color(for: app),
                            isSelected: viewModel.selectedAppFilter?.caseInsensitiveCompare(app) == .orderedSame
                        ) {
                            if viewModel.selectedAppFilter?.caseInsensitiveCompare(app) == .orderedSame {
                                viewModel.selectedAppFilter = nil
                            } else {
                                viewModel.selectedAppFilter = app
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }

    private var loadMoreRow: some View {
        VStack(spacing: 6) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.loadMoreInboxItems()
            } label: {
                HStack(spacing: 8) {
                    if viewModel.isLoadingMoreInboxItems {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(viewModel.isLoadingMoreInboxItems ? "Loading more…" : "Load more")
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
            .disabled(viewModel.isLoadingMoreInboxItems)

            if viewModel.scopedMatchingCount > viewModel.hybridItems.count {
                Text("Showing \(viewModel.hybridItems.count.formatted()) of \(viewModel.scopedMatchingCount.formatted())")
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

    private var emptyState: some View {
        ContentUnavailableView {
            Label(
                viewModel.searchText.isEmpty && viewModel.selectedAppFilter == nil && viewModel.inboxFilter == .all
                    ? "No Captured Notifications"
                    : "No Matching Alerts",
                systemImage: "tray"
            )
        } description: {
            if viewModel.searchText.isEmpty && viewModel.selectedAppFilter == nil && viewModel.inboxFilter == .all {
                Text("Connect an iOS 27 / iPadOS 27 Shortcuts Notification automation or pair iCloud Sync with your Mac to view alerts here.")
            } else if viewModel.inboxFilter == .hidden && viewModel.searchText.isEmpty && viewModel.selectedAppFilter == nil {
                Text("No hidden alerts stored on this iPhone yet. Alerts already hidden on your Mac stay local by design; synced hide rules still apply to iPhone alerts.")
            } else {
                Text("Try switching scopes or clearing your search filter.")
            }
        } actions: {
            if viewModel.inboxFilter == .all && viewModel.searchText.isEmpty && viewModel.selectedAppFilter == nil {
                VStack(spacing: 10) {
                    Button("Set Up Capture & Sync") {
                        onOpenCapture()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Try Sample Alerts") {
                        viewModel.loadSampleAlerts()
                    }
                    .buttonStyle(.bordered)
                }
            } else if viewModel.inboxFilter == .hidden && !viewModel.hideRules.isEmpty {
                Button("View Synced Hide Rules (\(viewModel.hideRules.count))") {
                    showingHideRules = true
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Reset Filters") {
                    viewModel.inboxFilter = .all
                    viewModel.selectedAppFilter = nil
                    viewModel.searchText = ""
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

struct FilterChip: View {
    let title: String
    let count: Int?
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                Text(title)
                    .font(.subheadline.weight(.medium))
                if let count {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(isSelected ? NotifdexTheme.prussian : Color(.secondarySystemBackground))
            )
            .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

private struct HybridInboxRowView: View {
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

struct HybridNotificationDetailSheet: View {
    let item: HybridInboxItem
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var showingNewPerson = false
    @State private var showingLinkExisting = false
    @State private var showingLinkedWorkspaces = false
    @State private var confirmingDeleteAlert = false
    @State private var followUpDate: Date
    @State private var followUpJustScheduled = false
    @State private var followUpFeedbackTask: Task<Void, Never>?
    @State private var openAppFailureMessage: String?
    @State private var openAppFailureTask: Task<Void, Never>?
    @State private var showingScheduleEventSheet = false
    @State private var showingLinkEventSheet = false
    @StateObject private var detailCalendarModel = IOSCalendarStoreModel()

    init(item: HybridInboxItem, viewModel: AppViewModel) {
        self.item = item
        self.viewModel = viewModel
        let initialDate: Date
        if let dueAt = item.primary.dueAt, !item.primary.done {
            initialDate = Date(timeIntervalSince1970: dueAt)
        } else {
            initialDate = Calendar.current.date(byAdding: .hour, value: 4, to: Date()) ?? Date()
        }
        _followUpDate = State(initialValue: initialDate)
    }

    private var entry: InboxEntry {
        viewModel.latestEntry(for: item)
    }

    private var hasActiveFollowUp: Bool {
        entry.dueAt != nil && !entry.done
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Notification") {
                    LabeledContent("App", value: entry.app)
                    LabeledContent("Title", value: entry.title.isEmpty ? "—" : entry.title)
                    if !entry.subtitle.isEmpty {
                        LabeledContent("Subtitle", value: entry.subtitle)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Body")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(entry.body.isEmpty ? "No message body exposed." : entry.body)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                    if viewModel.canOpenAlertApp(entry.app) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.openAlertApp(entry.app) { message in
                                showOpenAppFailure(message)
                            }
                        } label: {
                            Label("Open in \(entry.app)", systemImage: "arrow.up.forward.app")
                                .fontWeight(.medium)
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                    }
                }

                Section("Follow-up") {
                    if let dueAt = entry.dueAt, !entry.done {
                        HStack(spacing: 8) {
                            Image(systemName: "calendar.badge.clock")
                                .foregroundStyle(NotifdexTheme.celadon)
                            Text("Scheduled for \(Date(timeIntervalSince1970: dueAt).formatted(date: .abbreviated, time: .shortened))")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    DatePicker("Remind at", selection: $followUpDate, displayedComponents: [.date, .hourAndMinute])

                    Button {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        viewModel.scheduleFollowUp(entry, dueDate: followUpDate)
                        followUpFeedbackTask?.cancel()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.7)) {
                            followUpJustScheduled = true
                        }
                        followUpFeedbackTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            guard !Task.isCancelled else { return }
                            withAnimation(.easeOut(duration: 0.25)) {
                                followUpJustScheduled = false
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: followUpJustScheduled ? "checkmark.circle.fill" : (hasActiveFollowUp ? "calendar.badge.clock" : "calendar.badge.plus"))
                                .contentTransition(.symbolEffect(.replace))
                                .foregroundStyle(followUpJustScheduled ? NotifdexTheme.celadon : NotifdexTheme.prussian)
                            Text(followUpJustScheduled ? "Follow-up Scheduled" : (hasActiveFollowUp ? "Update Follow-up" : "Schedule Follow-up"))
                                .fontWeight(followUpJustScheduled ? .semibold : .regular)
                                .foregroundStyle(followUpJustScheduled ? NotifdexTheme.celadon : NotifdexTheme.prussian)
                            Spacer()
                            if followUpJustScheduled {
                                Text("Saved to Today")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(NotifdexTheme.celadon)
                                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                            }
                        }
                    }

                    if hasActiveFollowUp {
                        Button {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            withAnimation(.snappy(duration: 0.25)) {
                                followUpJustScheduled = false
                                viewModel.completeFollowUp(entry)
                            }
                        } label: {
                            Label("Complete Follow-up", systemImage: "checkmark.circle")
                                .foregroundStyle(NotifdexTheme.celadon)
                        }
                    }
                }
                .animation(.snappy(duration: 0.25), value: hasActiveFollowUp)
                .animation(.spring(response: 0.32, dampingFraction: 0.72), value: followUpJustScheduled)

                Section("Calendar") {
                    let links = viewModel.calendarLinks(forObservationID: entry.id)
                    ForEach(links) { link in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(link.eventTitle)
                                    .font(.subheadline.weight(.medium))
                                Text("\(link.startDate, style: .date) · \(link.startDate, style: .time) · \(link.calendarTitle)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                viewModel.unlinkCalendarEvent(link.key, from: entry.id)
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    Button {
                        showingScheduleEventSheet = true
                    } label: {
                        Label("Schedule Calendar Event…", systemImage: "calendar.badge.plus")
                    }

                    Button {
                        showingLinkEventSheet = true
                    } label: {
                        Label("Link to Calendar Event…", systemImage: "link")
                    }
                }

                Section("Workflow Actions") {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.22)) {
                            viewModel.toggleRead(entry)
                        }
                    } label: {
                        Label(entry.isRead ? "Mark Unread" : "Mark Read",
                              systemImage: entry.isRead ? "envelope.badge" : "envelope.open")
                            .contentTransition(.symbolEffect(.replace))
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.22)) {
                            viewModel.toggleFlag(entry)
                        }
                    } label: {
                        Label(entry.isFlagged ? "Remove Flag" : "Flag Alert",
                              systemImage: entry.isFlagged ? "flag.slash" : "flag.fill")
                            .contentTransition(.symbolEffect(.replace))
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.22)) {
                            viewModel.toggleSaved(entry)
                        }
                    } label: {
                        Label(entry.saved ? "Remove from Saved" : "Save Alert",
                              systemImage: entry.saved ? "bookmark.slash" : "bookmark.fill")
                            .contentTransition(.symbolEffect(.replace))
                    }

                    if viewModel.inboxFilter == .hidden {
                        if entry.individuallyHidden {
                            Button {
                                viewModel.restoreAlert(entry)
                                dismiss()
                            } label: {
                                Label("Restore Alert", systemImage: "arrow.uturn.backward")
                            }
                        }
                        if entry.titleFiltered {
                            Button {
                                viewModel.removeHideRule(InboxRuleMatch(app: entry.app, field: .title, text: entry.title))
                                dismiss()
                            } label: {
                                Label("Remove Title Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
                            }
                        }
                        if entry.bodyFiltered {
                            Button {
                                viewModel.removeHideRule(InboxRuleMatch(app: entry.app, field: .body, text: entry.body))
                                dismiss()
                            } label: {
                                Label("Remove Body Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
                            }
                        }
                        if entry.appFiltered {
                            Button {
                                viewModel.removeHideRule(InboxRuleMatch(app: entry.app, field: .app, text: entry.app))
                                dismiss()
                            } label: {
                                Label("Remove \(entry.app) App Hide Rule", systemImage: "line.3.horizontal.decrease.circle")
                            }
                        }
                    } else {
                        Button(role: .destructive) {
                            viewModel.hideAlert(entry)
                            dismiss()
                        } label: {
                            Label("Hide Alert", systemImage: "eye.slash")
                        }

                        if entry.app != "Unknown app" {
                            if !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button(role: .destructive) {
                                    viewModel.addHideRule(app: entry.app, field: .title, text: entry.title)
                                    dismiss()
                                } label: {
                                    Label("Hide All with This Title", systemImage: "eye.slash.fill")
                                }
                            }
                            if !entry.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button(role: .destructive) {
                                    viewModel.addHideRule(app: entry.app, field: .body, text: entry.body)
                                    dismiss()
                                } label: {
                                    Label("Hide All with This Body", systemImage: "eye.slash.fill")
                                }
                            }
                            Button(role: .destructive) {
                                viewModel.addHideRule(app: entry.app, field: .app, text: entry.app)
                                dismiss()
                            } label: {
                                Label("Hide All from \(entry.app)", systemImage: "app.badge.checkmark")
                            }
                        }
                    }
                }

                Section("Person") {
                    if let personID = entry.personID, !entry.personName.isEmpty {
                        let assignedWorkspaces = viewModel.workspaces.filter {
                            (viewModel.workspaceIDsByPerson[personID] ?? []).contains($0.id)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            LabeledContent("Linked To", value: entry.personName)
                            if !assignedWorkspaces.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(assignedWorkspaces) { ws in
                                            Label(ws.name, systemImage: "square.stack.fill")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.14)))
                                                .foregroundStyle(NotifdexTheme.prussian)
                                        }
                                    }
                                }
                            }
                        }

                        Button {
                            showingLinkedWorkspaces = true
                        } label: {
                            Label("Edit Workspaces…", systemImage: "square.stack.badge.plus")
                        }

                        Button(role: .destructive) {
                            viewModel.link(entry.id, to: nil)
                        } label: {
                            Label("Unlink Person", systemImage: "person.badge.minus")
                        }
                    } else {
                        if let suggestion = viewModel.contactSuggestion(for: entry) {
                            contactSuggestionBanner(suggestion)
                        }

                        if !viewModel.people.isEmpty {
                            Button {
                                showingLinkExisting = true
                            } label: {
                                Label("Add to Existing Person…", systemImage: "person.crop.circle.badge.plus")
                            }
                        }

                        Button {
                            showingNewPerson = true
                        } label: {
                            Label("New Person…", systemImage: "person.badge.plus")
                        }
                    }
                }

                Section("Provenance") {
                    LabeledContent("Captured", value: Date(timeIntervalSince1970: entry.capturedAt).formatted(date: .abbreviated, time: .standard))
                    LabeledContent("Sources", value: item.provenanceBadges.joined(separator: " · "))
                    LabeledContent("Observations", value: "\(item.observationIDs.count)")
                }

                Section {
                    Button(role: .destructive) {
                        confirmingDeleteAlert = true
                    } label: {
                        Label("Delete Alert Permanently…", systemImage: "trash")
                    }
                }
            }
            .navigationTitle(entry.app)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingNewPerson) {
                NewPersonSheet(
                    viewModel: viewModel,
                    linkingEntry: entry,
                    initialWorkspaceIDs: []
                )
            }
            .sheet(isPresented: $showingLinkExisting) {
                LinkExistingPersonSheet(entry: entry, viewModel: viewModel)
            }
            .sheet(isPresented: $showingScheduleEventSheet) {
                IOSCalendarEventComposerSheet(
                    calendarModel: detailCalendarModel,
                    initialDraft: CalendarEventDraft.suggested(from: entry, defaultCalendarID: ""),
                    linkedAlert: entry
                ) { created, alsoFollowUp in
                    viewModel.linkCalendarEvent(created, to: entry.id, alsoScheduleFollowUp: alsoFollowUp)
                }
            }
            .sheet(isPresented: $showingLinkEventSheet) {
                IOSLinkCalendarEventSheet(
                    calendarModel: detailCalendarModel,
                    alert: entry
                ) { selected in
                    viewModel.linkCalendarEvent(selected, to: entry.id)
                }
            }
            .sheet(isPresented: $showingLinkedWorkspaces) {
                if let personID = entry.personID {
                    PersonWorkspacesSheet(
                        personID: personID,
                        personName: entry.personName,
                        viewModel: viewModel
                    )
                }
            }
            .confirmationDialog(
                "Delete alert permanently?",
                isPresented: $confirmingDeleteAlert,
                titleVisibility: .visible
            ) {
                Button("Delete Permanently", role: .destructive) {
                    viewModel.deleteAlert(item)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This device only: permanently removes this notification from this iPhone. People, Notes, and your paired Mac are not affected.")
            }
            .overlay(alignment: .bottom) {
                if let message = openAppFailureMessage {
                    Button {
                        openAppFailureTask?.cancel()
                        withAnimation(.easeOut(duration: 0.2)) {
                            openAppFailureMessage = nil
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(NotifdexTheme.sienna)
                            Text(message)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.28), value: openAppFailureMessage)
            .task(id: item.id) {
                viewModel.markOpened(item.primary)
            }
            .onDisappear {
                followUpFeedbackTask?.cancel()
                openAppFailureTask?.cancel()
            }
        }
    }

    private func showOpenAppFailure(_ message: String) {
        openAppFailureTask?.cancel()
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        withAnimation(.snappy(duration: 0.28)) {
            openAppFailureMessage = message
        }
        openAppFailureTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if openAppFailureMessage == message {
                    openAppFailureMessage = nil
                }
            }
        }
    }

    @ViewBuilder
    private func contactSuggestionBanner(_ match: ContactSuggestionMatch) -> some View {
        switch match {
        case .single(let suggestion):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(NotifdexTheme.prussian)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Suggested Match: \(suggestion.person.name)")
                            .font(.subheadline.weight(.semibold))
                        Text(suggestionReasonLabel(suggestion.reason))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    Button {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        viewModel.link(entry.id, to: suggestion.person.id, rememberMatch: true)
                    } label: {
                        Label("Link & Remember", systemImage: "bolt.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(NotifdexTheme.prussian)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        viewModel.link(entry.id, to: suggestion.person.id, rememberMatch: false)
                    } label: {
                        Text("Link Once")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)

        case .ambiguous(let candidates):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "person.2.fill")
                        .foregroundStyle(NotifdexTheme.sienna)
                    Text("Multiple Possible Matches")
                        .font(.subheadline.weight(.semibold))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(candidates) { person in
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                viewModel.link(entry.id, to: person.id, rememberMatch: false)
                            } label: {
                                Label(person.name, systemImage: "person.crop.circle.badge.plus")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func suggestionReasonLabel(_ reason: PersonSuggestionReason) -> String {
        switch reason {
        case .savedHandle(let platform):
            return "Matches saved \(platform) handle"
        case .displayName:
            return "Matches display name"
        }
    }
}

private struct LinkExistingPersonSheet: View {
    let entry: InboxEntry
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var rememberMatch = true

    private var filteredPeople: [PersonRecord] {
        AppViewModel.filterPeople(viewModel.people, query: searchText)
    }

    var body: some View {
        NavigationStack {
            List {
                if !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        Toggle("Remember this match", isOn: $rememberMatch)
                    } footer: {
                        Text("Automatically link future \(entry.app) alerts with title “\(entry.title)” to the person you choose.")
                    }
                }

                Section("People") {
                    if filteredPeople.isEmpty {
                        Text("No matching people.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredPeople) { person in
                            let wsIDs = viewModel.workspaceIDsByPerson[person.id] ?? []
                            let assigned = viewModel.workspaces.filter { wsIDs.contains($0.id) }
                            Button {
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                viewModel.link(
                                    entry.id,
                                    to: person.id,
                                    rememberMatch: rememberMatch && !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                )
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(NotifdexTheme.prussian.opacity(0.16))
                                        .frame(width: 30, height: 30)
                                        .overlay(
                                            Text(ContactSuggestions.initials(for: person.name))
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(NotifdexTheme.prussian)
                                        )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(person.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        if !assigned.isEmpty {
                                            Text(assigned.map(\.name).joined(separator: " · "))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Link to Person")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search people")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct HideRulesSheet: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var editingRule: CustomHideRule?
    @State private var showingNewRule = false

    private var filteredCustomRules: [CustomHideRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return viewModel.customHideRules }
        return viewModel.customHideRules.filter { $0.matchesSearchQuery(query) }
    }

    private var filteredRules: [InboxFilter] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return viewModel.hideRules }
        return viewModel.hideRules.filter { rule in
            rule.match.app.localizedCaseInsensitiveContains(query)
                || rule.match.text.localizedCaseInsensitiveContains(query)
                || rule.match.field.displayLabel.localizedCaseInsensitiveContains(query)
        }
    }

    private var totalRulesCount: Int {
        viewModel.customHideRules.count + viewModel.hideRules.count
    }

    var body: some View {
        NavigationStack {
            List {
                if filteredCustomRules.isEmpty && filteredRules.isEmpty {
                    ContentUnavailableView(
                        totalRulesCount == 0 ? "No Hide Rules" : "No Matching Rules",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text(totalRulesCount == 0
                                          ? "Tap + to create a custom hide rule by app, keywords, or regex. Rules sync across your devices."
                                          : "Try a different app or text filter.")
                    )
                } else {
                    if !filteredCustomRules.isEmpty {
                        Section("Custom Filter Rules") {
                            ForEach(filteredCustomRules) { rule in
                                HStack(alignment: .center, spacing: 10) {
                                    Button {
                                        editingRule = rule
                                    } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(rule.appSummary)
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(NotifdexTheme.prussian)
                                                if rule.isStructured {
                                                    if rule.conditions.count > 1 {
                                                        Text(rule.combinator.shortLabel)
                                                            .font(.caption2.weight(.medium))
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 1)
                                                            .background(Capsule().fill(Color(.secondarySystemFill)))
                                                            .foregroundStyle(.secondary)
                                                    }
                                                } else if rule.field != .app {
                                                    Text(rule.field.displayLabel)
                                                        .font(.caption2.weight(.medium))
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1)
                                                        .background(Capsule().fill(Color(.secondarySystemFill)))
                                                        .foregroundStyle(.secondary)
                                                    Text(rule.matchMode.shortLabel)
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                                if !rule.enabled {
                                                    Text("Paused")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(NotifdexTheme.sienna)
                                                }
                                            }
                                            Text(rule.ruleSummary)
                                                .font(.subheadline)
                                                .foregroundStyle(rule.enabled ? .primary : .secondary)
                                                .lineLimit(2)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)

                                    Toggle("", isOn: Binding(
                                        get: { rule.enabled },
                                        set: { enabled in
                                            viewModel.setCustomHideRuleEnabled(rule, enabled: enabled)
                                        }
                                    ))
                                    .labelsHidden()
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        viewModel.removeCustomHideRule(rule)
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }

                    if !filteredRules.isEmpty {
                        Section("Exact Match Rules") {
                            ForEach(filteredRules) { rule in
                                HStack(alignment: .center, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(rule.match.app)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(NotifdexTheme.color(for: rule.match.app))
                                            Text(rule.match.field.displayLabel)
                                                .font(.caption2.weight(.medium))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Capsule().fill(Color(.secondarySystemFill)))
                                                .foregroundStyle(.secondary)
                                            if !rule.enabled {
                                                Text("Paused")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(NotifdexTheme.sienna)
                                            }
                                        }
                                        Text(rule.match.field == .app ? "All alerts from \(rule.match.app)" : rule.match.text)
                                            .font(.subheadline)
                                            .foregroundStyle(rule.enabled ? .primary : .secondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    Toggle("", isOn: Binding(
                                        get: { rule.enabled },
                                        set: { enabled in
                                            viewModel.setHideRuleEnabled(rule.match, enabled: enabled)
                                        }
                                    ))
                                    .labelsHidden()
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        viewModel.removeHideRule(rule.match)
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                                .contextMenu {
                                    Button {
                                        viewModel.setHideRuleEnabled(rule.match, enabled: !rule.enabled)
                                    } label: {
                                        Label(rule.enabled ? "Pause Rule" : "Resume Rule",
                                              systemImage: rule.enabled ? "pause.circle" : "play.circle")
                                    }
                                    Button(role: .destructive) {
                                        viewModel.removeHideRule(rule.match)
                                    } label: {
                                        Label("Delete Rule", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search app or rule text")
            .navigationTitle("Hide Rules (\(totalRulesCount))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingNewRule = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New Hide Rule")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingNewRule) {
                CustomHideRuleEditorSheetiOS(viewModel: viewModel, existingRule: nil)
            }
            .sheet(item: $editingRule) { rule in
                CustomHideRuleEditorSheetiOS(viewModel: viewModel, existingRule: rule)
            }
        }
    }
}

private struct CustomHideRuleEditorSheetiOS: View {
    @ObservedObject var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss
    let existingRule: CustomHideRule?

    @State private var allApps: Bool
    @State private var selectedApps: [String]
    @State private var customAppText = ""
    @State private var combinator: CustomHideRuleCombinator
    @State private var conditions: [CustomHideRuleCondition]
    @State private var enabled: Bool

    init(viewModel: AppViewModel, existingRule: CustomHideRule?) {
        self.viewModel = viewModel
        self.existingRule = existingRule
        _allApps = State(initialValue: existingRule?.apps.isEmpty ?? true)
        _selectedApps = State(initialValue: existingRule?.apps ?? [])
        if let existingRule {
            let projected = existingRule.editableConditionsAndCombinator()
            _combinator = State(initialValue: projected.combinator)
            _conditions = State(initialValue: projected.conditions)
        } else {
            _combinator = State(initialValue: .all)
            _conditions = State(initialValue: [CustomHideRuleCondition(field: .any, op: .contains, value: "")])
        }
        _enabled = State(initialValue: existingRule?.enabled ?? true)
    }

    private var availableApps: [String] {
        CustomHideRule.normalizeApps(Array(viewModel.coreAppCounts.keys) + selectedApps)
    }

    private var draftRule: CustomHideRule {
        let apps = allApps ? [] : selectedApps
        if conditions.isEmpty {
            return CustomHideRule(
                id: existingRule?.id ?? UUID().uuidString.lowercased(),
                apps: apps,
                field: .app,
                matchMode: .exactPhrase,
                pattern: "",
                combinator: combinator,
                conditions: [],
                enabled: enabled
            )
        }
        let cleaned = conditions.map {
            CustomHideRuleCondition(id: $0.id, field: $0.field, op: $0.op, value: $0.trimmedValue)
        }
        return CustomHideRule(
            id: existingRule?.id ?? UUID().uuidString.lowercased(),
            apps: apps,
            field: .any,
            matchMode: .exactPhrase,
            pattern: "",
            combinator: combinator,
            conditions: cleaned,
            enabled: enabled
        )
    }

    private var previewResult: Result<CustomHideRulePreview, Error> {
        viewModel.previewCustomHideRuleDetails(draftRule, sampleLimit: 3)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("App Scope") {
                    Toggle("All Apps", isOn: $allApps)
                    if !allApps {
                        ForEach(availableApps, id: \.self) { app in
                            Button {
                                if selectedApps.contains(app) {
                                    selectedApps.removeAll { $0 == app }
                                } else {
                                    selectedApps = CustomHideRule.normalizeApps(selectedApps + [app])
                                }
                            } label: {
                                HStack {
                                    Text(app).foregroundStyle(.primary)
                                    Spacer()
                                    if selectedApps.contains(app) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(NotifdexTheme.prussian)
                                    }
                                }
                            }
                        }
                        HStack {
                            TextField("Add app name…", text: $customAppText)
                            Button("Add") {
                                let trimmed = customAppText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                selectedApps = CustomHideRule.normalizeApps(selectedApps + [trimmed])
                                customAppText = ""
                            }
                            .disabled(customAppText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }

                Section("Conditions") {
                    Picker("Hide alerts matching", selection: $combinator) {
                        ForEach(CustomHideRuleCombinator.allCases) { comb in
                            Text(comb.displayLabel).tag(comb)
                        }
                    }

                    if conditions.isEmpty {
                        Text(
                            allApps
                                ? "Add at least one condition, or turn off All Apps to mute an entire app."
                                : "No text conditions — hides all alerts from the selected app(s)."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        ForEach($conditions) { $condition in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Picker("Field", selection: $condition.field) {
                                        ForEach(CustomHideRuleConditionField.allCases) { f in
                                            Text(f.displayLabel).tag(f)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)

                                    Picker("Operator", selection: $condition.op) {
                                        ForEach(CustomHideRuleConditionOperator.allCases) { op in
                                            Text(op.displayLabel).tag(op)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)

                                    Spacer()

                                    Button(role: .destructive) {
                                        let removeID = condition.id
                                        conditions.removeAll { $0.id == removeID }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Remove condition")
                                }

                                TextField(condition.op.placeholder, text: $condition.value)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(condition.op == .regex ? .body.monospaced() : .body)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Button {
                        let nextField: CustomHideRuleConditionField = conditions.isEmpty ? .any : .body
                        conditions.append(CustomHideRuleCondition(field: nextField, op: .contains, value: ""))
                    } label: {
                        Label("Add Condition", systemImage: "plus.circle")
                    }
                }

                Section("Preview") {
                    switch previewResult {
                    case .success(let preview):
                        Label(
                            preview.count == 1 ? "Matches 1 stored alert" : "Matches \(preview.count) stored alerts",
                            systemImage: "eye.slash"
                        )
                        .foregroundStyle(.secondary)
                        ForEach(Array(preview.sampleAlerts.enumerated()), id: \.offset) { _, sample in
                            HStack(spacing: 6) {
                                Text(sample.app)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(NotifdexTheme.prussian)
                                Text(sample.title.isEmpty ? sample.body : sample.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    case .failure(let error):
                        Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(NotifdexTheme.sienna)
                    }
                }
            }
            .navigationTitle(existingRule == nil ? "New Hide Rule" : "Edit Hide Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        viewModel.saveCustomHideRule(draftRule)
                        dismiss()
                    }
                    .disabled({
                        if case .failure = previewResult { return true }
                        return false
                    }())
                }
            }
        }
    }
}
