import NotifdexCore
import SwiftUI
import UIKit

struct IOSAppleContactsSyncSheet: View {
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

    @ObservedObject var viewModel: AppViewModel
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

    private var filteredNewContacts: [AppleContactRecord] {
        guard let plan else { return [] }
        let needle = newContactSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return plan.newContacts }
        return plan.newContacts.filter { contact in
            contact.resolvedDisplayName.lowercased().contains(needle)
                || contact.phoneNumbers.contains(where: { $0.lowercased().contains(needle) })
                || contact.emailAddresses.contains(where: { $0.lowercased().contains(needle) })
        }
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
                        await viewModel.disconnectAppleContacts(removeUntouched: false)
                        dismiss()
                    }
                }
                Button("Stop syncing & remove untouched contacts", role: .destructive) {
                    Task {
                        await viewModel.disconnectAppleContacts(removeUntouched: true)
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

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if let plan {
                if !plan.autoLinked.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $showAutoLinkedDetails) {
                            ForEach(plan.autoLinked) { item in
                                Toggle(isOn: Binding(
                                    get: { includedAutoLinkIDs.contains(item.id) },
                                    set: { on in
                                        if on { includedAutoLinkIDs.insert(item.id) }
                                        else { includedAutoLinkIDs.remove(item.id) }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(item.contact.resolvedDisplayName) → \(item.existingPerson.name)")
                                            .font(.subheadline.weight(.medium))
                                        Text(item.reason.label)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } label: {
                            Label("Matched automatically (\(plan.autoLinked.count))", systemImage: "checkmark.seal.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    } footer: {
                        Text("Matched by existing link, phone number, or email. Never overwrites your notes or custom name.")
                    }
                }

                if !plan.nameMatches.isEmpty {
                    Section {
                        if plan.nameMatches.count > 1,
                           plan.nameMatches.contains(where: { $0.candidatePeople.count == 1 }) {
                            HStack {
                                Button("Merge all") {
                                    for item in plan.nameMatches where item.candidatePeople.count == 1 {
                                        if let first = item.candidatePeople.first {
                                            nameMatchDecisions[item.id] = .merge(intoPersonID: first.id)
                                        }
                                    }
                                }
                                .font(.caption.weight(.medium))
                                Spacer()
                                Button("Keep all separate") {
                                    for item in plan.nameMatches {
                                        nameMatchDecisions[item.id] = .keepSeparate
                                    }
                                }
                                .font(.caption.weight(.medium))
                            }
                        }

                        ForEach(plan.nameMatches) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.contact.resolvedDisplayName)
                                    .font(.subheadline.weight(.semibold))
                                if let detail = item.contact.phoneNumbers.first ?? item.contact.emailAddresses.first {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if item.candidatePeople.count == 1, let candidate = item.candidatePeople.first {
                                    let mergeDecision = AppleContactMergeDecision.merge(intoPersonID: candidate.id)
                                    let current = nameMatchDecisions[item.id] ?? .keepSeparate
                                    HStack(spacing: 6) {
                                        iosDecisionPill("Merge", selected: current == mergeDecision) {
                                            nameMatchDecisions[item.id] = mergeDecision
                                        }
                                        iosDecisionPill("Keep separate", selected: current == .keepSeparate) {
                                            nameMatchDecisions[item.id] = .keepSeparate
                                        }
                                        iosDecisionPill("Skip", selected: current == .skip) {
                                            nameMatchDecisions[item.id] = .skip
                                        }
                                    }
                                } else {
                                    Picker("Decision", selection: Binding(
                                        get: { nameMatchDecisions[item.id] ?? .keepSeparate },
                                        set: { nameMatchDecisions[item.id] = $0 }
                                    )) {
                                        Text("Keep separate").tag(AppleContactMergeDecision.keepSeparate)
                                        ForEach(item.candidatePeople) { candidate in
                                            Text("Merge into \(candidate.name)")
                                                .tag(AppleContactMergeDecision.merge(intoPersonID: candidate.id))
                                        }
                                        Text("Skip").tag(AppleContactMergeDecision.skip)
                                    }
                                    .pickerStyle(.menu)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    } header: {
                        Text("Possible matches by name (\(plan.nameMatches.count))")
                    } footer: {
                        Text("Notifdex never merges solely by display name. Tap Merge, Keep separate, or Skip for each match.")
                    }
                }

                Section {
                    if !plan.newContacts.isEmpty {
                        TextField("Filter new contacts…", text: $newContactSearch)
                        HStack {
                            Button("Select all") {
                                includedNewContactIDs = Set(plan.newContacts.map(\.id))
                            }
                            .font(.caption)
                            Spacer()
                            Button("Clear") {
                                includedNewContactIDs = []
                            }
                            .font(.caption)
                        }
                        ForEach(filteredNewContacts.prefix(200)) { contact in
                            Toggle(isOn: Binding(
                                get: { includedNewContactIDs.contains(contact.id) },
                                set: { on in
                                    if on { includedNewContactIDs.insert(contact.id) }
                                    else { includedNewContactIDs.remove(contact.id) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(contact.resolvedDisplayName)
                                        .font(.subheadline)
                                    if let detail = contact.phoneNumbers.first ?? contact.emailAddresses.first {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } else {
                        Text(scopeKind == .matchedAndSenders
                             ? "No additional Apple Contacts match your frequent notification senders. Switch to All or Lists to import more."
                             : "No new contacts in this scope.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("New contacts (\(includedNewContactIDs.count) of \(plan.newContacts.count))")
                }
            }

            if viewModel.appleContactsSyncStatus.isConnected {
                Section {
                    Button("Disconnect Apple Contacts…", role: .destructive) {
                        showingDisconnectDialog = true
                    }
                }
            }
        }
    }

    private func iosDecisionPill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? NotifdexTheme.prussian : Color(.secondarySystemFill)))
                .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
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
        let existingPeople = viewModel.people
        let identitiesByPerson = viewModel.identitiesByPerson
        let frequentSenders = viewModel.frequentUnlinkedSenders

        recomputeTask?.cancel()
        recomputeTask = Task {
            let existingLinks = await viewModel.appleContactLinks()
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
            await viewModel.applyAppleContactsSync(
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

struct IOSMergePersonSheet: View {
    let sourcePerson: PersonRecord
    @ObservedObject var viewModel: AppViewModel
    var onMerged: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTargetID: String = ""

    var body: some View {
        let candidates = viewModel.people.filter { $0.id != sourcePerson.id }
        NavigationStack {
            Form {
                Section {
                    Text("All notes, linked alerts, match rules, workspaces, and handles from \(sourcePerson.name) will be combined into the selected person. Nothing is lost.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section("Merge into") {
                    if candidates.isEmpty {
                        Text("No other people available.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(candidates) { person in
                            Button {
                                selectedTargetID = person.id
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(person.name)
                                            .foregroundStyle(.primary)
                                        if person.isAppleContact {
                                            Text("Apple Contacts")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if selectedTargetID == person.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(NotifdexTheme.prussian)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Merge \(sourcePerson.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge") {
                        guard !selectedTargetID.isEmpty else { return }
                        let targetID = selectedTargetID
                        let sourceID = sourcePerson.id
                        Task {
                            await viewModel.mergePerson(sourceID: sourceID, intoTargetID: targetID)
                            onMerged(targetID)
                            dismiss()
                        }
                    }
                    .disabled(selectedTargetID.isEmpty)
                }
            }
        }
    }
}
