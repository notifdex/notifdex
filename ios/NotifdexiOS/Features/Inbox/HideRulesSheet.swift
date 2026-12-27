import NotifdexCore
import SwiftUI

struct HideRulesSheet: View {
    let store: InboxStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var searchText = ""
    @State private var editingRule: CustomHideRule?
    @State private var showingNewRule = false
    @State private var contactsAuth: IOSContactsAuthorizationState = IOSAppleContactsService.authorizationStatus()

    private var filteredCustomRules: [CustomHideRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.customHideRules }
        return store.customHideRules.filter { $0.matchesSearchQuery(query) }
    }

    private var filteredRules: [InboxFilter] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.hideRules }
        return store.hideRules.filter { rule in
            rule.match.app.localizedCaseInsensitiveContains(query)
                || rule.match.text.localizedCaseInsensitiveContains(query)
                || rule.match.field.displayLabel.localizedCaseInsensitiveContains(query)
        }
    }

    private var totalRulesCount: Int {
        store.customHideRules.count + store.hideRules.count
    }

    var body: some View {
        NavigationStack {
            List {
                if filteredCustomRules.isEmpty && filteredRules.isEmpty {
                    ContentUnavailableView(
                        totalRulesCount == 0 ? "No Hide Rules" : "No Matching Rules",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text(totalRulesCount == 0
                                          ? "Tap + to create a custom hide rule by app, keywords, or regex. Rules sync across your devices."
                                          : "Try a different app or text filter.")
                    )
                } else {
                    if !filteredCustomRules.isEmpty {
                        Section("Custom Filter Rules") {
                            ForEach(filteredCustomRules) { rule in
                                customRuleRow(rule)
                            }
                        }
                    }

                    if !filteredRules.isEmpty {
                        Section("Exact Match Rules") {
                            ForEach(filteredRules) { rule in
                                exactRuleRow(rule)
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search app or rule text")
            .navigationTitle("Hide Rules (\(totalRulesCount))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingNewRule = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New Hide Rule")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingNewRule) {
                CustomHideRuleEditorSheet(store: store, existingRule: nil)
            }
            .sheet(item: $editingRule) { rule in
                CustomHideRuleEditorSheet(store: store, existingRule: rule)
            }
            .onAppear {
                contactsAuth = IOSAppleContactsService.authorizationStatus()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    contactsAuth = IOSAppleContactsService.authorizationStatus()
                }
            }
        }
    }

    private func customRuleRow(_ rule: CustomHideRule) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Button {
                editingRule = rule
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(rule.appSummary)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.prussian)
                        if rule.isStructured {
                            if rule.conditions.count > 1 {
                                Text(rule.combinator.shortLabel)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color(.secondarySystemFill)))
                                    .foregroundStyle(.secondary)
                            }
                        } else if rule.field != .app {
                            Text(rule.field.displayLabel)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color(.secondarySystemFill)))
                                .foregroundStyle(.secondary)
                            Text(rule.matchMode.shortLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if !rule.enabled {
                            Text("Paused")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(NotifdexTheme.sienna)
                        }
                        if rule.usesContactsCondition {
                            if !contactsAuth.canReadContacts {
                                Text("Contacts access needed")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(NotifdexTheme.sienna.opacity(0.16)))
                                    .foregroundStyle(NotifdexTheme.sienna)
                            } else if contactsAuth == .limited {
                                Text("Limited Contacts")
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(NotifdexTheme.sienna.opacity(0.14)))
                                    .foregroundStyle(NotifdexTheme.sienna)
                            }
                        }
                    }
                    Text(rule.ruleSummary)
                        .font(.subheadline)
                        .foregroundStyle(rule.enabled ? .primary : .secondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { enabled in
                    store.setCustomHideRuleEnabled(rule, enabled: enabled)
                }
            ))
            .labelsHidden()
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                store.removeCustomHideRule(rule)
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    private func exactRuleRow(_ rule: InboxFilter) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rule.match.app)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NotifdexTheme.color(for: rule.match.app))
                    Text(rule.match.field.displayLabel)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color(.secondarySystemFill)))
                        .foregroundStyle(.secondary)
                    if !rule.enabled {
                        Text("Paused")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NotifdexTheme.sienna)
                    }
                }
                Text(rule.match.field == .app ? "All alerts from \(rule.match.app)" : rule.match.text)
                    .font(.subheadline)
                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                    .lineLimit(2)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { enabled in
                    store.setHideRuleEnabled(rule.match, enabled: enabled)
                }
            ))
            .labelsHidden()
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                store.removeHideRule(rule.match)
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
        .contextMenu {
            Button {
                store.setHideRuleEnabled(rule.match, enabled: !rule.enabled)
            } label: {
                Label(
                    rule.enabled ? "Pause Rule" : "Resume Rule",
                    systemImage: rule.enabled ? "pause.circle" : "play.circle"
                )
            }
            Button(role: .destructive) {
                store.removeHideRule(rule.match)
            } label: {
                Label("Delete Rule", systemImage: "trash")
            }
        }
    }
}
