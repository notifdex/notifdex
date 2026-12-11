import NotifdexCore
import SwiftUI
import UIKit

struct InboxView: View {
    private static let topAnchorID = "inbox-top-anchor"

    @ObservedObject var viewModel: AppViewModel
    var scrollToTopToken: Int = 0
    let onOpenCapture: () -> Void
    @State private var inspectedItem: HybridInboxItem?
    @State private var itemPendingDelete: HybridInboxItem?
    @State private var showingHideRules = false

    var body: some View {
        NavigationStack {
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
                        ForEach(viewModel.hybridItems) { item in
                            Button {
                                inspectedItem = item
                            } label: {
                                HybridInboxRowView(item: item)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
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
                                          systemImage: item.primary.isFlagged ? "flag.slash" : "flag.fill")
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
                                          systemImage: item.primary.saved ? "bookmark.slash" : "bookmark.fill")
                                }
                                .tint(NotifdexTheme.celadon)
                            }
                            .contextMenu {
                                Button {
                                    viewModel.toggleRead(item.primary)
                                } label: {
                                    Label(item.primary.isRead ? "Mark Unread" : "Mark Read",
                                          systemImage: item.primary.isRead ? "envelope.badge" : "envelope.open")
                                }
                                Button {
                                    viewModel.toggleFlag(item.primary)
                                } label: {
                                    Label(item.primary.isFlagged ? "Remove Flag" : "Flag Alert",
                                          systemImage: item.primary.isFlagged ? "flag.slash" : "flag.fill")
                                }
                                Button {
                                    viewModel.toggleSaved(item.primary)
                                } label: {
                                    Label(item.primary.saved ? "Remove from Saved" : "Save Alert",
                                          systemImage: item.primary.saved ? "bookmark.slash" : "bookmark.fill")
                                }
                                Divider()
                                if viewModel.inboxFilter == .hidden {
                                    Button {
                                        viewModel.restoreAlert(item.primary)
                                    } label: {
                                        Label("Restore Alert", systemImage: "arrow.uturn.backward")
                                    }
                                } else {
                                    Button {
                                        viewModel.hideAlert(item.primary)
                                    } label: {
                                        Label("Hide Alert", systemImage: "eye.slash")
                                    }
                                }
                                Button(role: .destructive) {
                                    itemPendingDelete = item
                                } label: {
                                    Label("Delete Permanently…", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable {
                    viewModel.reload()
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    withAnimation {
                        proxy.scrollTo(Self.topAnchorID, anchor: .top)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let lastHide = viewModel.lastHideAction {
                    undoHideBanner(lastHide)
                }
            }
            .animation(.snappy(duration: 0.25), value: viewModel.lastHideAction)
            .navigationTitle("Inbox")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $viewModel.searchText, prompt: "Search app, title, or message")
            .toolbar {
                if !viewModel.hideRules.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showingHideRules = true
                        } label: {
                            Label("Rules (\(viewModel.hideRules.count))", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if viewModel.settings.paused {
                        Label("Paused", systemImage: "pause.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.sienna)
                    } else {
                        Button {
                            viewModel.reload()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Refresh Inbox")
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
                "Delete alert permanently?",
                isPresented: Binding(
                    get: { itemPendingDelete != nil },
                    set: { if !$0 { itemPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = itemPendingDelete {
                    Button("Delete Permanently", role: .destructive) {
                        itemPendingDelete = nil
                        viewModel.deleteAlert(target)
                    }
                }
                Button("Cancel", role: .cancel) {
                    itemPendingDelete = nil
                }
            } message: {
                Text("This device only: permanently removes this notification from this iPhone. People, Notes, and your paired Mac are not affected.")
            }
        }
    }

    private var inboxHeaderControls: some View {
        VStack(spacing: 0) {
            scopePicker
            if !viewModel.availableAppsInInbox.isEmpty {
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

    private func undoHideBanner(_ lastHide: IOSHideAction) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.slash")
                .foregroundStyle(.secondary)
            Text(lastHide.bannerText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Undo") {
                viewModel.undoLastHide()
            }
            .font(.caption.weight(.semibold))
            Button {
                viewModel.lastHideAction = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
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
        .padding(.bottom, 6)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(
                    title: "All",
                    count: viewModel.coreAppCounts.values.reduce(0, +),
                    color: NotifdexTheme.prussian,
                    isSelected: viewModel.selectedAppFilter == nil
                ) {
                    viewModel.selectedAppFilter = nil
                }

                ForEach(viewModel.availableAppsInInbox, id: \.self) { app in
                    FilterChip(
                        title: app,
                        count: viewModel.coreAppCounts[app] ?? 0,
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
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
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

    var body: some View {
        let entry = item.primary
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(NotifdexTheme.color(for: entry.app).opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: NotifdexTheme.symbol(for: entry.app))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NotifdexTheme.color(for: entry.app))
                    .frame(width: 38, height: 38)
                if !entry.isRead {
                    Circle()
                        .fill(NotifdexTheme.prussian)
                        .frame(width: 9, height: 9)
                        .offset(x: 2, y: -2)
                }
            }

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
                }

                Text(entry.title.isEmpty ? entry.app : entry.title)
                    .font(.subheadline.weight(entry.isRead ? .regular : .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if !entry.subtitle.isEmpty {
                    Text(entry.subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(entry.body.isEmpty ? "No message body exposed" : entry.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                let linkedPerson = entry.linkedPersonDisplayName
                let activeDueAt = entry.done ? nil : entry.dueAt
                if linkedPerson != nil || activeDueAt != nil {
                    HStack(spacing: 8) {
                        if let linkedPerson {
                            HStack(spacing: 3) {
                                Image(systemName: "person.fill")
                                    .accessibilityHidden(true)
                                Text(linkedPerson)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(NotifdexTheme.prussian)
                            .layoutPriority(-1)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Linked to \(linkedPerson)")
                        }
                        if let dueAt = activeDueAt {
                            Label(Date(timeIntervalSince1970: dueAt).formatted(date: .abbreviated, time: .shortened),
                                  systemImage: "calendar.badge.clock")
                                .font(.caption2)
                                .foregroundStyle(NotifdexTheme.sienna)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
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
            .onDisappear {
                followUpFeedbackTask?.cancel()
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

    private var filteredRules: [InboxFilter] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return viewModel.hideRules }
        return viewModel.hideRules.filter { rule in
            rule.match.app.localizedCaseInsensitiveContains(query)
                || rule.match.text.localizedCaseInsensitiveContains(query)
                || rule.match.field.displayLabel.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if filteredRules.isEmpty {
                    ContentUnavailableView(
                        viewModel.hideRules.isEmpty ? "No Hide Rules" : "No Matching Rules",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text(viewModel.hideRules.isEmpty
                                          ? "Hide rules created on Mac or iPhone will sync here automatically."
                                          : "Try a different app or text filter.")
                    )
                } else {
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
            .searchable(text: $searchText, prompt: "Search app or rule text")
            .navigationTitle("Hide Rules (\(viewModel.hideRules.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
