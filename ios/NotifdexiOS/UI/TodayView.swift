import NotifdexCore
import SwiftUI
import UIKit

struct TodayView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var inspectedItem: HybridInboxItem?
    @State private var completingIDs: Set<Int64> = []
    @State private var selectedIDs: Set<Int64> = []
    @State private var isSelecting = false

    private var isInSelectionMode: Bool {
        isSelecting || !selectedIDs.isEmpty
    }

    private var visibleEntries: [InboxEntry] {
        viewModel.followUps.map(\.primary)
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

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.workspaces.isEmpty && viewModel.followUps.isEmpty {
                    ContentUnavailableView(
                        "No Open Follow-ups",
                        systemImage: "checkmark.circle",
                        description: Text("Open any alert in Inbox and schedule a follow-up to track it here.")
                    )
                } else {
                    List {
                        if !viewModel.workspaces.isEmpty {
                            workspaceFilterBar
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        }

                        if viewModel.followUps.isEmpty {
                            emptyFollowUpsState
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 36)
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                        } else {
                            ForEach(viewModel.followUps) { item in
                                let entry = item.primary
                                let isCompleting = completingIDs.contains(item.id)
                                let isSelected = selectedIDs.contains(item.id)
                                HStack(alignment: .top, spacing: 12) {
                                    if isInSelectionMode {
                                        Button {
                                            toggleSelection(item.id)
                                        } label: {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundStyle(isSelected ? NotifdexTheme.prussian : .secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(isSelected ? "Deselect follow-up" : "Select follow-up")
                                    } else {
                                        Button {
                                            completeWithAnimation(entry)
                                        } label: {
                                            Image(systemName: isCompleting ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .contentTransition(.symbolEffect(.replace))
                                                .foregroundStyle(isCompleting ? NotifdexTheme.celadon : NotifdexTheme.prussian)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Complete follow-up")
                                    }

                                    Button {
                                        if isInSelectionMode {
                                            toggleSelection(item.id)
                                        } else {
                                            inspectedItem = item
                                        }
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 6) {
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
                                                            .font(.system(size: 9.5))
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
                                                Spacer(minLength: 4)
                                                if let dueAt = entry.dueAt {
                                                    Text(Date(timeIntervalSince1970: dueAt).formatted(date: .abbreviated, time: .shortened))
                                                        .font(.caption2.weight(.medium))
                                                        .foregroundStyle(dueAt < Date().timeIntervalSince1970 ? NotifdexTheme.vermilion : NotifdexTheme.sienna)
                                                        .lineLimit(1)
                                                        .fixedSize(horizontal: true, vertical: false)
                                                }
                                            }

                                            Text(entry.title.isEmpty ? entry.app : entry.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(isCompleting ? .secondary : .primary)
                                                .strikethrough(isCompleting)
                                            Text(entry.body.isEmpty ? "No message body exposed" : entry.body)
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.vertical, 4)
                                .opacity(isCompleting ? 0.55 : 1.0)
                                .listRowBackground(isSelected ? NotifdexTheme.prussian.opacity(0.10) : Color.clear)
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        completeWithAnimation(entry)
                                    } label: {
                                        Label("Done", systemImage: "checkmark.circle")
                                    }
                                    .tint(NotifdexTheme.celadon)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(.snappy(duration: 0.25)) {
                                            viewModel.snoozeFollowUps([entry], preset: .tomorrow)
                                        }
                                    } label: {
                                        Label("Tomorrow", systemImage: "clock.arrow.circlepath")
                                    }
                                    .tint(NotifdexTheme.sienna)
                                }
                                .contextMenu {
                                    Button {
                                        toggleSelection(item.id)
                                    } label: {
                                        Label(isSelected ? "Deselect" : "Select",
                                              systemImage: isSelected ? "checkmark.circle.fill" : "checkmark.circle")
                                    }
                                    if viewModel.canOpenAlertApp(entry.app) {
                                        Button {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            viewModel.openAlertApp(entry.app)
                                        } label: {
                                            Label("Open in \(entry.app)", systemImage: "arrow.up.forward.app")
                                        }
                                    }
                                    Divider()
                                    Button {
                                        completeWithAnimation(entry)
                                    } label: {
                                        Label("Mark Done", systemImage: "checkmark.circle")
                                    }
                                    Menu {
                                        ForEach(FollowUpSnoozePreset.allCases) { preset in
                                            Button(preset.title) {
                                                viewModel.snoozeFollowUps([entry], preset: preset)
                                            }
                                        }
                                    } label: {
                                        Label("Snooze", systemImage: "clock.arrow.circlepath")
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { viewModel.reload() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !selectedIDs.isEmpty {
                    todayBulkActionBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: selectedIDs.isEmpty)
            .onChange(of: viewModel.followUps.map(\.id)) { _, newIDs in
                let pruned = InboxSelectionState.pruningUnavailable(selection: selectedIDs, visibleIDs: Set(newIDs))
                if pruned != selectedIDs {
                    selectedIDs = pruned
                    if pruned.isEmpty { isSelecting = false }
                }
            }
            .navigationTitle(isInSelectionMode ? "\(selectedIDs.count) selected" : "Today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isInSelectionMode {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") {
                            clearSelection()
                        }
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
                } else if !viewModel.followUps.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Select") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.snappy(duration: 0.18)) {
                                isSelecting = true
                            }
                        }
                    }
                }
            }
            .sheet(item: $inspectedItem) { item in
                HybridNotificationDetailSheet(item: item, viewModel: viewModel)
            }
        }
    }

    private var todayBulkActionBar: some View {
        let summary = bulkSummary
        return HStack(spacing: 12) {
            Button {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                viewModel.completeFollowUps(selectedEntries)
                clearSelection()
            } label: {
                Label(summary.markDoneTitle, systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.celadon)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .disabled(!summary.canMarkDone)

            Divider()
                .frame(height: 20)

            Menu {
                ForEach(FollowUpSnoozePreset.allCases) { preset in
                    Button(preset.title) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        viewModel.snoozeFollowUps(selectedEntries, preset: preset)
                        clearSelection()
                    }
                }
            } label: {
                Label("Snooze", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NotifdexTheme.sienna)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .disabled(!summary.canSnooze)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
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

    private var workspaceFilterBar: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    FilterChip(
                        title: "All Workspaces",
                        count: viewModel.allFollowUpsCount,
                        color: NotifdexTheme.prussian,
                        isSelected: viewModel.selectedTodayWorkspaceID == nil
                    ) {
                        viewModel.selectedTodayWorkspaceID = nil
                    }

                    ForEach(Array(viewModel.workspaces.enumerated()), id: \.element.id) { index, workspace in
                        let palette = PeopleMapView.workspacePalette
                        FilterChip(
                            title: workspace.name,
                            count: viewModel.todayFollowUpCount(for: workspace.id),
                            color: palette[index % palette.count],
                            isSelected: viewModel.selectedTodayWorkspaceID == workspace.id
                        ) {
                            if viewModel.selectedTodayWorkspaceID == workspace.id {
                                viewModel.selectedTodayWorkspaceID = nil
                            } else {
                                viewModel.selectedTodayWorkspaceID = workspace.id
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

    @ViewBuilder
    private var emptyFollowUpsState: some View {
        if let workspace = viewModel.selectedTodayWorkspace {
            ContentUnavailableView {
                Label("No Follow-ups in \(workspace.name)", systemImage: "checkmark.circle")
            } description: {
                Text("No open follow-ups are linked to people in \(workspace.name).")
            } actions: {
                Button("Show All Workspaces") {
                    viewModel.selectedTodayWorkspaceID = nil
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

    private func completeWithAnimation(_ entry: InboxEntry) {
        guard !completingIDs.contains(entry.id) else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.spring(response: 0.25, dampingFraction: 0.75)) {
            completingIDs.insert(entry.id)
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 240_000_000)
            withAnimation(.snappy(duration: 0.25)) {
                viewModel.completeFollowUp(entry)
                completingIDs.remove(entry.id)
            }
        }
    }
}
