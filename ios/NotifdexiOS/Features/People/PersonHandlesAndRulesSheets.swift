import NotifdexCore
import SwiftUI
import UIKit

struct PersonChannelsSection: View {
    let personID: String
    let channelGroups: [PersonChannelGroup]
    let store: PeopleStore
    let onAddHandle: () -> Void

    var body: some View {
        Section {
            if channelGroups.isEmpty {
                Text("No handles or auto-match rules yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(channelGroups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Label(group.platform, systemImage: NotifdexTheme.symbol(for: group.platform))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.color(for: group.platform))

                        ForEach(group.handles) { handle in
                            handleChannelRow(handle)
                        }

                        ForEach(group.unpairedRules) { channelRule in
                            unpairedRuleRow(channelRule)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }

            Button(action: onAddHandle) {
                Label("Add Handle…", systemImage: "at.badge.plus")
            }
        } header: {
            Text("Channels (Handles & Auto-Match)")
        }
    }

    private func handleChannelRow(_ handle: PersonChannelHandle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(handle.identity.identifier)
                    .font(.subheadline.weight(.medium))
                    .textSelection(.enabled)

                if let rule = handle.matchedRule {
                    if rule.hasConflict {
                        Label("Conflict", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.vermilion)
                    } else {
                        Label("Auto-link", systemImage: "bolt.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.celadon)
                    }
                }

                Spacer()

                Menu {
                    if let rule = handle.matchedRule {
                        Button(role: .destructive) {
                            Task { await store.removePersonMatchRule(rule.id) }
                        } label: {
                            Label("Disable Auto-Link Rule", systemImage: "bolt.slash")
                        }
                    } else {
                        Button {
                            Task {
                                await store.addPersonMatchRule(
                                    personID: personID,
                                    app: handle.identity.platform,
                                    title: handle.identity.identifier,
                                    includeExisting: true
                                )
                            }
                        } label: {
                            Label("Enable Auto-Link", systemImage: "bolt.fill")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        Task { await store.removeIdentity(handle.identity.id, personID: personID) }
                    } label: {
                        Label("Remove Handle", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Channel actions for \(handle.identity.identifier)")
            }

            if handle.hasRuleConflict {
                Text("Another person also has a rule for this title; auto-linking is paused until one rule is removed.")
                    .font(.caption2)
                    .foregroundStyle(NotifdexTheme.vermilion)
            }
        }
    }

    private func unpairedRuleRow(_ channelRule: PersonChannelRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(channelRule.rule.title)
                        .font(.subheadline)
                    HStack(spacing: 4) {
                        if channelRule.rule.hasConflict {
                            Label("Rule conflict", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(NotifdexTheme.vermilion)
                        } else {
                            Label("Auto-match rule", systemImage: "bolt")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                Menu {
                    if channelRule.canSaveAsHandle {
                        Button {
                            Task {
                                await store.addIdentity(
                                    personID: personID,
                                    platform: channelRule.suggestedPlatform,
                                    identifier: channelRule.rule.title,
                                    createMatchRule: false
                                )
                            }
                        } label: {
                            Label("Save as Handle", systemImage: "at.badge.plus")
                        }
                    }
                    Button(role: .destructive) {
                        Task { await store.removePersonMatchRule(channelRule.rule.id) }
                    } label: {
                        Label("Remove Rule", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Rule actions for \(channelRule.rule.title)")
            }

            if channelRule.rule.hasConflict {
                Text("Conflicting auto-match rule with another person.")
                    .font(.caption2)
                    .foregroundStyle(NotifdexTheme.vermilion)
            }
        }
    }
}

struct AddPersonHandleSheet: View {
    let personID: String
    let personName: String
    let store: PeopleStore
    @Environment(\.dismiss) private var dismiss

    @State private var platform: String
    @State private var identifier = ""
    @State private var createMatchRule = true
    @State private var includeExisting = true

    init(personID: String, personName: String, store: PeopleStore) {
        self.personID = personID
        self.personName = personName
        self.store = store
        _platform = State(initialValue: store.availableChannelPlatforms.first ?? "X")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Handle") {
                    Picker("App", selection: $platform) {
                        ForEach(store.availableChannelPlatforms, id: \.self) { app in
                            Text(app).tag(app)
                        }
                    }
                    TextField("Handle, email, or phone", text: $identifier)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }

                Section {
                    Toggle("Auto-link alerts", isOn: $createMatchRule)
                    if createMatchRule {
                        Toggle("Include existing alerts", isOn: $includeExisting)
                    }
                } footer: {
                    Text(
                        createMatchRule && includeExisting
                        ? "Creates a matching rule so existing and future \(platform) notifications with this title link to \(personName) automatically."
                        : "Creates a matching rule so future \(platform) notifications with this title link to \(personName) automatically."
                    )
                }
            }
            .navigationTitle("Add Handle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let chosenPlatform = platform
                        let chosenIdentifier = identifier
                        let shouldAutoLink = createMatchRule
                        let shouldIncludeExisting = includeExisting
                        Task {
                            await store.addIdentity(
                                personID: personID,
                                platform: chosenPlatform,
                                identifier: chosenIdentifier,
                                createMatchRule: shouldAutoLink,
                                includeExisting: shouldIncludeExisting
                            )
                        }
                        dismiss()
                    }
                    .disabled(identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct ContactAvatarView: View {
    let personID: String
    let initials: String
    let size: CGFloat
    let fillOpacity: Double
    let font: Font
    let cache: ContactAvatarCache
    let cacheRevision: Int

    @State private var image: UIImage?

    init(
        personID: String,
        initials: String,
        size: CGFloat,
        fillOpacity: Double,
        font: Font,
        cache: ContactAvatarCache,
        cacheRevision: Int
    ) {
        self.personID = personID
        self.initials = initials
        self.size = size
        self.fillOpacity = fillOpacity
        self.font = font
        self.cache = cache
        self.cacheRevision = cacheRevision
        _image = State(initialValue: cache.cachedImage(for: personID))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(NotifdexTheme.prussian.opacity(fillOpacity))
                    .frame(width: size, height: size)
                    .overlay(
                        Text(initials)
                            .font(font)
                            .foregroundStyle(NotifdexTheme.prussian)
                    )
            }
        }
        .task(id: "\(personID):\(cacheRevision)") {
            let loaded = await cache.image(for: personID)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}
