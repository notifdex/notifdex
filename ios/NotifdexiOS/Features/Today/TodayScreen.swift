import NotifdexCore
import SwiftUI
import UIKit

enum TodayDisplaySegment: String, CaseIterable, Identifiable {
    case followUps = "Follow-ups"
    case calendar = "Calendar"
    var id: String { rawValue }
}

enum TodayFollowUpsTopScrollTarget: Equatable {
    case headerControls
    case firstItem(Int64)
}

struct TodayScreen: View {
    static let topAnchorID = "today-followups-top-anchor"

    @Bindable var store: TodayCalendarStore
    let dependencies: AppDependencies
    var scrollToTopToken: Int = 0
    var captureSetupIncomplete: Bool = false
    var onOpenUtility: ((GlobalUtilityDestination) -> Void)? = nil

    @State private var segment: TodayDisplaySegment = .followUps
    @State private var inspectedItem: HybridInboxItem?
    @State private var completingIDs: Set<Int64> = []
    @State private var selectedIDs: Set<Int64> = []
    @State private var isSelecting = false

    init(
        store: TodayCalendarStore,
        dependencies: AppDependencies,
        scrollToTopToken: Int = 0,
        captureSetupIncomplete: Bool = false,
        onOpenUtility: ((GlobalUtilityDestination) -> Void)? = nil
    ) {
        self.store = store
        self.dependencies = dependencies
        self.scrollToTopToken = scrollToTopToken
        self.captureSetupIncomplete = captureSetupIncomplete
        self.onOpenUtility = onOpenUtility
    }

    static func followUpsTopScrollTarget(
        showsHeaderControls: Bool,
        firstItemID: Int64?
    ) -> TodayFollowUpsTopScrollTarget? {
        if showsHeaderControls {
            return .headerControls
        }
        if let firstItemID {
            return .firstItem(firstItemID)
        }
        return nil
    }

    private var isInSelectionMode: Bool {
        isSelecting || !selectedIDs.isEmpty
    }

    private var visibleEntries: [InboxEntry] {
        store.followUps.map(\.primary)
    }

    private var visibleIDs: Set<Int64> {
        Set(visibleEntries.map(\.id))
    }

    private var selectedEntries: [InboxEntry] {
        InboxSelectionState.resolveTargets(ids: selectedIDs, visibleEntries: visibleEntries)
    }

    private var bulkSummary: InboxBulkActionSummary {
        InboxBulkActionSummary(entries: selectedEntries)
    }

    private var showsHeaderControls: Bool {
        !store.workspaces.isEmpty
            || store.presentation.order == .byApp
            || store.sortOrder == .newestFirst
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !isInSelectionMode {
                    Picker("Today View", selection: $segment) {
                        ForEach(TodayDisplaySegment.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                if segment == .calendar && !isInSelectionMode {
                    CalendarAgendaScreen(
                        store: store,
                        dependencies: dependencies,
                        scrollToTopToken: scrollToTopToken
                    )
                } else {
                    followUpsContent
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !selectedIDs.isEmpty {
                    TodayBulkActionBar(
                        summary: bulkSummary,
                        onMarkDone: {
                            let targets = selectedEntries
                            clearSelection()
                            Task { await store.completeFollowUps(targets) }
                        },
                        onSnooze: { preset in
                            let targets = selectedEntries
                            clearSelection()
                            Task { await store.snoozeFollowUps(targets, preset: preset) }
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: selectedIDs.isEmpty)
            .onChange(of: store.followUps.map(\.id)) { _, newIDs in
                let pruned = InboxSelectionState.pruningUnavailable(selection: selectedIDs, visibleIDs: Set(newIDs))
                if pruned != selectedIDs {
                    selectedIDs = pruned
                    if pruned.isEmpty { isSelecting = false }
                }
            }
            .onAppear {
                store.setActive(true)
            }
            .onDisappear {
                store.setActive(false)
            }
            .navigationTitle(isInSelectionMode ? "\(selectedIDs.count) selected" : "Today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isInSelectionMode {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { clearSelection() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        let allSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: selectedIDs)
                        Button(allSelected ? "Clear" : "Select All") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedIDs = InboxSelectionState.toggledSelectAll(current: selectedIDs, visibleIDs: visibleIDs)
                            if selectedIDs.isEmpty { isSelecting = false }
                        }
                        .disabled(visibleIDs.isEmpty)
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        todayOverflowMenu
                    }
                }
            }
            .sheet(item: $inspectedItem) { item in
                AlertDetailSheet(item: item, dependencies: dependencies)
            }
        }
    }

    @ViewBuilder
    private var followUpsContent: some View {
        if !showsHeaderControls && store.followUps.isEmpty {
            ContentUnavailableView(
                "No Open Follow-ups",
                systemImage: "checkmark.circle",
                description: Text("Open any alert in Inbox and schedule a follow-up to track it here.")
            )
        } else {
            ScrollViewReader { proxy in
                List {
                    if showsHeaderControls {
                        todayHeaderControls
                            .id(Self.topAnchorID)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }

                    if store.followUps.isEmpty {
                        emptyFollowUpsState
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(store.todaySections) { section in
                            if let app = section.app {
                                Section {
                                    if section.expanded {
                                        todayRows(section.items)
                                    }
                                } header: {
                                    TodayAppGroupHeader(
                                        app: app,
                                        count: section.items.count,
                                        expanded: section.expanded
                                    ) {
                                        store.toggleAppSection(app)
                                    }
                                }
                            } else {
                                todayRows(section.items)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable {
                    await store.reload()
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    guard let target = Self.followUpsTopScrollTarget(
                        showsHeaderControls: showsHeaderControls,
                        firstItemID: store.todaySections.first?.items.first?.id
                    ) else { return }
                    withAnimation(.snappy(duration: 0.24)) {
                        switch target {
                        case .headerControls:
                            proxy.scrollTo(Self.topAnchorID, anchor: .top)
                        case .firstItem(let id):
                            proxy.scrollTo(id, anchor: .top)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func todayRows(_ items: [HybridInboxItem]) -> some View {
        ForEach(items) { item in
            let entry = item.primary
            FollowUpRowView(
                item: item,
                isInSelectionMode: isInSelectionMode,
                isSelected: selectedIDs.contains(item.id),
                isCompleting: completingIDs.contains(item.id),
                canOpenApp: IOSAppLaunchResolver.canOpen(appLabel: entry.app),
                onToggleSelection: { toggleSelection(item.id) },
                onComplete: { completeWithAnimation(entry) },
                onInspect: { inspectedItem = item },
                onSnooze: { preset in
                    Task { await store.snoozeFollowUps([entry], preset: preset) }
                },
                onOpenApp: { openAlertApp(entry.app) }
            )
        }
    }

    static func showsFollowUpMenuActions(for segment: TodayDisplaySegment) -> Bool {
        segment == .followUps
    }

    private var todayOverflowMenu: some View {
        @Bindable var bindableStore = store
        return Menu {
            if Self.showsFollowUpMenuActions(for: segment) {
                if !store.followUps.isEmpty {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.18)) {
                            isSelecting = true
                        }
                    } label: {
                        Label("Select Follow-ups", systemImage: "checkmark.circle")
                    }
                }

                Menu {
                    Picker("Group by", selection: $bindableStore.presentation.order) {
                        Text("None").tag(InboxPresentation.Order.recent)
                        Text("App").tag(InboxPresentation.Order.byApp)
                    }
                    Picker("Sort", selection: $bindableStore.sortOrder) {
                        Text("Soonest due first").tag(InboxQuery.Order.oldestFirst)
                        Text("Latest due first").tag(InboxQuery.Order.newestFirst)
                    }
                    if store.presentation.order == .byApp && !store.followUps.isEmpty {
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
            }

            Button {
                store.scheduleReload()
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
                .accessibilityLabel("Today options")
        }
    }

    private var todayHeaderControls: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if store.presentation.order == .byApp {
                        activeFilterPill(icon: "square.grid.2x2", label: "By App") {
                            store.presentation.order = .recent
                        }
                    }

                    if store.sortOrder == .newestFirst {
                        activeFilterPill(icon: "arrow.down", label: "Latest due first") {
                            store.sortOrder = .oldestFirst
                        }
                    }

                    if !store.workspaces.isEmpty {
                        FilterChip(
                            title: "All Workspaces",
                            count: store.allFollowUpsCount,
                            color: NotifdexTheme.prussian,
                            isSelected: store.selectedWorkspaceID == nil
                        ) {
                            store.selectedWorkspaceID = nil
                        }

                        ForEach(Array(store.workspaces.enumerated()), id: \.element.id) { index, workspace in
                            let palette = NotifdexTheme.workspacePalette
                            FilterChip(
                                title: workspace.name,
                                count: store.followUpCount(for: workspace.id),
                                color: palette[index % palette.count],
                                isSelected: store.selectedWorkspaceID == workspace.id
                            ) {
                                store.selectedWorkspaceID = (store.selectedWorkspaceID == workspace.id) ? nil : workspace.id
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            Divider()
        }
    }

    private func activeFilterPill(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2)
                Text(label)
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

    @ViewBuilder
    private var emptyFollowUpsState: some View {
        if let workspace = store.selectedWorkspace {
            ContentUnavailableView {
                Label("No Follow-ups in \(workspace.name)", systemImage: "checkmark.circle")
            } description: {
                Text("No open follow-ups are linked to people in \(workspace.name).")
            } actions: {
                Button("Show All Workspaces") {
                    store.selectedWorkspaceID = nil
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView(
                "No Open Follow-ups",
                systemImage: "checkmark.circle",
                description: Text("Open any alert in Inbox and schedule a follow-up to track it here.")
            )
        }
    }

    private func toggleSelection(_ id: Int64) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.snappy(duration: 0.18)) {
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
                if selectedIDs.isEmpty { isSelecting = false }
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

    private func openAlertApp(_ appLabel: String) {
        dependencies.openAlertApp(appLabel)
    }

    private func completeWithAnimation(_ entry: InboxEntry) {
        guard !completingIDs.contains(entry.id) else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.spring(response: 0.25, dampingFraction: 0.75)) {
            completingIDs.insert(entry.id)
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 240_000_000)
            await store.completeFollowUps([entry])
            withAnimation(.snappy(duration: 0.25)) {
                completingIDs.remove(entry.id)
            }
        }
    }
}
