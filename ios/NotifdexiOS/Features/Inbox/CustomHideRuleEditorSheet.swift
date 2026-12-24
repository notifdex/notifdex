import NotifdexCore
import SwiftUI

struct CustomHideRuleEditorSheet: View {
    let store: InboxStore
    @Environment(\.dismiss) private var dismiss
    let existingRule: CustomHideRule?

    @State private var allApps: Bool
    @State private var selectedApps: [String]
    @State private var customAppText = ""
    @State private var combinator: CustomHideRuleCombinator
    @State private var conditions: [CustomHideRuleCondition]
    @State private var enabled: Bool
    @State private var previewResult: Result<CustomHideRulePreview, Error>?

    init(store: InboxStore, existingRule: CustomHideRule?) {
        self.store = store
        self.existingRule = existingRule
        _allApps = State(initialValue: existingRule?.apps.isEmpty ?? true)
        _selectedApps = State(initialValue: existingRule?.apps ?? [])
        if let existingRule {
            let projected = existingRule.editableConditionsAndCombinator()
            _combinator = State(initialValue: projected.combinator)
            _conditions = State(initialValue: projected.conditions)
        } else {
            _combinator = State(initialValue: .all)
            _conditions = State(initialValue: [CustomHideRuleCondition(field: .any, op: .contains, value: "")])
        }
        _enabled = State(initialValue: existingRule?.enabled ?? true)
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
        let cleaned = conditions.map {
            CustomHideRuleCondition(id: $0.id, field: $0.field, op: $0.op, value: $0.trimmedValue)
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
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Picker("Field", selection: $condition.field) {
                                        ForEach(CustomHideRuleConditionField.allCases) { f in
                                            Text(f.displayLabel).tag(f)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)

                                    Picker("Operator", selection: $condition.op) {
                                        ForEach(CustomHideRuleConditionOperator.allCases) { op in
                                            Text(op.displayLabel).tag(op)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)

                                    Spacer()

                                    Button(role: .destructive) {
                                        let removeID = condition.id
                                        conditions.removeAll { $0.id == removeID }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Remove condition")
                                }

                                TextField(condition.op.placeholder, text: $condition.value)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(condition.op == .regex ? .body.monospaced() : .body)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Button {
                        let nextField: CustomHideRuleConditionField = conditions.isEmpty ? .any : .body
                        conditions.append(CustomHideRuleCondition(field: nextField, op: .contains, value: ""))
                    } label: {
                        Label("Add Condition", systemImage: "plus.circle")
                    }
                }

                Section("Preview") {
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
            .task(id: draftRule) {
                previewResult = await store.previewCustomHideRuleDetails(draftRule, sampleLimit: 3)
            }
        }
    }
}
