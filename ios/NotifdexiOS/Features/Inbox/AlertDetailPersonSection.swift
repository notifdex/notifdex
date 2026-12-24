import NotifdexCore
import SwiftUI
import UIKit

struct AlertDetailPersonSection: View {
    let entry: InboxEntry
    @ObservedObject var viewModel: AppViewModel
    let onShowLinkedWorkspaces: () -> Void
    let onShowLinkExisting: () -> Void
    let onShowNewPerson: () -> Void

    var body: some View {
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

                Button(action: onShowLinkedWorkspaces) {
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
                    Button(action: onShowLinkExisting) {
                        Label("Add to Existing Person…", systemImage: "person.crop.circle.badge.plus")
                    }
                }

                Button(action: onShowNewPerson) {
                    Label("New Person…", systemImage: "person.badge.plus")
                }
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

struct LinkExistingPersonSheet: View {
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
