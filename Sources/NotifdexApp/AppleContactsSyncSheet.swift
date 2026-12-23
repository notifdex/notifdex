#if os(macOS)
import AppKit
import NotifdexCore
import NotifdexMac
import SwiftUI

@MainActor
final class MacAppleContactsSyncSheetModel: ObservableObject {
    enum ScopeKind: String, CaseIterable, Identifiable {
        case matchedAndSenders = "Matched & Frequent"
        case groups = "By Contacts List"
        case all = "All Contacts"

        var id: String { rawValue }

        var explanation: String {
            switch self {
            case .matchedAndSenders:
                "Only contacts matching your existing Notifdex people or frequent unlinked notification senders."
            case .groups:
                "Only contacts inside the Apple Contacts Lists you select below."
            case .all:
                "Every contact in your Apple Contacts address book."
            }
        }
    }

    @Published var authState: AppleContactsAuthorizationState = MacAppleContactsAdapter.authorizationStatus()
    @Published var loading = false
    @Published var applying = false
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    @Published var snapshot = AppleContactsSnapshot(contacts: [], groups: [])
    @Published var scopeKind: ScopeKind = .matchedAndSenders
    @Published var selectedGroupIDs: Set<String> = []
    @Published var newContactSearch = ""

    @Published var plan: AppleContactsSyncPlan?
    @Published var includedAutoLinkIDs: Set<String> = []
    @Published var nameMatchDecisions: [String: AppleContactMergeDecision] = [:]
    @Published var includedNewContactIDs: Set<String> = []
    @Published var showingAutoLinkedDetails = false
    @Published var showingDisconnectConfirm = false

    private weak var workflowModel: WorkflowModel?

    init(workflowModel: WorkflowModel) {
        self.workflowModel = workflowModel
        self.authState = MacAppleContactsAdapter.authorizationStatus()
    }

    func onAppear() {
        authState = MacAppleContactsAdapter.authorizationStatus()
        if authState.canReadContacts {
            loadSnapshotAndPlan()
        }
    }

    func requestAccess() {
        loading = true
        errorMessage = nil
        Task { @MainActor in
            let next = await MacAppleContactsAdapter.requestAccess()
            self.authState = next
            self.loading = false
            if next.canReadContacts {
                self.loadSnapshotAndPlan()
            } else {
                self.errorMessage = "Contacts access is turned off. Enable Notifdex in System Settings → Privacy & Security → Contacts."
            }
        }
    }

    func openContactsPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
            NSWorkspace.shared.open(url)
        }
    }

    func loadSnapshotAndPlan() {
        loading = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let fetched = try MacAppleContactsAdapter.fetchSnapshot()
                await MainActor.run {
                    self.snapshot = fetched
                    self.loading = false
                    if self.selectedGroupIDs.isEmpty, let first = fetched.groups.first {
                        self.selectedGroupIDs = [first.id]
                    }
                    self.recomputePlan()
                }
            } catch {
                await MainActor.run {
                    self.loading = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func recomputePlan() {
        guard let workflowModel else { return }
        let scope: AppleContactsSyncScope
        switch scopeKind {
        case .matchedAndSenders:
            scope = .matchedAndSenders
        case .groups:
            scope = .groups(selectedGroupIDs)
        case .all:
            scope = .all
        }

        let existingPeople = workflowModel.people
        let identitiesByPerson = workflowModel.allIdentities
        let frequentSenders = workflowModel.frequentUnlinkedSenders
        let contacts = snapshot.contacts

        workflowModel.loadAppleContactLinks { [weak self] existingLinks in
            guard let self else { return }
            let computed = AppleContactsSyncPlanner.plan(
                contacts: contacts,
                existingPeople: existingPeople,
                identitiesByPerson: identitiesByPerson,
                existingLinks: existingLinks,
                frequentSenders: frequentSenders,
                scope: scope
            )
            self.plan = computed
            self.includedAutoLinkIDs = Set(computed.autoLinked.map(\.id))
            self.includedNewContactIDs = Set(computed.newContacts.map(\.id))
            var decisions: [String: AppleContactMergeDecision] = [:]
            for item in computed.nameMatches {
                decisions[item.id] = self.nameMatchDecisions[item.id] ?? .keepSeparate
            }
            self.nameMatchDecisions = decisions
        }
    }

    var filteredNewContacts: [AppleContactRecord] {
        guard let plan else { return [] }
        let needle = newContactSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return plan.newContacts }
        return plan.newContacts.filter { contact in
            contact.resolvedDisplayName.lowercased().contains(needle)
                || contact.phoneNumbers.contains(where: { $0.lowercased().contains(needle) })
                || contact.emailAddresses.contains(where: { $0.lowercased().contains(needle) })
        }
    }

    var totalSelectedToApply: Int {
        guard let plan else { return 0 }
        let autoCount = plan.autoLinked.filter { includedAutoLinkIDs.contains($0.id) }.count
        let nameCount = plan.nameMatches.filter { (nameMatchDecisions[$0.id] ?? .skip) != .skip }.count
        let newCount = plan.newContacts.filter { includedNewContactIDs.contains($0.id) }.count
        return autoCount + nameCount + newCount
    }

    func applySync(onComplete: @escaping () -> Void) {
        guard let plan, let workflowModel else { return }
        applying = true
        errorMessage = nil
        workflowModel.applyAppleContactsSync(
            plan: plan,
            includedAutoLinkIDs: includedAutoLinkIDs,
            nameMatchDecisions: nameMatchDecisions,
            includedNewContactIDs: includedNewContactIDs,
            originLabel: "Mac"
        ) { [weak self] result in
            guard let self else { return }
            self.applying = false
            switch result {
            case .success(let summary):
                self.statusMessage = "Synced: \(summary.createdCount) added, \(summary.updatedCount) updated, \(summary.mergedCount) merged."
                onComplete()
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func disconnect(removeUntouched: Bool, onComplete: @escaping () -> Void) {
        guard let workflowModel else { return }
        applying = true
        errorMessage = nil
        workflowModel.disconnectAppleContacts(removeUntouched: removeUntouched) { [weak self] result in
            guard let self else { return }
            self.applying = false
            switch result {
            case .success:
                onComplete()
            case .failure(let error):
                self.errorMessage = error.localizedDescription
            }
        }
    }
}

@MainActor
struct MacAppleContactsSyncSheet: View {
    @ObservedObject var workflowModel: WorkflowModel
    @ObservedObject var sheetModel: MacAppleContactsSyncSheetModel
    let tokens: ThemeTokens
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(tokens.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sync Apple Contacts")
                        .font(.title3.weight(.semibold))
                    Text("Local-first & private. Notes, workspaces, and manual handles are never overwritten.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            if !sheetModel.authState.canReadContacts {
                permissionPromptView
            } else if sheetModel.loading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Reading Apple Contacts…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(32)
            } else {
                syncPlannerBody
            }

            Divider()

            // Footer
            HStack(spacing: 10) {
                if workflowModel.appleContactsSyncStatus.isConnected {
                    Menu("Disconnect…") {
                        Button("Stop syncing, keep imported people") {
                            sheetModel.disconnect(removeUntouched: false, onComplete: dismiss)
                        }
                        Button("Stop syncing & remove untouched contacts", role: .destructive) {
                            sheetModel.disconnect(removeUntouched: true, onComplete: dismiss)
                        }
                    }
                    .fixedSize()
                }
                if let error = sheetModel.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer()
                if sheetModel.authState.canReadContacts {
                    Button {
                        sheetModel.loadSnapshotAndPlan()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(sheetModel.loading || sheetModel.applying)

                    Button {
                        sheetModel.applySync(onComplete: dismiss)
                    } label: {
                        Text(sheetModel.applying ? "Syncing…" : "Sync \(sheetModel.totalSelectedToApply) Contacts")
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                    .disabled(sheetModel.applying || sheetModel.totalSelectedToApply == 0)
                }
            }
            .padding(16)
        }
        .frame(width: 620, height: 560)
        .onAppear { sheetModel.onAppear() }
    }

    private func nameMatchRow(_ item: AppleContactNameMatchItem) -> some View {
        let detail = (item.contact.phoneNumbers.first ?? item.contact.emailAddresses.first) ?? "Apple Contact"
        let currentDecision = sheetModel.nameMatchDecisions[item.id] ?? .keepSeparate
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                PersonMonogram(
                    name: item.contact.resolvedDisplayName,
                    size: 24,
                    tokens: tokens,
                    avatarData: item.contact.thumbnailImageData
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.contact.resolvedDisplayName)
                        .font(.callout.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)

                if item.candidatePeople.count == 1, let candidate = item.candidatePeople.first {
                    let mergeDecision = AppleContactMergeDecision.merge(intoPersonID: candidate.id)
                    HStack(spacing: 4) {
                        nameMatchPill(
                            title: "Merge",
                            selected: currentDecision == mergeDecision
                        ) {
                            sheetModel.nameMatchDecisions[item.id] = mergeDecision
                        }
                        nameMatchPill(
                            title: "Keep separate",
                            selected: currentDecision == .keepSeparate
                        ) {
                            sheetModel.nameMatchDecisions[item.id] = .keepSeparate
                        }
                        nameMatchPill(
                            title: "Skip",
                            selected: currentDecision == .skip
                        ) {
                            sheetModel.nameMatchDecisions[item.id] = .skip
                        }
                    }
                } else {
                    let selection = Binding<AppleContactMergeDecision>(
                        get: { sheetModel.nameMatchDecisions[item.id] ?? .keepSeparate },
                        set: { sheetModel.nameMatchDecisions[item.id] = $0 }
                    )
                    Picker("Action", selection: selection) {
                        Text("Keep separate").tag(AppleContactMergeDecision.keepSeparate)
                        ForEach(item.candidatePeople) { candidate in
                            Text("Merge into \(candidate.name)")
                                .tag(AppleContactMergeDecision.merge(intoPersonID: candidate.id))
                        }
                        Text("Skip").tag(AppleContactMergeDecision.skip)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 220)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(tokens.subtleFill))
    }

    private func nameMatchPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(selected ? tokens.accent : tokens.subtleFill))
                .overlay(
                    Capsule().strokeBorder(selected ? Color.clear : tokens.hairlineStrong, lineWidth: 0.75)
                )
                .foregroundStyle(selected ? tokens.accentText : .primary)
        }
        .buttonStyle(.plain)
    }

    private var permissionPromptView: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.2.crop.square.stack")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(tokens.accent)
            Text("Connect Apple Contacts")
                .font(.headline)
            Text("Choose all contacts, specific Contacts Lists, or only people who match your notifications. Unlinked Apple Contacts stay hidden from MCP/AI agents by default.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            if sheetModel.authState == .denied || sheetModel.authState == .restricted {
                Button("Open Contacts Privacy Settings…") {
                    sheetModel.openContactsPrivacySettings()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            } else {
                Button("Allow Contacts Access…") {
                    sheetModel.requestAccess()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private var syncPlannerBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Scope Picker
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Choose which contacts to sync")
                        .font(.headline)
                    Picker("Scope", selection: Binding(
                        get: { sheetModel.scopeKind },
                        set: { next in
                            sheetModel.scopeKind = next
                            sheetModel.recomputePlan()
                        }
                    )) {
                        ForEach(MacAppleContactsSyncSheetModel.ScopeKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(sheetModel.scopeKind.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if sheetModel.scopeKind == .groups {
                        if sheetModel.snapshot.groups.isEmpty {
                            Text("No Apple Contacts Lists found on this Mac.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            WrappingChipLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                                ForEach(sheetModel.snapshot.groups) { group in
                                    let isSelected = sheetModel.selectedGroupIDs.contains(group.id)
                                    Button {
                                        if isSelected {
                                            sheetModel.selectedGroupIDs.remove(group.id)
                                        } else {
                                            sheetModel.selectedGroupIDs.insert(group.id)
                                        }
                                        sheetModel.recomputePlan()
                                    } label: {
                                        Text("\(group.name) (\(group.memberContactIDs.count))")
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(isSelected ? tokens.accent : tokens.subtleFill))
                                            .foregroundStyle(isSelected ? tokens.accentText : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .notifdexSurface(.card)

                if let plan = sheetModel.plan {
                    // Bucket 1: Auto-linked
                    if !plan.autoLinked.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("Matched automatically (\(plan.autoLinked.count))", systemImage: "checkmark.seal.fill")
                                    .font(.headline)
                                    .foregroundStyle(.green)
                                Spacer()
                                Button(sheetModel.showingAutoLinkedDetails ? "Hide" : "Review") {
                                    sheetModel.showingAutoLinkedDetails.toggle()
                                }
                                .font(.caption)
                            }
                            Text("Matched by existing link, phone number, or email. Enriches missing handles and avatars without overwriting your notes or custom name.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            if sheetModel.showingAutoLinkedDetails {
                                ForEach(plan.autoLinked) { item in
                                    Toggle(isOn: Binding(
                                        get: { sheetModel.includedAutoLinkIDs.contains(item.id) },
                                        set: { on in
                                            if on { sheetModel.includedAutoLinkIDs.insert(item.id) }
                                            else { sheetModel.includedAutoLinkIDs.remove(item.id) }
                                        }
                                    )) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("\(item.contact.resolvedDisplayName) → \(item.existingPerson.name)")
                                                .font(.callout.weight(.medium))
                                            Text(item.reason.label)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .toggleStyle(.checkbox)
                                }
                            }
                        }
                        .padding(12)
                        .notifdexSurface(.card)
                    }

                    // Bucket 2: Possible Name Matches (Never Auto-Merged)
                    if !plan.nameMatches.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label("Possible matches by name (\(plan.nameMatches.count))", systemImage: "person.2.badge.gearshape")
                                    .font(.headline)
                                    .foregroundStyle(.orange)
                                Spacer()
                                if plan.nameMatches.contains(where: { $0.candidatePeople.count == 1 }) {
                                    Button("Merge all") {
                                        for item in plan.nameMatches where item.candidatePeople.count == 1 {
                                            if let first = item.candidatePeople.first {
                                                sheetModel.nameMatchDecisions[item.id] = .merge(intoPersonID: first.id)
                                            }
                                        }
                                    }
                                    .font(.caption)
                                    Button("Keep all separate") {
                                        for item in plan.nameMatches {
                                            sheetModel.nameMatchDecisions[item.id] = .keepSeparate
                                        }
                                    }
                                    .font(.caption)
                                }
                            }
                            Text("Notifdex never merges solely by display name. Pick Merge, Keep separate, or Skip for each match.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            ForEach(plan.nameMatches) { item in
                                nameMatchRow(item)
                            }
                        }
                        .padding(12)
                        .notifdexSurface(.card)
                    }

                    // Bucket 3: Net-new Contacts
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("New contacts to add (\(sheetModel.includedNewContactIDs.count) of \(plan.newContacts.count))")
                                .font(.headline)
                            Spacer()
                            if !plan.newContacts.isEmpty {
                                Button("Select all") {
                                    sheetModel.includedNewContactIDs = Set(plan.newContacts.map(\.id))
                                }
                                .font(.caption)
                                Button("None") {
                                    sheetModel.includedNewContactIDs = []
                                }
                                .font(.caption)
                            }
                        }

                        if plan.newContacts.isEmpty {
                            Text(sheetModel.scopeKind == .matchedAndSenders
                                 ? "No additional Apple Contacts match your frequent notification senders. Switch to \"All Contacts\" or \"By Contacts List\" to import more."
                                 : "No new contacts in this scope.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            TextField("Filter new contacts…", text: $sheetModel.newContactSearch)
                                .textFieldStyle(.roundedBorder)

                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(sheetModel.filteredNewContacts.prefix(200)) { contact in
                                    Toggle(isOn: Binding(
                                        get: { sheetModel.includedNewContactIDs.contains(contact.id) },
                                        set: { on in
                                            if on { sheetModel.includedNewContactIDs.insert(contact.id) }
                                            else { sheetModel.includedNewContactIDs.remove(contact.id) }
                                        }
                                    )) {
                                        HStack(spacing: 8) {
                                            PersonMonogram(
                                                name: contact.resolvedDisplayName,
                                                size: 22,
                                                tokens: tokens,
                                                avatarData: contact.thumbnailImageData
                                            )
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(contact.resolvedDisplayName)
                                                    .font(.callout)
                                                if let detail = contact.phoneNumbers.first ?? contact.emailAddresses.first {
                                                    Text(detail)
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                    }
                                    .toggleStyle(.checkbox)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .notifdexSurface(.card)
                }
            }
            .padding(16)
        }
    }
}

@MainActor
struct MacMergePersonSheet: View {
    @ObservedObject var model: WorkflowModel
    let sourcePerson: PersonRecord
    let tokens: ThemeTokens
    let dismiss: () -> Void

    var body: some View {
        let candidates = model.people.filter { $0.id != sourcePerson.id }
        VStack(alignment: .leading, spacing: 14) {
            Text("Merge “\(sourcePerson.name)” into…")
                .font(.title3.weight(.semibold))
            Text("All notes, linked alerts, match rules, workspaces, and handles will be combined into the selected person. Nothing is lost.")
                .font(.callout)
                .foregroundStyle(.secondary)

            if candidates.isEmpty {
                Text("No other people available to merge with.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Target person", selection: $model.mergeTargetSelectionID) {
                    Text("Select a person…").tag("")
                    ForEach(candidates) { person in
                        Text(person.isAppleContact ? "\(person.name) (Apple Contacts)" : person.name)
                            .tag(person.id)
                    }
                }
                .labelsHidden()
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Merge People") {
                    guard !model.mergeTargetSelectionID.isEmpty else { return }
                    model.mergePerson(sourceID: sourcePerson.id, intoTargetID: model.mergeTargetSelectionID)
                    dismiss()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(model.mergeTargetSelectionID.isEmpty || model.busy)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
#endif
