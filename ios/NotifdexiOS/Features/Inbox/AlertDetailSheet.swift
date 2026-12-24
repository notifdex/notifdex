import NotifdexCore
import SwiftUI
import UIKit

typealias HybridNotificationDetailSheet = AlertDetailSheet

struct AlertDetailSheet: View {
    let item: HybridInboxItem
    @ObservedObject var viewModel: AppViewModel
    let store: InboxStore?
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

    init(item: HybridInboxItem, viewModel: AppViewModel, store: InboxStore? = nil) {
        self.item = item
        self.viewModel = viewModel
        self.store = store
        let initialDate: Date
        if let dueAt = item.primary.dueAt, !item.primary.done {
            initialDate = Date(timeIntervalSince1970: dueAt)
        } else {
            initialDate = Calendar.current.date(byAdding: .hour, value: 4, to: Date()) ?? Date()
        }
        _followUpDate = State(initialValue: initialDate)
    }

    private var entry: InboxEntry {
        store?.latestEntry(for: item) ?? viewModel.latestEntry(for: item)
    }

    private var isHiddenScope: Bool {
        (store?.filter ?? viewModel.inboxFilter) == .hidden
    }

    private var hasActiveFollowUp: Bool {
        entry.dueAt != nil && !entry.done
    }

    var body: some View {
        NavigationStack {
            List {
                notificationSection
                followUpSection
                calendarSection
                AlertDetailWorkflowSection(
                    entry: entry,
                    isHiddenScope: isHiddenScope,
                    store: store,
                    viewModel: viewModel,
                    onDismiss: { dismiss() }
                )
                AlertDetailPersonSection(
                    entry: entry,
                    viewModel: viewModel,
                    onShowLinkedWorkspaces: { showingLinkedWorkspaces = true },
                    onShowLinkExisting: { showingLinkExisting = true },
                    onShowNewPerson: { showingNewPerson = true }
                )
                provenanceSection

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
                    if let store {
                        store.deleteAlert(item)
                    } else {
                        viewModel.deleteAlert(item)
                    }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This device only: permanently removes this notification from this iPhone. People, Notes, and your paired Mac are not affected.")
            }
            .overlay(alignment: .bottom) {
                if let message = openAppFailureMessage {
                    openAppFailureToast(message)
                }
            }
            .animation(.snappy(duration: 0.28), value: openAppFailureMessage)
            .task(id: item.id) {
                if let store {
                    store.markOpened(item.primary)
                } else {
                    viewModel.markOpened(item.primary)
                }
            }
            .onDisappear {
                followUpFeedbackTask?.cancel()
                openAppFailureTask?.cancel()
            }
        }
    }

    private var notificationSection: some View {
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
    }

    private var followUpSection: some View {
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
                if let store {
                    store.scheduleFollowUp(entry, dueDate: followUpDate)
                } else {
                    viewModel.scheduleFollowUp(entry, dueDate: followUpDate)
                }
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
                        if let store {
                            store.completeFollowUp(entry)
                        } else {
                            viewModel.completeFollowUp(entry)
                        }
                    }
                } label: {
                    Label("Complete Follow-up", systemImage: "checkmark.circle")
                        .foregroundStyle(NotifdexTheme.celadon)
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: hasActiveFollowUp)
        .animation(.spring(response: 0.32, dampingFraction: 0.72), value: followUpJustScheduled)
    }

    private var calendarSection: some View {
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
    }

    private var provenanceSection: some View {
        Section("Provenance") {
            LabeledContent("Captured", value: Date(timeIntervalSince1970: entry.capturedAt).formatted(date: .abbreviated, time: .standard))
            LabeledContent("Sources", value: item.provenanceBadges.joined(separator: " · "))
            LabeledContent("Observations", value: "\(item.observationIDs.count)")
        }
    }

    private func openAppFailureToast(_ message: String) -> some View {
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
}
