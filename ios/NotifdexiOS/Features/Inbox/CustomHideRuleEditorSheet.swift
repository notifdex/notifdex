import NotifdexCore
import SwiftUI
import UIKit

struct CustomHideRulePrefillRequest: Identifiable {
    let id = UUID()
    let entries: [InboxEntry]
}

struct CustomHideRuleEditorSheet: View {
    let store: InboxStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let existingRule: CustomHideRule?

    @State private var allApps: Bool
    @State private var selectedApps: [String]
    @State private var customAppText = ""
    @State private var combinator: CustomHideRuleCombinator
    @State private var conditions: [CustomHideRuleCondition]
    @State private var enabled: Bool
    @State private var previewResult: Result<CustomHideRulePreview, Error>?
    @State private var contactsAuth: IOSContactsAuthorizationState = IOSAppleContactsService.authorizationStatus()
    @State private var previewRefreshToken: Int = 0
    @State private var customSenderInputs: [String: String] = [:]
    @State private var contactPickerConditionID: String?

    init(
        store: InboxStore,
        existingRule: CustomHideRule? = nil,
        prefilledFrom entries: [InboxEntry] = []
    ) {
        self.store = store
        self.existingRule = existingRule
        if let existingRule {
            _allApps = State(initialValue: existingRule.apps.isEmpty)
            _selectedApps = State(initialValue: existingRule.apps)
            let projected = existingRule.editableConditionsAndCombinator()
            _combinator = State(initialValue: projected.combinator)
            _conditions = State(initialValue: projected.conditions)
        } else if !entries.isEmpty {
            let prefill = Self.prefillAppsAndConditions(from: entries)
            _allApps = State(initialValue: prefill.apps.isEmpty)
            _selectedApps = State(initialValue: prefill.apps)
            _combinator = State(initialValue: .all)
            _conditions = State(initialValue: prefill.conditions)
        } else {
            _allApps = State(initialValue: true)
            _selectedApps = State(initialValue: [])
            _combinator = State(initialValue: .all)
            _conditions = State(initialValue: [CustomHideRuleCondition(field: .any, op: .contains, value: "")])
        }
        _enabled = State(initialValue: existingRule?.enabled ?? true)
    }

    static func prefillAppsAndConditions(
        from entries: [InboxEntry]
    ) -> (apps: [String], conditions: [CustomHideRuleCondition]) {
        let apps = CustomHideRule.normalizeApps(entries.map(\.app))
        var seenSenders = Set<String>()
        var senders: [String] = []
        for entry in entries {
            let trimmedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty {
                let key = trimmedTitle.lowercased()
                if seenSenders.insert(key).inserted {
                    senders.append(trimmedTitle)
                }
            }
        }
        if senders.count > 1 {
            return (apps, [CustomHideRuleCondition(field: .sender, op: .isOneOf, values: senders)])
        }
        if let single = senders.first {
            return (apps, [CustomHideRuleCondition(field: .title, op: .contains, value: single)])
        }
        if let firstBody = entries.lazy
            .map({ $0.body.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) {
            return (apps, [CustomHideRuleCondition(field: .body, op: .contains, value: firstBody)])
        }
        return (apps, [CustomHideRuleCondition(field: .any, op: .contains, value: "")])
    }

    private var availableApps: [String] {
        CustomHideRule.normalizeApps(Array(store.coreAppCounts.keys) + selectedApps)
    }

    private var draftRule: CustomHideRule {
        let apps = allApps ? [] : selectedApps
        if conditions.isEmpty {
            return CustomHideRule(
                id: existingRule?.id ?? UUID().uuidString.lowercased(),
                apps: apps,
                field: .app,
                matchMode: .exactPhrase,
                pattern: "",
                combinator: combinator,
                conditions: [],
                enabled: enabled
            )
        }
        let cleaned = conditions.map { condition in
            CustomHideRuleCondition(
                id: condition.id,
                field: condition.field,
                op: condition.op,
                value: condition.op.requiresValue ? condition.trimmedValue : "",
                values: condition.op.requiresValueList ? condition.normalizedValues : []
            )
        }
        return CustomHideRule(
            id: existingRule?.id ?? UUID().uuidString.lowercased(),
            apps: apps,
            field: .any,
            matchMode: .exactPhrase,
            pattern: "",
            combinator: combinator,
            conditions: cleaned,
            enabled: enabled
        )
    }

    private var isSaveDisabled: Bool {
        if case .failure = previewResult {
            return true
        }
        return false
    }

    private struct PreviewTaskKey: Equatable {
        let rule: CustomHideRule
        let token: Int
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("App Scope") {
                    Toggle("All Apps", isOn: $allApps)
                    if !allApps {
                        ForEach(availableApps, id: \.self) { app in
                            Button {
                                if selectedApps.contains(app) {
                                    selectedApps.removeAll { $0 == app }
                                } else {
                                    selectedApps = CustomHideRule.normalizeApps(selectedApps + [app])
                                }
                            } label: {
                                HStack {
                                    Text(app).foregroundStyle(.primary)
                                    Spacer()
                                    if selectedApps.contains(app) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(NotifdexTheme.prussian)
                                    }
                                }
                            }
                        }
                        HStack {
                            TextField("Add app name…", text: $customAppText)
                            Button("Add") {
                                let trimmed = customAppText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                selectedApps = CustomHideRule.normalizeApps(selectedApps + [trimmed])
                                customAppText = ""
                            }
                            .disabled(customAppText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }

                Section("Conditions") {
                    Picker("Hide alerts matching", selection: $combinator) {
                        ForEach(CustomHideRuleCombinator.allCases) { comb in
                            Text(comb.displayLabel).tag(comb)
                        }
                    }

                    if conditions.isEmpty {
                        Text(
                            allApps
                                ? "Add at least one condition, or turn off All Apps to mute an entire app."
                                : "No text conditions — hides all alerts from the selected app(s)."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        ForEach($conditions) { $condition in
                            conditionRow($condition)
                        }
                    }

                    Button {
                        let nextField: CustomHideRuleConditionField = conditions.isEmpty ? .any : .body
                        conditions.append(
                            CustomHideRuleCondition(
                                field: nextField,
                                op: nextField.defaultOperator,
                                value: ""
                            )
                        )
                    } label: {
                        Label("Add Condition", systemImage: "plus.circle")
                    }
                }

                if draftRule.usesContactsCondition {
                    contactsPermissionSection
                }

                Section("Preview") {
                    if draftRule.usesContactsCondition && !contactsAuth.canReadContacts {
                        Label(
                            "Contacts access is needed on this iPhone. Until granted, Contacts conditions stay inactive (fail-open).",
                            systemImage: "person.crop.circle.badge.exclamationmark"
                        )
                        .font(.caption)
                        .foregroundStyle(NotifdexTheme.sienna)
                    }

                    if let previewResult {
                        switch previewResult {
                        case .success(let preview):
                            Label(
                                preview.count == 1 ? "Matches 1 stored alert" : "Matches \(preview.count) stored alerts",
                                systemImage: "eye.slash"
                            )
                            .foregroundStyle(.secondary)
                            ForEach(Array(preview.sampleAlerts.enumerated()), id: \.offset) { _, sample in
                                HStack(spacing: 6) {
                                    Text(sample.app)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(NotifdexTheme.prussian)
                                    Text(sample.title.isEmpty ? sample.body : sample.title)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        case .failure(let error):
                            Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(NotifdexTheme.sienna)
                        }
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .navigationTitle(existingRule == nil ? "New Hide Rule" : "Edit Hide Rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.saveCustomHideRule(draftRule)
                        dismiss()
                    }
                    .disabled(isSaveDisabled)
                }
            }
            .task(id: PreviewTaskKey(rule: draftRule, token: previewRefreshToken)) {
                previewResult = await store.previewCustomHideRuleDetails(draftRule, sampleLimit: 3)
            }
            .onAppear {
                refreshContactsAuthAndIndexIfNeeded()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    refreshContactsAuthAndIndexIfNeeded()
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { contactPickerConditionID != nil },
                    set: { if !$0 { contactPickerConditionID = nil } }
                )
            ) {
                if let targetID = contactPickerConditionID,
                   let idx = conditions.firstIndex(where: { $0.id == targetID }) {
                    SenderContactPickerSheet(
                        selectedValues: $conditions[idx].values,
                        contactsAuth: $contactsAuth,
                        onRequestAccess: {
                            let next = await store.requestContactsAccessAndRefreshIndex()
                            contactsAuth = next
                            previewRefreshToken &+= 1
                            return next
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func conditionRow(_ condition: Binding<CustomHideRuleCondition>) -> some View {
        let current = condition.wrappedValue
        let fieldBinding = Binding<CustomHideRuleConditionField>(
            get: { condition.wrappedValue.field },
            set: { newField in
                var updated = condition.wrappedValue
                updated.field = newField
                if !newField.supportedOperators.contains(updated.op) {
                    updated.op = newField.defaultOperator
                }
                if !updated.op.requiresValue {
                    updated.value = ""
                }
                if !updated.op.requiresValueList {
                    updated.values = []
                }
                condition.wrappedValue = updated
            }
        )

        let opBinding = Binding<CustomHideRuleConditionOperator>(
            get: { condition.wrappedValue.op },
            set: { newOp in
                var updated = condition.wrappedValue
                updated.op = newOp
                if !newOp.requiresValue {
                    updated.value = ""
                }
                if !newOp.requiresValueList {
                    updated.values = []
                }
                condition.wrappedValue = updated
            }
        )

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("Field", selection: fieldBinding) {
                    ForEach(CustomHideRuleConditionField.allCases) { f in
                        Text(f.displayLabel).tag(f)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                Picker("Operator", selection: opBinding) {
                    ForEach(current.field.supportedOperators) { op in
                        Text(op.displayLabel).tag(op)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                Spacer()

                Button(role: .destructive) {
                    let removeID = current.id
                    conditions.removeAll { $0.id == removeID }
                    customSenderInputs.removeValue(forKey: removeID)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove condition")
            }

            if current.op.usesContactsLookup {
                Text(
                    current.op == .inContacts
                        ? "Matches senders found in your Apple Contacts."
                        : "Matches callers and senders not found in your Apple Contacts."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if current.op.requiresValueList {
                senderListEditor(for: condition)
            } else {
                TextField(current.op.placeholder, text: condition.value)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(current.op == .regex ? .body.monospaced() : .body)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func senderListEditor(for condition: Binding<CustomHideRuleCondition>) -> some View {
        let conditionID = condition.wrappedValue.id
        let inputBinding = Binding<String>(
            get: { customSenderInputs[conditionID] ?? "" },
            set: { customSenderInputs[conditionID] = $0 }
        )

        VStack(alignment: .leading, spacing: 8) {
            if !condition.wrappedValue.values.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(condition.wrappedValue.values, id: \.self) { name in
                            HStack(spacing: 4) {
                                Text(name)
                                    .font(.caption.weight(.medium))
                                Button {
                                    condition.wrappedValue.values.removeAll { $0 == name }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(name)")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color(.secondarySystemFill)))
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("Add name, phone, or email…", text: inputBinding)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .onSubmit {
                        appendSenderValue(to: condition)
                    }

                Button("Add") {
                    appendSenderValue(to: condition)
                }
                .disabled((customSenderInputs[conditionID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Button {
                contactPickerConditionID = conditionID
            } label: {
                Label("Pick from Contacts…", systemImage: "person.crop.circle.badge.plus")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
        }
    }

    private func appendSenderValue(to condition: Binding<CustomHideRuleCondition>) {
        let id = condition.wrappedValue.id
        let raw = (customSenderInputs[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if !condition.wrappedValue.values.contains(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
            condition.wrappedValue.values.append(raw)
        }
        customSenderInputs[id] = ""
    }

    @ViewBuilder
    private var contactsPermissionSection: some View {
        Section("Apple Contacts Access") {
            switch contactsAuth {
            case .authorized:
                Label(
                    "Full Apple Contacts access granted. Checked locally on this iPhone.",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(NotifdexTheme.celadon)

            case .limited:
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        "Limited Contacts Access — only your selected contacts will match.",
                        systemImage: "person.crop.circle.badge.exclamationmark"
                    )
                    .font(.caption)
                    .foregroundStyle(NotifdexTheme.sienna)

                    Button("Open Settings…") {
                        openAppSettings()
                    }
                    .font(.caption.weight(.semibold))
                }

            case .notDetermined:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Allow Contacts access to check whether senders are in your Contacts. Checked locally on this device and never uploaded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button("Allow Contacts Access…") {
                        Task {
                            contactsAuth = await store.requestContactsAccessAndRefreshIndex()
                            previewRefreshToken &+= 1
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

            case .denied, .restricted:
                VStack(alignment: .leading, spacing: 8) {
                    Text("Contacts access is turned off. This rule will stay inactive (fail-open) until Contacts access is enabled in Settings.")
                        .font(.caption)
                        .foregroundStyle(NotifdexTheme.sienna)

                    Button("Open Settings…") {
                        openAppSettings()
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
    }

    private func refreshContactsAuthAndIndexIfNeeded() {
        let next = IOSAppleContactsService.authorizationStatus()
        contactsAuth = next
        if next.canReadContacts {
            Task {
                await store.refreshContactsLookupIndex()
                previewRefreshToken &+= 1
            }
        }
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
