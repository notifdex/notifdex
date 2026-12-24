import NotifdexCore
import SwiftUI

struct AppleContactsAutoLinkedSection: View {
    let items: [AppleContactAutoLinkItem]
    @Binding var includedIDs: Set<String>
    @Binding var showDetails: Bool

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $showDetails) {
                ForEach(items) { item in
                    Toggle(isOn: Binding(
                        get: { includedIDs.contains(item.id) },
                        set: { on in
                            if on { includedIDs.insert(item.id) }
                            else { includedIDs.remove(item.id) }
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
                Label("Matched automatically (\(items.count))", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            }
        } footer: {
            Text("Matched by existing link, phone number, or email. Never overwrites your notes or custom name.")
        }
    }
}

struct AppleContactsNameMatchesSection: View {
    let items: [AppleContactNameMatchItem]
    @Binding var decisions: [String: AppleContactMergeDecision]

    var body: some View {
        Section {
            if items.count > 1,
               items.contains(where: { $0.candidatePeople.count == 1 }) {
                HStack {
                    Button("Merge all") {
                        for item in items where item.candidatePeople.count == 1 {
                            if let first = item.candidatePeople.first {
                                decisions[item.id] = .merge(intoPersonID: first.id)
                            }
                        }
                    }
                    .font(.caption.weight(.medium))
                    Spacer()
                    Button("Keep all separate") {
                        for item in items {
                            decisions[item.id] = .keepSeparate
                        }
                    }
                    .font(.caption.weight(.medium))
                }
            }

            ForEach(items) { item in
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
                        let current = decisions[item.id] ?? .keepSeparate
                        HStack(spacing: 6) {
                            decisionPill("Merge", selected: current == mergeDecision) {
                                decisions[item.id] = mergeDecision
                            }
                            decisionPill("Keep separate", selected: current == .keepSeparate) {
                                decisions[item.id] = .keepSeparate
                            }
                            decisionPill("Skip", selected: current == .skip) {
                                decisions[item.id] = .skip
                            }
                        }
                    } else {
                        Picker("Decision", selection: Binding(
                            get: { decisions[item.id] ?? .keepSeparate },
                            set: { decisions[item.id] = $0 }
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
            Text("Possible matches by name (\(items.count))")
        } footer: {
            Text("Notifdex never merges solely by display name. Tap Merge, Keep separate, or Skip for each match.")
        }
    }

    private func decisionPill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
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
}

struct AppleContactsNewContactsSection: View {
    let newContacts: [AppleContactRecord]
    let isMatchedAndSendersScope: Bool
    @Binding var searchText: String
    @Binding var includedIDs: Set<String>

    private var filteredNewContacts: [AppleContactRecord] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return newContacts }
        return newContacts.filter { contact in
            contact.resolvedDisplayName.lowercased().contains(needle)
                || contact.phoneNumbers.contains(where: { $0.lowercased().contains(needle) })
                || contact.emailAddresses.contains(where: { $0.lowercased().contains(needle) })
        }
    }

    var body: some View {
        Section {
            if !newContacts.isEmpty {
                TextField("Filter new contacts…", text: $searchText)
                HStack {
                    Button("Select all") {
                        includedIDs = Set(newContacts.map(\.id))
                    }
                    .font(.caption)
                    Spacer()
                    Button("Clear") {
                        includedIDs = []
                    }
                    .font(.caption)
                }
                ForEach(filteredNewContacts.prefix(200)) { contact in
                    Toggle(isOn: Binding(
                        get: { includedIDs.contains(contact.id) },
                        set: { on in
                            if on { includedIDs.insert(contact.id) }
                            else { includedIDs.remove(contact.id) }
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
                Text(isMatchedAndSendersScope
                     ? "No additional Apple Contacts match your frequent notification senders. Switch to All or Lists to import more."
                     : "No new contacts in this scope.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("New contacts (\(includedIDs.count) of \(newContacts.count))")
        }
    }
}

struct MergePersonSheetView: View {
    let sourcePerson: PersonRecord
    let store: PeopleStore
    var onMerged: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTargetID: String = ""

    var body: some View {
        let candidates = store.people.filter { $0.id != sourcePerson.id }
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
                                HStack(spacing: 10) {
                                    ContactAvatarView(
                                        personID: person.id,
                                        initials: ContactSuggestions.initials(for: person.name),
                                        size: 30,
                                        fillOpacity: 0.14,
                                        font: .caption.weight(.semibold),
                                        cache: store.avatarCache,
                                        cacheRevision: store.avatarCacheRevision
                                    )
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
                            await store.mergePerson(sourceID: sourceID, intoTargetID: targetID)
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
