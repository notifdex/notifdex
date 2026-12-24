import NotifdexCore
import SwiftUI
import UIKit

struct AppleContactsSyncSheetView: View {
    enum ScopeKind: String, CaseIterable, Identifiable {
        case matchedAndSenders = "Matched"
        case groups = "Lists"
        case all = "All"

        var id: String { rawValue }

        var explanation: String {
            switch self {
            case .matchedAndSenders:
                "Only contacts matching existing Notifdex people or frequent unlinked notification senders."
            case .groups:
                "Only contacts inside the Apple Contacts Lists you select."
            case .all:
                "Every contact in your Apple Contacts address book."
            }
        }
    }

    let store: PeopleStore
    @Environment(\.dismiss) private var dismiss

    @State private var authState: IOSContactsAuthorizationState = IOSAppleContactsService.authorizationStatus()
    @State private var loading = false
    @State private var applying = false
    @State private var errorMessage: String?

    @State private var snapshot = IOSContactsSnapshot(contacts: [], groups: [])
    @State private var scopeKind: ScopeKind = .matchedAndSenders
    @State private var selectedGroupIDs: Set<String> = []
    @State private var newContactSearch = ""

    @State private var plan: AppleContactsSyncPlan?
    @State private var includedAutoLinkIDs: Set<String> = []
    @State private var nameMatchDecisions: [String: AppleContactMergeDecision] = [:]
    @State private var includedNewContactIDs: Set<String> = []
    @State private var showAutoLinkedDetails = false
    @State private var showingDisconnectDialog = false
    @State private var recomputeTask: Task<Void, Never>?

    private var totalSelectedToApply: Int {
        guard let plan else { return 0 }
        let autoCount = plan.autoLinked.filter { includedAutoLinkIDs.contains($0.id) }.count
        let nameCount = plan.nameMatches.filter { (nameMatchDecisions[$0.id] ?? .skip) != .skip }.count
        let newCount = plan.newContacts.filter { includedNewContactIDs.contains($0.id) }.count
        return autoCount + nameCount + newCount
    }

    var body: some View {
        NavigationStack {
            Group {
                if !authState.canReadContacts {
                    permissionView
                } else if loading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Reading Apple Contacts…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    plannerList
                }
            }
            .navigationTitle("Apple Contacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if authState.canReadContacts {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(applying ? "Syncing…" : "Sync (\(totalSelectedToApply))") {
                            applySync()
                        }
                        .disabled(applying || totalSelectedToApply == 0)
                    }
                }
            }
            .confirmationDialog(
                "Disconnect Apple Contacts?",
                isPresented: $showingDisconnectDialog,
                titleVisibility: .visible
            ) {
                Button("Stop syncing, keep imported people") {
                    Task {
                        _ = await store.disconnectAppleContacts(removeUntouched: false)
                        dismiss()
                    }
                }
                Button("Stop syncing & remove untouched contacts", role: .destructive) {
                    Task {
                        _ = await store.disconnectAppleContacts(removeUntouched: true)
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Untouched contacts are synced contacts with no notes, no linked alerts, and no workspaces.")
            }
            .onAppear {
                authState = IOSAppleContactsService.authorizationStatus()
                if authState.canReadContacts {
                    if authState == .limited {
                        scopeKind = .all
                    }
                    loadSnapshotAndPlan()
                }
            }
            .onDisappear {
                recomputeTask?.cancel()
            }
        }
    }

    private var permissionView: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(size: 44))
                .foregroundStyle(NotifdexTheme.prussian)
            Text("Sync Apple Contacts")
                .font(.title3.weight(.semibold))
            Text("Choose specific contacts with iOS Limited Access or allow full access and filter inside Notifdex. Notes, workspaces, and manual handles are never overwritten.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            if authState == .denied || authState == .restricted {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Allow Contacts Access") {
                    requestAccess()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var plannerList: some View {
        List {
            scopeSection

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if let plan {
                if !plan.autoLinked.isEmpty {
                    AppleContactsAutoLinkedSection(
                        items: plan.autoLinked,
                        includedIDs: $includedAutoLinkIDs,
                        showDetails: $showAutoLinkedDetails
                    )
                }

                if !plan.nameMatches.isEmpty {
                    AppleContactsNameMatchesSection(
                        items: plan.nameMatches,
                        decisions: $nameMatchDecisions
                    )
                }

                AppleContactsNewContactsSection(
                    newContacts: plan.newContacts,
                    isMatchedAndSendersScope: scopeKind == .matchedAndSenders,
                    searchText: $newContactSearch,
                    includedIDs: $includedNewContactIDs
                )
            }

            if store.appleContactsSyncStatus.isConnected {
                Section {
                    Button("Disconnect Apple Contacts…", role: .destructive) {
                        showingDisconnectDialog = true
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var scopeSection: some View {
        if authState == .limited {
            Section {
                Label("Limited Access active — showing the contacts you shared with Notifdex.", systemImage: "checkmark.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Section("1. Scope") {
                Picker("Scope", selection: $scopeKind) {
                    ForEach(ScopeKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: scopeKind) { _, _ in
                    recomputePlan()
                }
                Text(scopeKind.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if scopeKind == .groups {
                    if snapshot.groups.isEmpty {
                        Text("No Contacts Lists found.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(snapshot.groups) { group in
                            let isSelected = selectedGroupIDs.contains(group.id)
                            Button {
                                if isSelected { selectedGroupIDs.remove(group.id) }
                                else { selectedGroupIDs.insert(group.id) }
                                recomputePlan()
                            } label: {
                                HStack {
                                    Text(group.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(group.memberContactIDs.count)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(NotifdexTheme.prussian)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func requestAccess() {
        loading = true
        errorMessage = nil
        Task {
            let next = await IOSAppleContactsService.requestAccess()
            await MainActor.run {
                authState = next
                loading = false
                if next.canReadContacts {
                    if next == .limited { scopeKind = .all }
                    loadSnapshotAndPlan()
                } else {
                    errorMessage = "Contacts access was denied. You can enable it anytime in iOS Settings."
                }
            }
        }
    }

    private func loadSnapshotAndPlan() {
        loading = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let fetched = try IOSAppleContactsService.fetchSnapshot()
                await MainActor.run {
                    snapshot = fetched
                    loading = false
                    if selectedGroupIDs.isEmpty, let first = fetched.groups.first {
                        selectedGroupIDs = [first.id]
                    }
                    recomputePlan()
                }
            } catch {
                await MainActor.run {
                    loading = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func recomputePlan() {
        let scope: AppleContactsSyncScope
        if authState == .limited {
            scope = .all
        } else {
            switch scopeKind {
            case .matchedAndSenders: scope = .matchedAndSenders
            case .groups: scope = .groups(selectedGroupIDs)
            case .all: scope = .all
            }
        }

        let contacts = snapshot.contacts
        let existingPeople = store.people
        let identitiesByPerson = store.identitiesByPerson
        let frequentSenders = store.frequentUnlinkedSenders

        recomputeTask?.cancel()
        recomputeTask = Task {
            let existingLinks = await store.fetchAppleContactLinks()
            guard !Task.isCancelled else { return }
            let computed = AppleContactsSyncPlanner.plan(
                contacts: contacts,
                existingPeople: existingPeople,
                identitiesByPerson: identitiesByPerson,
                existingLinks: existingLinks,
                frequentSenders: frequentSenders,
                scope: scope
            )
            plan = computed
            includedAutoLinkIDs = Set(computed.autoLinked.map(\.id))
            includedNewContactIDs = Set(computed.newContacts.map(\.id))
            var decisions: [String: AppleContactMergeDecision] = [:]
            for item in computed.nameMatches {
                decisions[item.id] = nameMatchDecisions[item.id] ?? .keepSeparate
            }
            nameMatchDecisions = decisions
        }
    }

    private func applySync() {
        guard let plan else { return }
        applying = true
        let autoLinkIDs = includedAutoLinkIDs
        let decisions = nameMatchDecisions
        let newContactIDs = includedNewContactIDs
        Task {
            _ = await store.applyAppleContactsSync(
                plan: plan,
                includedAutoLinkIDs: autoLinkIDs,
                nameMatchDecisions: decisions,
                includedNewContactIDs: newContactIDs
            )
            applying = false
            dismiss()
        }
    }
}
