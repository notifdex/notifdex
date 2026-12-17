import SwiftUI
import NotifdexCore

/// Dedicated macOS Hide Rules manager sheet supporting both custom keyword/regex rules
/// and legacy exact-match rules, with search, enable/pause toggles, edit, and delete.
struct HideRulesManagerSheet: View {
    @ObservedObject var model: WorkflowModel
    let knownApps: [String]
    let ready: Bool

    private var query: String {
        model.hideRulesSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredCustomRules: [CustomHideRule] {
        guard !query.isEmpty else { return model.customRules }
        return model.customRules.filter { rule in
            rule.appSummary.localizedCaseInsensitiveContains(query)
                || rule.pattern.localizedCaseInsensitiveContains(query)
                || rule.field.displayLabel.localizedCaseInsensitiveContains(query)
                || rule.matchMode.displayLabel.localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredLegacyRules: [InboxFilter] {
        guard !query.isEmpty else { return model.rules }
        return model.rules.filter { rule in
            rule.match.app.localizedCaseInsensitiveContains(query)
                || rule.match.text.localizedCaseInsensitiveContains(query)
                || rule.match.field.displayLabel.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hide Rules")
                        .font(.title2.weight(.semibold))
                    Text("Automatically hide noisy notifications by app, keywords, or regex. Syncs across your paired devices.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.showingHideRulesSheet = false
                    model.openNewCustomHideRule(prefilledFrom: nil, knownApps: knownApps)
                } label: {
                    Label("New Rule", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ready || model.busy)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Filter rules by app or keyword…", text: $model.hideRulesSearch)
                    .textFieldStyle(.plain)
                if !model.hideRulesSearch.isEmpty {
                    Button {
                        model.hideRulesSearch = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            if filteredCustomRules.isEmpty && filteredLegacyRules.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(model.customRules.isEmpty && model.rules.isEmpty
                         ? "No hide rules yet"
                         : "No rules match \"\(query)\"")
                        .font(.headline)
                    Text("Create a custom hide rule to filter out promotions, bots, or noisy alerts.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !filteredCustomRules.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Custom Filter Rules (\(filteredCustomRules.count))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(filteredCustomRules) { rule in
                                    customRuleRow(rule)
                                }
                            }
                        }

                        if !filteredLegacyRules.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Exact Match Rules (\(filteredLegacyRules.count))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(filteredLegacyRules) { rule in
                                    legacyRuleRow(rule)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 220, maxHeight: 380)
            }

            HStack {
                Text("\(model.customRules.count + model.rules.count) total rule(s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") {
                    model.showingHideRulesSheet = false
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 580)
    }

    private func customRuleRow(_ rule: CustomHideRule) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(rule.appSummary)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    Text(rule.field.displayLabel)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                    if rule.field != .app {
                        Text(rule.matchMode.shortLabel)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    if !rule.enabled {
                        Text("Paused")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                if rule.field != .app {
                    Text(verbatim: rule.pattern)
                        .font(.callout)
                        .foregroundStyle(rule.enabled ? .primary : .secondary)
                        .lineLimit(2)
                } else {
                    Text("All alerts from \(rule.appSummary)")
                        .font(.callout)
                        .foregroundStyle(rule.enabled ? .primary : .secondary)
                }
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { model.setCustomHideRuleEnabled(rule, enabled: $0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
            .disabled(!ready || model.busy)

            Button("Edit") {
                model.showingHideRulesSheet = false
                model.openEditCustomHideRule(rule, knownApps: knownApps)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!ready || model.busy)

            Button(role: .destructive) {
                model.removeCustomHideRule(rule)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove rule")
            .disabled(!ready || model.busy)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func legacyRuleRow(_ rule: InboxFilter) -> some View {
        let match = rule.match
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(match.app)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                    Text(match.field.displayLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    if !rule.enabled {
                        Text("Paused")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                Text(verbatim: match.field == .app ? "All alerts from \(match.app)" : match.text)
                    .font(.callout)
                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                    .lineLimit(2)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { nextEnabled in
                    model.edit { try $0.setHideRuleEnabled(match, enabled: nextEnabled) }
                }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
            .disabled(!ready || model.busy)

            Button(role: .destructive) {
                model.restore(.rule(match))
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove rule")
            .disabled(!ready || model.busy)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Create/edit sheet for a custom hide rule with app scope, field scope,
/// keyword/combination/regex match mode, and live stored-alert match preview.
struct CustomHideRuleEditorSheet: View {
    @ObservedObject var model: WorkflowModel
    @ObservedObject var editor: CustomHideRuleEditorModel
    let ready: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editor.isEditing ? "Edit Hide Rule" : "New Hide Rule")
                .font(.title2.weight(.semibold))

            // App scoping
            VStack(alignment: .leading, spacing: 8) {
                Text("Apps")
                    .font(.headline)
                Picker("App scope", selection: $editor.allApps) {
                    Text("All apps").tag(true)
                    Text("Specific apps").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: editor.allApps) { _, _ in
                    model.refreshCustomRulePreview(for: editor)
                }

                if !editor.allApps {
                    if !editor.availableApps.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(editor.availableApps, id: \.self) { app in
                                    let isSelected = editor.selectedApps.contains(app)
                                    Button {
                                        editor.toggleApp(app)
                                        model.refreshCustomRulePreview(for: editor)
                                    } label: {
                                        HStack(spacing: 4) {
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 10, weight: .bold))
                                            }
                                            Text(app)
                                                .font(.caption)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.07),
                                            in: Capsule()
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        TextField("Add another app name…", text: $editor.customAppInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                editor.addCustomApp()
                                model.refreshCustomRulePreview(for: editor)
                            }
                        Button("Add") {
                            editor.addCustomApp()
                            model.refreshCustomRulePreview(for: editor)
                        }
                        .disabled(editor.customAppInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if !editor.selectedApps.isEmpty {
                        Text("Selected: \(editor.selectedApps.joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Field & match mode
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Match in")
                        .font(.headline)
                    Picker("Match in", selection: $editor.field) {
                        ForEach(CustomHideRuleField.allCases) { field in
                            Text(field.displayLabel).tag(field)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: editor.field) { _, newValue in
                        if newValue == .app && editor.allApps {
                            editor.allApps = false
                        }
                        model.refreshCustomRulePreview(for: editor)
                    }
                }

                if editor.field != .app {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Match logic")
                            .font(.headline)
                        Picker("Match logic", selection: $editor.matchMode) {
                            ForEach(CustomHideRuleMatchMode.allCases) { mode in
                                Text(mode.displayLabel).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: editor.matchMode) { _, _ in
                            model.refreshCustomRulePreview(for: editor)
                        }
                    }
                }
            }

            if editor.field != .app {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Keywords or pattern")
                        .font(.headline)
                    TextField(editor.matchMode.placeholder, text: $editor.pattern)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: editor.pattern) { _, _ in
                            model.refreshCustomRulePreview(for: editor)
                        }
                    Text(editor.matchMode.helperText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Live validation & match count preview
            HStack(spacing: 8) {
                if let err = editor.validationError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else if let count = editor.previewCount {
                    Label(
                        count == 1
                            ? "Matches 1 stored alert"
                            : "Matches \(count) stored alerts",
                        systemImage: "eye.slash"
                    )
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.top, 2)

            HStack {
                Button("Cancel") {
                    model.customRuleEditor = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                Button(editor.isEditing ? "Save Changes" : "Create Hide Rule") {
                    model.saveCustomHideRule(from: editor)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ready || model.busy || editor.validationError != nil)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
