import NotifdexCore
import SwiftUI
import UIKit

struct SenderContactPickerSheet: View {
    @Binding var selectedValues: [String]
    @Binding var contactsAuth: IOSContactsAuthorizationState
    let onRequestAccess: () async -> IOSContactsAuthorizationState
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var contacts: [AppleContactRecord] = []
    @State private var isLoading = false

    private var filteredContacts: [AppleContactRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return contacts }
        return contacts.filter { contact in
            contact.resolvedDisplayName.localizedCaseInsensitiveContains(query)
                || contact.phoneNumbers.contains(where: { $0.localizedCaseInsensitiveContains(query) })
                || contact.emailAddresses.contains(where: { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !contactsAuth.canReadContacts {
                    ContentUnavailableView {
                        Label("Contacts Access Needed", systemImage: "person.crop.circle.badge.plus")
                    } description: {
                        Text("Allow Apple Contacts access to pick senders from your address book, or type names directly in the rule editor.")
                    } actions: {
                        if contactsAuth == .notDetermined {
                            Button("Allow Contacts Access…") {
                                Task {
                                    contactsAuth = await onRequestAccess()
                                    if contactsAuth.canReadContacts {
                                        await loadContacts()
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button("Open Settings…") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else if isLoading {
                    ProgressView("Loading Contacts…")
                } else if filteredContacts.isEmpty {
                    ContentUnavailableView(
                        contacts.isEmpty ? "No Contacts Found" : "No Matching Contacts",
                        systemImage: "person.crop.circle",
                        description: Text("Try a different search or enter a custom name in the rule editor.")
                    )
                } else {
                    List(filteredContacts) { contact in
                        let display = contact.resolvedDisplayName
                        let isPicked = selectedValues.contains { $0.caseInsensitiveCompare(display) == .orderedSame }
                        Button {
                            if isPicked {
                                selectedValues.removeAll { $0.caseInsensitiveCompare(display) == .orderedSame }
                            } else {
                                selectedValues.append(display)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(display)
                                        .foregroundStyle(.primary)
                                    if let detail = contact.phoneNumbers.first ?? contact.emailAddresses.first {
                                        Text(detail)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if isPicked {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(NotifdexTheme.prussian)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search Contacts")
            .navigationTitle("Pick Contacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                if contactsAuth.canReadContacts {
                    await loadContacts()
                }
            }
        }
    }

    private func loadContacts() async {
        isLoading = true
        let fetched: [AppleContactRecord] = await Task.detached(priority: .userInitiated) {
            (try? IOSAppleContactsService.fetchLookupContacts()) ?? []
        }.value
        contacts = fetched
        isLoading = false
    }
}
