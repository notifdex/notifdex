import NotifdexCore
import SwiftUI
import UIKit

struct TodayView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var inspectedItem: HybridInboxItem?
    @State private var completingIDs: Set<Int64> = []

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
                                HStack(alignment: .top, spacing: 12) {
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

                                    Button {
                                        inspectedItem = item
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
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        completeWithAnimation(entry)
                                    } label: {
                                        Label("Done", systemImage: "checkmark")
                                    }
                                    .tint(NotifdexTheme.celadon)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { viewModel.reload() }
                }
            }
            .navigationTitle("Today")
            .sheet(item: $inspectedItem) { item in
                HybridNotificationDetailSheet(item: item, viewModel: viewModel)
            }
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
