import NotifdexArchive
import NotifdexCore
import SwiftUI
import UIKit

/// Decoupled alert-action bridge so `PersonProfileView` can inspect or triage linked alerts
/// without depending directly on `InboxStore` or `AppDependencies`.
public struct PersonProfileAlertActions {
    public let canOpenAlertApp: @MainActor (String) -> Bool
    public let openAlertApp: @MainActor (String) -> Void
    public let toggleRead: @MainActor (InboxEntry) -> Void
    public let toggleFlag: @MainActor (InboxEntry) -> Void
    public let toggleSaved: @MainActor (InboxEntry) -> Void
    public let makeAlertDetailSheet: (@MainActor (HybridInboxItem) -> AnyView)?

    public init(
        canOpenAlertApp: @escaping @MainActor (String) -> Bool = { _ in false },
        openAlertApp: @escaping @MainActor (String) -> Void = { _ in },
        toggleRead: @escaping @MainActor (InboxEntry) -> Void = { _ in },
        toggleFlag: @escaping @MainActor (InboxEntry) -> Void = { _ in },
        toggleSaved: @escaping @MainActor (InboxEntry) -> Void = { _ in },
        makeAlertDetailSheet: (@MainActor (HybridInboxItem) -> AnyView)? = nil
    ) {
        self.canOpenAlertApp = canOpenAlertApp
        self.openAlertApp = openAlertApp
        self.toggleRead = toggleRead
        self.toggleFlag = toggleFlag
        self.toggleSaved = toggleSaved
        self.makeAlertDetailSheet = makeAlertDetailSheet
    }
}

struct PersonProfileView: View {
    let person: PersonRecord
    let store: PeopleStore
    let alertActions: PersonProfileAlertActions
    let archiveRepository: ArchiveRepository?
    let replyCoordinator: ArchiveReplyCoordinator?
    let onToast: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var showingAddNote = false
    @State private var showingWorkspacesSheet = false
    @State private var showingAddHandleSheet = false
    @State private var showingRenameAlert = false
    @State private var renameDraft = ""
    @State private var showingCustomCategoryAlert = false
    @State private var customCategoryDraft = ""
    @State private var inspectedAlert: HybridInboxItem?
    @State private var confirmingDeletePerson = false
    @State private var showingRelationshipSettings = false
    @State private var showingMergeSheet = false
    @State private var dismissedMergeSuggestion = false

    @State private var workspaces: [WorkspaceRecord]
    @State private var identities: [PersonIdentity]
    @State private var matchRules: [PersonMatchRule] = []
    @State private var notes: [PersonNote] = []
    @State private var alerts: [HybridInboxItem] = []
    @State private var relationshipProfile: RelationshipProfile?
    @State private var hasLoadedProfile = false
    @State private var loadErrorMessage: String?

    init(
        person: PersonRecord,
        store: PeopleStore,
        alertActions: PersonProfileAlertActions,
        archiveRepository: ArchiveRepository? = nil,
        replyCoordinator: ArchiveReplyCoordinator? = nil,
        onToast: ((String) -> Void)? = nil
    ) {
        self.person = person
        self.store = store
        self.alertActions = alertActions
        self.archiveRepository = archiveRepository
        self.replyCoordinator = replyCoordinator
        self.onToast = onToast
        let memberIDs = store.workspaceIDsByPerson[person.id] ?? []
        _workspaces = State(initialValue: store.workspaces.filter { memberIDs.contains($0.id) })
        _identities = State(initialValue: store.identitiesByPerson[person.id] ?? [])
        if let summary = store.directorySummariesByPerson[person.id] {
            _relationshipProfile = State(initialValue: RelationshipProfile(
                personID: person.id,
                pinned: summary.pinned,
                manualRing: summary.manualRing,
                category: summary.category,
                excludedFromNetwork: summary.excludedFromNetwork
            ))
        } else {
            _relationshipProfile = State(initialValue: nil)
        }
    }

    private var livePerson: PersonRecord {
        store.people.first(where: { $0.id == person.id }) ?? person
    }

    private var relationshipNode: RelationshipNode? {
        store.relationshipNode(for: person.id)
    }

    private var channelGroups: [PersonChannelGroup] {
        PersonChannels.groups(identities: identities, matchRules: matchRules)
    }

    var body: some View {
        List {
            profileHeroSection
            PersonQuickActionsBar(
                channelGroups: channelGroups,
                onToast: onToast
            )
            if let loadErrorMessage {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(loadErrorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button("Retry") {
                            Task { await loadProfile() }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
            }
            PersonChannelsSection(
                personID: livePerson.id,
                channelGroups: channelGroups,
                store: store,
                onAddHandle: { showingAddHandleSheet = true }
            )
            PersonProfileLinkedAlertsSection(
                alerts: alerts,
                isLoading: !hasLoadedProfile,
                alertActions: alertActions,
                onInspect: { inspectedAlert = $0 }
            )
            if let archiveRepository {
                PersonArchiveTimelineSection(
                    handles: ArchiveRepository.normalizedArchiveHandles(from: channelGroups),
                    archiveRepository: archiveRepository,
                    initiallyExpanded: false,
                    hideWhenEmpty: true
                )
            }
            PersonNotesSection(
                personID: livePerson.id,
                notes: notes,
                onAddNote: { showingAddNote = true },
                onDeleteNote: { noteID in
                    Task { await store.deletePersonNote(noteID, personID: livePerson.id) }
                }
            )
            if let replyCoordinator {
                WritingStyleSection(
                    scopeKey: WritingStyleProfile.personScopeKey(personID: livePerson.id),
                    personDisplayName: livePerson.name,
                    replyCoordinator: replyCoordinator,
                    onToast: onToast
                )
            }
            workspacesSection
            PersonProfileRelationshipSection(
                profile: relationshipProfile ?? RelationshipProfile(personID: livePerson.id),
                node: relationshipNode,
                mapActivityWindow: store.mapActivityWindow,
                isExpanded: $showingRelationshipSettings,
                onSelectCategory: { updateRelationship(category: $0) },
                onPromptCustomCategory: {
                    customCategoryDraft = (relationshipProfile ?? RelationshipProfile(personID: livePerson.id)).category
                    showingCustomCategoryAlert = true
                },
                onSetPinned: { updateRelationship(pinned: $0) },
                onSetManualRing: { updateRelationship(manualRing: .some($0)) },
                onSetExcluded: { updateRelationship(excludedFromNetwork: $0) }
            )
            provenanceAndDangerSection
        }
        .navigationTitle(livePerson.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Rename") {
                    renameDraft = livePerson.name
                    showingRenameAlert = true
                }
            }
        }
        .alert("Rename Person", isPresented: $showingRenameAlert) {
            TextField("Display Name", text: $renameDraft)
            Button("Save") {
                let targetName = renameDraft
                Task { await store.renamePerson(livePerson.id, to: targetName) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Relationship Category", isPresented: $showingCustomCategoryAlert) {
            TextField("Category (e.g. Mentor, Neighbor)", text: $customCategoryDraft)
            Button("Save") {
                updateRelationship(category: customCategoryDraft)
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete \(livePerson.name)?",
            isPresented: $confirmingDeletePerson,
            titleVisibility: .visible
        ) {
            Button("Delete \(livePerson.name)", role: .destructive) {
                let target = livePerson
                Task {
                    await store.deletePerson(target)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(store.isSyncPaired
                 ? "Deletes \(livePerson.name), their handles, and notes attached to them across your paired iCloud devices. Captured notifications remain in Inbox (unlinked)."
                 : "Deletes \(livePerson.name), their handles, and notes attached to them on this iPhone. Captured notifications remain in Inbox (unlinked).")
        }
        .task(id: "\(person.id):\(store.profileRevision)") {
            await loadProfile()
        }
        .sheet(item: $inspectedAlert) { item in
            if let makeSheet = alertActions.makeAlertDetailSheet {
                makeSheet(item)
            }
        }
        .sheet(isPresented: $showingWorkspacesSheet) {
            PersonWorkspacesSheetView(
                personID: livePerson.id,
                personName: livePerson.name,
                store: store
            )
        }
        .sheet(isPresented: $showingMergeSheet) {
            MergePersonSheetView(sourcePerson: livePerson, store: store) { _ in
                dismiss()
            }
        }
        .sheet(isPresented: $showingAddHandleSheet) {
            AddPersonHandleSheet(
                personID: livePerson.id,
                personName: livePerson.name,
                store: store
            )
        }
        .sheet(isPresented: $showingAddNote) {
            AddPersonNoteSheet(personName: livePerson.name) { title, body in
                Task {
                    await store.addPersonNote(personID: livePerson.id, title: title, body: body)
                }
            }
        }
    }

    // MARK: - Sections

    private var profileHeroSection: some View {
        let profile = relationshipProfile ?? RelationshipProfile(personID: livePerson.id)
        let node = relationshipNode

        return Section {
            VStack(spacing: 10) {
                ContactAvatarView(
                    personID: livePerson.id,
                    initials: ContactSuggestions.initials(for: livePerson.name),
                    size: 64,
                    fillOpacity: 0.16,
                    font: .title2.weight(.semibold),
                    cache: store.avatarCache,
                    cacheRevision: store.avatarCacheRevision
                )

                VStack(spacing: 4) {
                    Text(livePerson.name)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)

                    HStack(spacing: 6) {
                        if !profile.category.isEmpty {
                            Text(profile.category)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.12)))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                        if let last = node?.lastInteractionAt
                            ?? store.directorySummariesByPerson[person.id]?.lastInteractionAt
                            ?? alerts.first?.primary.capturedAt {
                            Text("Active \(Date(timeIntervalSince1970: last).formatted(.relative(presentation: .named)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("No linked alerts yet")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        updateRelationship(pinned: !profile.pinned)
                    } label: {
                        Label(profile.pinned ? "Pinned" : "Pin", systemImage: profile.pinned ? "pin.fill" : "pin")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(profile.pinned ? NotifdexTheme.sienna : NotifdexTheme.prussian)

                    Button {
                        showingAddNote = true
                    } label: {
                        Label("Add Note", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(NotifdexTheme.prussian)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .listRowBackground(Color.clear)
    }

    private var workspacesSection: some View {
        Section("Workspaces") {
            if workspaces.isEmpty {
                Text("Not assigned to any workspace.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(workspaces) { workspace in
                            Label(workspace.name, systemImage: "square.stack.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.14)))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Button {
                showingWorkspacesSheet = true
            } label: {
                Label("Edit Workspaces…", systemImage: "square.stack.badge.plus")
            }
        }
    }

    private var provenanceAndDangerSection: some View {
        Section {
            if livePerson.isAppleContact || !livePerson.sourceOrigin.isEmpty {
                let originSuffix = livePerson.sourceOrigin.isEmpty ? "" : " · \(livePerson.sourceOrigin)"
                Label("Synced from Apple Contacts\(originSuffix)", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Button("Unlink from Apple Contacts") {
                    let personID = livePerson.id
                    Task { await store.unlinkAppleContact(for: personID) }
                }
            }

            if !dismissedMergeSuggestion,
               let candidate = AppleContactsSyncPlanner.suggestedMergeCandidate(
                   for: livePerson,
                   allPeople: store.people,
                   identitiesByPerson: store.identitiesByPerson
               ) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Matches “\(candidate.name)” from Apple Contacts")
                            .font(.subheadline.weight(.medium))
                        Text("Combine notes, alerts, and handles into one profile.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Merge") {
                        let sourceID = candidate.id
                        let targetID = livePerson.id
                        Task { await store.mergePerson(sourceID: sourceID, intoTargetID: targetID) }
                    }
                    .buttonStyle(.bordered)
                }
            }

            Button {
                showingMergeSheet = true
            } label: {
                Label("Merge with another person…", systemImage: "arrow.triangle.merge")
            }

            Button(role: .destructive) {
                confirmingDeletePerson = true
            } label: {
                Label("Delete \(livePerson.name)…", systemImage: "trash")
            }
        }
    }

    // MARK: - Helpers

    private func updateRelationship(
        pinned: Bool? = nil,
        manualRing: RelationshipRing?? = nil,
        category: String? = nil,
        excludedFromNetwork: Bool? = nil
    ) {
        let current = relationshipProfile ?? RelationshipProfile(personID: livePerson.id)
        let nextPinned = pinned ?? current.pinned
        let nextRing = manualRing ?? current.manualRing
        let nextCategory = category ?? current.category
        let nextExcluded = excludedFromNetwork ?? current.excludedFromNetwork
        relationshipProfile = RelationshipProfile(
            personID: livePerson.id,
            pinned: nextPinned,
            manualRing: nextRing,
            category: nextCategory,
            excludedFromNetwork: nextExcluded,
            updatedAt: Date().timeIntervalSince1970
        )
        Task {
            await store.setRelationshipProfile(
                for: livePerson.id,
                pinned: nextPinned,
                manualRing: nextRing,
                category: nextCategory,
                excludedFromNetwork: nextExcluded
            )
        }
    }

    private func loadProfile() async {
        do {
            let detail = try await store.fetchPersonProfile(personID: person.id)
            guard !Task.isCancelled else { return }
            workspaces = detail.workspaces
            identities = detail.identities
            matchRules = detail.matchRules
            notes = detail.notes
            alerts = detail.alerts
            relationshipProfile = detail.relationshipProfile
            hasLoadedProfile = true
            loadErrorMessage = detail.loadErrors.isEmpty
                ? nil
                : "Some profile details couldn't be loaded (\(detail.loadErrors.joined(separator: "; ")))."
        } catch {
            guard !Task.isCancelled else { return }
            hasLoadedProfile = true
            loadErrorMessage = "Couldn't load profile details: \(error.localizedDescription)"
        }
    }
}
