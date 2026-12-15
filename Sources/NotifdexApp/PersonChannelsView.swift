#if os(macOS)
import SwiftUI
import NotifdexCore

/// Unified per-app view of a person's saved handles (`identities`) and observed-title matching rules
/// (`person_match_rules`). Storage and removal actions remain strictly separate.
@MainActor
struct PersonChannelsSection: View {
    @ObservedObject var model: WorkflowModel
    let personID: String
    let identities: [PersonIdentity]
    let matchRules: [PersonMatchRule]
    let platforms: [String]
    let defaultAddPlatform: String
    let addButtonTitle: String
    let tokens: ThemeTokens
    let ready: Bool
    var compact: Bool = false
    var allowsEditing: Bool = true

    private var groups: [PersonChannelGroup] {
        PersonChannels.groups(identities: identities, matchRules: matchRules)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 8) {
            HStack {
                Text("Channels")
                    .font(compact ? .caption.weight(.semibold) : .headline)
                    .foregroundStyle(compact ? .secondary : .primary)
                Spacer()
                if allowsEditing {
                    Button {
                        let next = !model.showingAddHandleInline
                        model.showingAddHandleInline = next
                        if next {
                            model.identityApp = defaultAddPlatform
                            model.identifier = ""
                            model.addHandleCreateMatchRule = false
                            model.addHandleMatchMode = .exact
                        }
                    } label: {
                        Text(model.showingAddHandleInline ? "Cancel" : addButtonTitle)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(tokens.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if groups.isEmpty && !model.showingAddHandleInline {
                Text("No handles or matching rules yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !groups.isEmpty {
                VStack(alignment: .leading, spacing: compact ? 8 : 10) {
                    ForEach(groups) { group in
                        channelGroupView(group)
                    }
                }
            }

            if allowsEditing && model.showingAddHandleInline {
                addHandleComposer
            }
        }
    }

    private func channelGroupView(_ group: PersonChannelGroup) -> some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 5) {
            Text(group.platform)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(group.handles) { handle in
                handleRow(handle, platform: group.platform)
            }

            ForEach(group.unpairedRules) { channelRule in
                unpairedRuleRow(channelRule)
            }
        }
    }

    private func handleRow(_ handle: PersonChannelHandle, platform: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(handle.identity.identifier)
                    .font(compact ? .caption : .callout)
                    .textSelection(.enabled)
                    .lineLimit(1)

                if let rule = handle.matchedRule {
                    ruleStatusBadge(rule)
                }

                Spacer(minLength: 4)

                if allowsEditing {
                    if let rule = handle.matchedRule {
                        Button("Remove rule") {
                            model.edit(
                                { try $0.removePersonMatchRule(rule.id) },
                                inPopover: compact
                            )
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .disabled(!ready || model.busy)
                        .help("Stop auto-linking future alerts for “\(rule.title)”. Saved handle and manual links stay.")
                    } else {
                        Button("Auto-link") {
                            model.createRuleFromIdentity(
                                handle.identity,
                                personID: personID,
                                inPopover: compact
                            )
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(tokens.accent)
                        .disabled(!ready || model.busy)
                        .help("Auto-link future \(platform) alerts whose exact title is “\(handle.identity.identifier)”.")
                    }

                    Button {
                        model.edit(
                            { try $0.removeIdentity(handle.identity.id, person: personID) },
                            inPopover: compact
                        )
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: compact ? 9.5 : 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!ready || model.busy)
                    .help("Remove saved handle")
                    .accessibilityLabel("Remove \(handle.identity.platform) handle \(handle.identity.identifier)")
                }
            }

            if handle.hasRuleConflict {
                Text("Paused: this title was linked to another person.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, compact ? 8 : 9)
        .padding(.vertical, compact ? 4 : 5)
        .notifdexSurface(.pill)
    }

    private func unpairedRuleRow(_ channelRule: PersonChannelRule) -> some View {
        let rule = channelRule.rule
        return HStack(alignment: .center, spacing: 6) {
            Image(systemName: "link")
                .font(.system(size: compact ? 9.5 : 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if rule.matchMode != .exact {
                        Text(rule.matchMode.displayName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.secondary.opacity(0.14))
                            }
                    }
                    Text(rule.title)
                        .font(compact ? .caption : .callout)
                        .textSelection(.enabled)
                        .lineLimit(1)
                    ruleStatusBadge(rule)
                }
                if rule.hasConflict {
                    Text("Paused: this title was linked to another person.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            if allowsEditing {
                if channelRule.canSaveAsHandle {
                    Button("Save as handle") {
                        model.saveHandleFromRule(rule, personID: personID, inPopover: compact)
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(tokens.accent)
                    .disabled(!ready || model.busy)
                    .help("Save “\(rule.title)” as a \(channelRule.suggestedPlatform) handle on this person.")
                }

                Button("Remove rule") {
                    model.edit(
                        { try $0.removePersonMatchRule(rule.id) },
                        inPopover: compact
                    )
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(!ready || model.busy)
                .help("Remove links made by this rule. Manual links stay.")
            }
        }
        .padding(.horizontal, compact ? 8 : 9)
        .padding(.vertical, compact ? 4 : 5)
        .notifdexSurface(.pill)
    }

    private func ruleStatusBadge(_ rule: PersonMatchRule) -> some View {
        HStack(spacing: 3) {
            Image(systemName: rule.hasConflict ? "pause.circle" : "link")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
            Text(rule.hasConflict ? "Paused" : "Auto-linking")
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(rule.hasConflict ? Color.orange : tokens.accent)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background {
            Capsule(style: .continuous)
                .fill(rule.hasConflict ? Color.orange.opacity(0.14) : tokens.selectionFill)
        }
        .help(
            rule.hasConflict
                ? "Paused: this title was linked to another person."
                : "Future \(rule.app) alerts \(rule.matchMode.sentenceVerb) “\(rule.title)” auto-link to this person."
        )
    }

    private var addHandleComposer: some View {
        let trimmed = model.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedMode = model.addHandleMatchMode
        let ruleExists = matchRules.contains { rule in
            rule.matchMode == selectedMode
                && ContactSuggestions.defaultPlatform(for: rule.app).caseInsensitiveCompare(ContactSuggestions.defaultPlatform(for: model.identityApp)) == .orderedSame
                && rule.title.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
        }
        let patternTooShort = model.addHandleCreateMatchRule
            && !trimmed.isEmpty
            && trimmed.count < selectedMode.minimumLength

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Picker("App", selection: $model.identityApp) {
                    ForEach(platforms, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Picker("Match", selection: $model.addHandleMatchMode) {
                    ForEach(PersonMatchMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: model.addHandleMatchMode) { _, newMode in
                    if newMode != .exact {
                        model.addHandleCreateMatchRule = true
                    }
                }
                TextField("Handle or address", text: $model.identifier)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if !trimmed.isEmpty && !patternTooShort {
                            model.addIdentity(
                                to: personID,
                                collapseAfter: true,
                                createMatchRule: !ruleExists && model.addHandleCreateMatchRule
                            )
                        }
                    }
                Button("Add") {
                    model.addIdentity(
                        to: personID,
                        collapseAfter: true,
                        createMatchRule: !ruleExists && model.addHandleCreateMatchRule
                    )
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))
                .disabled(!ready || model.busy || trimmed.isEmpty || patternTooShort)
            }

            if ruleExists {
                Label(
                    "Already auto-linking \(model.identityApp) alerts \(selectedMode.sentenceVerb) this text",
                    systemImage: "link"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Toggle(isOn: $model.addHandleCreateMatchRule) {
                    Text(
                        selectedMode == .exact
                            ? "Also auto-link future \(model.identityApp) alerts with this exact title"
                            : "Also auto-link future \(model.identityApp) alerts \(selectedMode.sentenceVerb) this text"
                    )
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.checkbox)

                if patternTooShort {
                    Text("\(selectedMode.displayName) rules need at least \(selectedMode.minimumLength) characters.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}
#endif
