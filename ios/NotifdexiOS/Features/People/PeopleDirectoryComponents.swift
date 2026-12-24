import NotifdexCore
import SwiftUI

struct PeopleDirectoryRow: View {
    let entry: PeopleDirectoryEntry
    let store: PeopleStore

    var body: some View {
        HStack(spacing: 12) {
            ContactAvatarView(
                personID: entry.person.id,
                initials: entry.initials,
                size: 38,
                fillOpacity: entry.pinned ? 0.22 : 0.14,
                font: .subheadline.weight(.semibold),
                cache: store.avatarCache,
                cacheRevision: store.avatarCacheRevision
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(entry.person.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if entry.pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(NotifdexTheme.sienna)
                    }
                }

                if !entry.workspaceNames.isEmpty || !entry.category.isEmpty {
                    HStack(spacing: 6) {
                        if !entry.category.isEmpty {
                            Text(entry.category)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(entry.workspaceNames.prefix(2), id: \.self) { name in
                            Text(name)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.12)))
                                .foregroundStyle(NotifdexTheme.prussian)
                        }
                        if entry.workspaceNames.count > 2 {
                            Text("+\(entry.workspaceNames.count - 2)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let primaryHandle = entry.primaryHandle {
                    Text(primaryHandle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 3) {
                if let lastAt = entry.lastInteractionAt {
                    Text(Date(timeIntervalSince1970: lastAt).formatted(.relative(presentation: .named)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let topApp = entry.topApp {
                    Text(topApp)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct PeopleDirectoryOnboardingSection: View {
    let frequentUnlinkedSenders: [FrequentUnlinkedSender]
    let onSyncAppleContacts: () -> Void
    let onNewPerson: () -> Void
    let onQuickAddSender: (FrequentUnlinkedSender) -> Void

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(NotifdexTheme.prussian.opacity(0.14))
                    .frame(width: 60, height: 60)
                Image(systemName: "person.2.crop.square.stack")
                    .font(.system(size: 26))
                    .foregroundStyle(NotifdexTheme.prussian)
            }
            Text("Your Contact Book")
                .font(.title2.weight(.semibold))
            Text("Keep people, handles, notes, and their notification history together in one local-first directory.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
            Button(action: onSyncAppleContacts) {
                Label("Sync Apple Contacts", systemImage: "person.crop.circle.badge.checkmark")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)

            Button(action: onNewPerson) {
                Label("New Person", systemImage: "person.badge.plus")
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)

        if !frequentUnlinkedSenders.isEmpty {
            Section {
                ForEach(frequentUnlinkedSenders) { sender in
                    HStack(spacing: 12) {
                        Circle()
                            .fill(NotifdexTheme.prussian.opacity(0.14))
                            .frame(width: 36, height: 36)
                            .overlay(
                                Text(ContactSuggestions.initials(for: sender.title))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NotifdexTheme.prussian)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sender.title)
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(sender.app)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(NotifdexTheme.prussian.opacity(0.12)))
                                    .foregroundStyle(NotifdexTheme.prussian)
                                Text(sender.alertCount == 1 ? "1 alert" : "\(sender.alertCount) alerts")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        Button {
                            onQuickAddSender(sender)
                        } label: {
                            Label("Add", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Frequent people from your notifications")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
