import NotifdexArchive
import NotifdexConnectors
import NotifdexCore
import SwiftUI
import UIKit

typealias HybridNotificationDetailSheet = AlertDetailSheet

struct AlertDetailSheet: View {
    let item: HybridInboxItem
    let dependencies: AppDependencies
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
    @State private var showingCreateHideRuleSheet = false
    @State private var showingHideRulesSheet = false
    @State private var calendarLinks: [CalendarEventLink] = []
    @State private var linkedConversation: ArchiveConversation? = nil
    @State private var linkedPersonNotes: String? = nil

    init(item: HybridInboxItem, dependencies: AppDependencies) {
        self.item = item
        self.dependencies = dependencies
        let initialDate: Date
        if let dueAt = item.primary.dueAt, !item.primary.done {
            initialDate = Date(timeIntervalSince1970: dueAt)
        } else {
            initialDate = Calendar.current.date(byAdding: .hour, value: 4, to: Date()) ?? Date()
        }
        _followUpDate = State(initialValue: initialDate)
    }

    private var store: InboxStore {
        dependencies.inboxStore
    }

    private var entry: InboxEntry {
        store.latestEntry(for: item)
    }

    private var isHiddenScope: Bool {
        store.filter == .hidden
    }

    private var hasActiveFollowUp: Bool {
        entry.dueAt != nil && !entry.done
    }

    private var linkedPersonHandles: [ContactChannelHandle] {
        guard let personID = entry.personID else { return [] }
        let identities = dependencies.peopleStore.identitiesByPerson[personID] ?? []
        return identities.map { ContactChannelHandle(platform: $0.platform, identifier: $0.identifier) }
    }

    private var replyDraftContext: ReplyDraftContext {
        ReplyDraftContext(
            appID: entry.app,
            conversationSubject: linkedConversation?.subject ?? (entry.subtitle.isEmpty ? entry.title : entry.subtitle),
            notificationTitle: entry.title.isEmpty ? nil : entry.title,
            notificationBody: entry.body.isEmpty ? (entry.subtitle.isEmpty ? nil : entry.subtitle) : entry.body,
            senderDisplayName: entry.personName.isEmpty ? (entry.title.isEmpty ? nil : entry.title) : entry.personName,
            personNotes: linkedPersonNotes
        )
    }

    var body: some View {
        NavigationStack {
            List {
                notificationSection
                AlertDetailThreadSection(
                    observationID: entry.id,
                    archiveRepository: dependencies.archiveRepository,
                    initiallyExpanded: false,
                    onOpenInApp: dependencies.canOpenAlertApp(entry.app)
                        ? {
                            dependencies.openAlertApp(entry.app) { message in
                                showOpenAppFailure(message)
                            }
                        }
                        : nil
                )
                ReplyComposerSection(
                    observationID: entry.id,
                    appID: entry.app,
                    conversation: linkedConversation,
                    personID: entry.personID,
                    personHandles: linkedPersonHandles,
                    draftContext: replyDraftContext,
                    replyCoordinator: dependencies.replyCoordinator,
                    onToast: { dependencies.showToast($0) }
                )
                followUpSection
                calendarSection
                AlertDetailWorkflowSection(
                    entry: entry,
                    isHiddenScope: isHiddenScope,
                    store: store,
                    onDismiss: { dismiss() },
                    onCreateHideRule: { showingCreateHideRuleSheet = true },
                    onManageHideRules: { showingHideRulesSheet = true }
                )
                AlertDetailPersonSection(
                    entry: entry,
                    inboxRepository: dependencies.inboxRepository,
                    peopleStore: dependencies.peopleStore,
                    onToast: { dependencies.showToast($0) },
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
            .navigationTitle(self.entry.app)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingNewPerson) {
                NewPersonSheetView(
                    store: dependencies.peopleStore,
                    linkingEntry: entry,
                    initialWorkspaceIDs: []
                )
            }
            .sheet(isPresented: $showingLinkExisting) {
                LinkExistingPersonSheet(
                    entry: entry,
                    inboxRepository: dependencies.inboxRepository,
                    peopleStore: dependencies.peopleStore,
                    onToast: { dependencies.showToast($0) }
                )
            }
            .sheet(isPresented: $showingScheduleEventSheet) {
                CalendarEventQuickCreateSheet(
                    store: dependencies.todayStore,
                    initialDraft: CalendarEventDraft.suggested(
                        from: entry,
                        defaultCalendarID: dependencies.todayStore.defaultWritableCalendarID()
                    ),
                    linkedAlert: entry
                ) { created, alsoFollowUp in
                    Task {
                        await dependencies.todayStore.linkCalendarEvent(
                            created,
                            to: entry.id,
                            alsoScheduleFollowUp: alsoFollowUp
                        )
                        calendarLinks = await dependencies.todayStore.calendarLinks(forObservationID: entry.id)
                    }
                }
            }
            .sheet(isPresented: $showingLinkEventSheet) {
                CalendarAlertLinkSheet(
                    store: dependencies.todayStore,
                    alert: entry
                ) { selected in
                    Task {
                        await dependencies.todayStore.linkCalendarEvent(selected, to: entry.id)
                        calendarLinks = await dependencies.todayStore.calendarLinks(forObservationID: entry.id)
                    }
                }
            }
            .sheet(isPresented: $showingLinkedWorkspaces) {
                if let personID = entry.personID {
                    PersonWorkspacesSheetView(
                        personID: personID,
                        personName: entry.personName,
                        store: dependencies.peopleStore
                    )
                }
            }
            .sheet(isPresented: $showingCreateHideRuleSheet) {
                CustomHideRuleEditorSheet(store: store, existingRule: nil, prefilledFrom: [entry])
            }
            .sheet(isPresented: $showingHideRulesSheet) {
                HideRulesSheet(store: store)
            }
            .confirmationDialog(
                "Delete alert permanently?",
                isPresented: $confirmingDeleteAlert,
                titleVisibility: .visible
            ) {
                Button("Delete Permanently", role: .destructive) {
                    store.deleteAlert(item)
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
                store.markOpened(item.primary)
                calendarLinks = await dependencies.todayStore.calendarLinks(forObservationID: item.primary.id)
                if dependencies.peopleStore.people.isEmpty && dependencies.peopleStore.needsReload {
                    await dependencies.peopleStore.loadDirectory()
                }
                if let thread = try? await dependencies.archiveRepository.threadForObservation(item.primary.id, maxMessages: 1) {
                    linkedConversation = thread.conversation
                }
                for await _ in dependencies.archiveRepository.changeBus.events(matching: .archive) {
                    if Task.isCancelled { break }
                    if let thread = try? await dependencies.archiveRepository.threadForObservation(item.primary.id, maxMessages: 1) {
                        linkedConversation = thread.conversation
                    }
                }
            }
            .task(id: entry.personID) {
                guard let personID = entry.personID, !personID.isEmpty else {
                    linkedPersonNotes = nil
                    return
                }
                let summary = try? await dependencies.peopleRepository.fetchPersonNotesSummary(personID: personID)
                if !Task.isCancelled {
                    linkedPersonNotes = summary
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
            if dependencies.canOpenAlertApp(entry.app) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    dependencies.openAlertApp(entry.app) { message in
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
                store.scheduleFollowUp(entry, dueDate: followUpDate)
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
                        store.completeFollowUp(entry)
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
            ForEach(calendarLinks) { link in
                let startDate = Date(timeIntervalSince1970: link.occurrenceStartAt)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(link.eventTitle)
                            .font(.subheadline.weight(.medium))
                        Text("\(startDate, style: .date) · \(startDate, style: .time) · \(link.calendarTitle)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        let key = CalendarEventLinkKey(
                            externalEventUID: link.externalEventUID,
                            occurrenceStartAt: link.occurrenceStartAt
                        )
                        Task {
                            await dependencies.todayStore.unlinkCalendarEvent(key, from: self.entry.id)
                            calendarLinks = await dependencies.todayStore.calendarLinks(forObservationID: self.entry.id)
                        }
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
