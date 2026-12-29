import NotifdexCore
import SwiftUI
import UIKit

struct InboxScreen: View {
    private static let topAnchorID = "inbox-top-anchor"

    @Bindable var store: InboxStore
    let dependencies: AppDependencies
    var scrollToTopToken: Int = 0
    let onOpenCapture: () -> Void
    var captureSetupIncomplete: Bool = false
    var onOpenUtility: ((GlobalUtilityDestination) -> Void)? = nil

    @State private var inspectedItem: HybridInboxItem?
    @State private var itemsPendingDelete: [HybridInboxItem] = []
    @State private var showingHideRules = false
    @State private var hideRulePrefillRequest: CustomHideRulePrefillRequest?
    @State private var selectedIDs: Set<Int64> = []
    @State private var isSelecting = false
    @State private var isScopeBarCollapsed = false
    @State private var scopeBarHeight: CGFloat = 44
    @State private var scopeBarScrollDriver = InboxScopeBarScrollDriver()

    private var isInSelectionMode: Bool {
        isSelecting || !selectedIDs.isEmpty
    }

    private var visibleEntries: [InboxEntry] {
        store.items.map(\.primary)
    }

    private var selectedEntries: [InboxEntry] {
        InboxSelectionState.resolveTargets(ids: selectedIDs, visibleEntries: visibleEntries)
    }

    private var selectedItems: [HybridInboxItem] {
        store.items.filter { selectedIDs.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                ScrollViewReader { proxy in
                    List {
                        InboxHeaderBar(
                            store: store,
                            isInSelectionMode: isInSelectionMode,
                            topInset: scopeBarHeight,
                            onOpenHideRules: { showingHideRules = true }
                        )
                        .id(Self.topAnchorID)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)

                        if store.items.isEmpty {
                            Group {
                                switch InitialLoadEmptyState.resolve(
                                    hasCompletedInitialLoad: store.hasCompletedInitialLoad,
                                    errorMessage: store.errorMessage
                                ) {
                                case .loading:
                                    VStack(spacing: 12) {
                                        ProgressView()
                                        Text("Loading notifications…")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 56)
                                case .error(let message):
                                    ContentUnavailableView {
                                        Label("Couldn't Load Notifications", systemImage: "exclamationmark.triangle")
                                    } description: {
                                        Text(message)
                                    } actions: {
                                        Button("Retry") {
                                            store.reload()
                                        }
                                        .buttonStyle(.borderedProminent)
                                    }
                                case .empty:
                                    InboxEmptyStateView(
                                        store: store,
                                        onOpenCapture: onOpenCapture,
                                        onLoadSamples: { dependencies.loadSampleAlerts() },
                                        onOpenHideRules: { showingHideRules = true }
                                    )
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        } else {
                            ForEach(store.sections) { section in
                                if let app = section.app {
                                    Section {
                                        if section.expanded {
                                            sectionRows(section.items)
                                        }
                                    } header: {
                                        InboxAppGroupHeader(
                                            app: app,
                                            count: section.items.count,
                                            expanded: section.expanded
                                        ) {
                                            withAnimation(.snappy(duration: 0.2)) {
                                                store.toggleAppSection(app)
                                            }
                                        }
                                    }
                                } else {
                                    sectionRows(section.items)
                                }
                            }

                            if store.hasMore {
                                InboxLoadMoreRow(store: store)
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
                        await store.reloadAsync()
                    }
                    .onChange(of: scrollToTopToken) { _, _ in
                        withAnimation(.snappy(duration: 0.24)) {
                            revealScopeBar()
                            proxy.scrollTo(Self.topAnchorID, anchor: .top)
                        }
                    }
                }

                InboxScopePicker(filter: $store.filter)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { _, newHeight in
                        if newHeight > 0, abs(newHeight - scopeBarHeight) > 0.5 {
                            scopeBarHeight = newHeight
                        }
                    }
                    .offset(y: isScopeBarCollapsed ? -scopeBarHeight : 0)
                    .opacity(isScopeBarCollapsed ? 0 : 1)
                    .allowsHitTesting(!isScopeBarCollapsed)
                    .accessibilityHidden(isScopeBarCollapsed)
                    .clipped()
                    .animation(.snappy(duration: 0.24), value: isScopeBarCollapsed)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !selectedIDs.isEmpty {
                    InboxBulkActionBar(
                        store: store,
                        selectedEntries: selectedEntries,
                        selectedItems: selectedItems,
                        onRequestDelete: { targets in
                            itemsPendingDelete = targets
                        },
                        onClearSelection: clearSelection,
                        onCreateHideRule: { targets in
                            hideRulePrefillRequest = CustomHideRulePrefillRequest(entries: targets)
                        },
                        onManageHideRules: {
                            showingHideRules = true
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: selectedIDs.isEmpty)
            .onChange(of: store.itemsRevision) { _, _ in
                if store.items.isEmpty {
                    revealScopeBar()
                }
                if !selectedIDs.isEmpty {
                    let pruned = InboxSelectionState.pruningUnavailable(
                        selection: selectedIDs,
                        visibleIDs: store.visibleIDs
                    )
                    if pruned != selectedIDs {
                        selectedIDs = pruned
                        if pruned.isEmpty { isSelecting = false }
                    }
                }
            }
            .onChange(of: store.filter) { _, _ in
                revealScopeBar()
                if isInSelectionMode {
                    clearSelection()
                }
            }
            .navigationTitle(isInSelectionMode ? "\(selectedIDs.count) selected" : "Inbox")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $store.searchText, prompt: "Search app, title, or message")
            .toolbar {
                if isInSelectionMode {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") {
                            clearSelection()
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        InboxSelectionPresetMenu(
                            filter: store.filter,
                            visibleEntries: visibleEntries,
                            visibleIDs: store.visibleIDs,
                            selectedIDs: $selectedIDs,
                            isSelecting: $isSelecting
                        )
                    }
                } else {
                    if dependencies.settingsStore.settings.paused {
                        ToolbarItem(placement: .topBarLeading) {
                            Label("Paused", systemImage: "pause.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NotifdexTheme.sienna)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        InboxOverflowMenu(
                            store: store,
                            onBeginSelection: {
                                withAnimation(.snappy(duration: 0.2)) {
                                    isSelecting = true
                                }
                            },
                            onOpenHideRules: { showingHideRules = true },
                            captureSetupIncomplete: captureSetupIncomplete,
                            onOpenUtility: onOpenUtility
                        )
                    }
                }
            }
            .sheet(item: $inspectedItem) { item in
                AlertDetailSheet(item: item, dependencies: dependencies)
            }
            .sheet(isPresented: $showingHideRules) {
                HideRulesSheet(store: store)
            }
            .sheet(item: $hideRulePrefillRequest) { request in
                CustomHideRuleEditorSheet(store: store, existingRule: nil, prefilledFrom: request.entries)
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
                        store.deleteAlerts(targets)
                        clearSelection()
                    }
                }
                Button("Cancel", role: .cancel) {
                    itemsPendingDelete = []
                }
            } message: {
                Text("This device only: permanently removes the selected notification(s) from this iPhone. People, Notes, and your paired Mac are not affected.")
            }
            .task {
                store.setActive(true)
            }
            .onDisappear {
                store.setActive(false)
            }
        }
    }

    @ViewBuilder
    private func sectionRows(_ items: [HybridInboxItem]) -> some View {
        ForEach(items) { item in
            let isSelected = selectedIDs.contains(item.id)
            InboxRowView(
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
                        store.toggleRead(item.primary)
                    }
                } label: {
                    Label(
                        item.primary.isRead ? "Unread" : "Read",
                        systemImage: item.primary.isRead ? "envelope.badge" : "envelope.open"
                    )
                }
                .tint(NotifdexTheme.prussian)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.25)) {
                        store.toggleFlag(item.primary)
                    }
                } label: {
                    Label(
                        item.primary.isFlagged ? "Unflag" : "Flag",
                        systemImage: item.primary.isFlagged ? "flag.slash" : "flag"
                    )
                }
                .tint(NotifdexTheme.sienna)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if store.filter == .hidden {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(.snappy(duration: 0.25)) {
                            store.restoreAlert(item.primary)
                        }
                    } label: {
                        Label("Restore", systemImage: "arrow.uturn.backward")
                    }
                    .tint(NotifdexTheme.celadon)
                } else {
                    Button(role: .destructive) {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(.snappy(duration: 0.25)) {
                            store.hideAlert(item.primary)
                        }
                    } label: {
                        Label("Hide", systemImage: "eye.slash")
                    }
                }
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.25)) {
                        store.toggleSaved(item.primary)
                    }
                } label: {
                    Label(
                        item.primary.saved ? "Unsave" : "Save",
                        systemImage: item.primary.saved ? "bookmark.slash" : "bookmark"
                    )
                }
                .tint(NotifdexTheme.celadon)
            }
            .contextMenu {
                InboxRowContextMenu(
                    item: item,
                    store: store,
                    isSelected: isSelected,
                    canOpenApp: dependencies.canOpenAlertApp(item.primary.app),
                    onToggleSelection: { toggleRowSelection(item.id) },
                    onOpenApp: { dependencies.openAlertApp(item.primary.app) },
                    onRequestDelete: { itemsPendingDelete = [item] },
                    onCreateHideRule: {
                        hideRulePrefillRequest = CustomHideRulePrefillRequest(entries: [item.primary])
                    },
                    onManageHideRules: {
                        showingHideRules = true
                    }
                )
            }
        }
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
}
