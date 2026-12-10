#if os(macOS)
import NotifdexCore
import SwiftUI

/// Opt-in configuration panel for local AI agent integrations (`notifdex` CLI & `notifdex-mcp`).
/// Persists strictly to `agent-access.json` (`0600`) via `AgentAccessSettingsStore`.
@MainActor
struct LocalAgentAccessView: View {
    @ObservedObject var model: AppModel

    private static let limitOptions = [10, 25, 50, 100, 200]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Allow local AI agents (OpenClaw, Hermes Agent, Claude Code, Cursor) to run bounded, read-only queries over notifdex-mcp or the notifdex CLI. Hidden alerts and Hide Rules are always excluded.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 0) {
                Toggle("Enable read-only local agent access", isOn: Binding(
                    get: { model.agentAccessPolicy.enabled },
                    set: { enabled in
                        var updated = model.agentAccessPolicy
                        updated.enabled = enabled
                        model.updateAgentAccess(updated)
                    }
                ))
                .toggleStyle(.switch)
                .padding(14)

                if model.agentAccessPolicy.enabled {
                    Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)

                    LabeledContent("Max results per query") {
                        Picker("Max results", selection: Binding(
                            get: { model.agentAccessPolicy.maxLimit },
                            set: { limit in
                                var updated = model.agentAccessPolicy
                                updated.maxLimit = limit
                                model.updateAgentAccess(updated)
                            }
                        )) {
                            ForEach(Self.limitOptions, id: \.self) { count in
                                Text("\(count)").tag(count)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 90)
                    }
                    .padding(14)

                    Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)

                    appScopeSection
                        .padding(14)

                    if !model.agentAccessWorkspaces.isEmpty {
                        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 0.5)
                        workspaceScopeSection
                            .padding(14)
                    }
                }
            }
            .notifdexSurface(.card)

            if model.agentAccessPolicy.enabled {
                HStack(spacing: 8) {
                    Button("Copy MCP Config") {
                        model.copyAgentMCPConfig()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))

                    Button("Copy CLI Test") {
                        model.copyAgentCLICommand()
                    }
                    .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
                }
            }

            if let message = model.agentAccessStatusMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.agentAccessError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var appScopeSection: some View {
        let configuredApps = model.state.settings?.apps.map(\.name) ?? []
        let restricted = model.agentAccessPolicy.allowedApps != nil
        return VStack(alignment: .leading, spacing: 6) {
            Toggle("Restrict readable apps", isOn: Binding(
                get: { restricted },
                set: { shouldRestrict in
                    var updated = model.agentAccessPolicy
                    if shouldRestrict {
                        let enabledNames = model.state.settings?.apps.filter(\.enabled).map(\.name) ?? []
                        updated.allowedApps = Set(enabledNames)
                    } else {
                        updated.allowedApps = nil
                    }
                    model.updateAgentAccess(updated)
                }
            ))
            .toggleStyle(.checkbox)

            if restricted, !configuredApps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(configuredApps, id: \.self) { appName in
                        Toggle(appName, isOn: Binding(
                            get: { model.agentAccessPolicy.allowedApps?.contains(appName) ?? false },
                            set: { included in
                                var updated = model.agentAccessPolicy
                                var current = updated.allowedApps ?? []
                                if included {
                                    current.insert(appName)
                                } else {
                                    current.remove(appName)
                                }
                                updated.allowedApps = current
                                model.updateAgentAccess(updated)
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.callout)
                    }
                }
                .padding(.leading, 18)
            }
        }
    }

    private var workspaceScopeSection: some View {
        let restricted = model.agentAccessPolicy.allowedWorkspaceIDs != nil
        return VStack(alignment: .leading, spacing: 6) {
            Toggle("Restrict readable workspaces", isOn: Binding(
                get: { restricted },
                set: { shouldRestrict in
                    var updated = model.agentAccessPolicy
                    updated.allowedWorkspaceIDs = shouldRestrict
                        ? Set(model.agentAccessWorkspaces.map(\.id))
                        : nil
                    model.updateAgentAccess(updated)
                }
            ))
            .toggleStyle(.checkbox)

            if restricted {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.agentAccessWorkspaces) { ws in
                        Toggle(ws.name, isOn: Binding(
                            get: { model.agentAccessPolicy.allowedWorkspaceIDs?.contains(ws.id) ?? false },
                            set: { included in
                                var updated = model.agentAccessPolicy
                                var current = updated.allowedWorkspaceIDs ?? []
                                if included {
                                    current.insert(ws.id)
                                } else {
                                    current.remove(ws.id)
                                }
                                updated.allowedWorkspaceIDs = current
                                model.updateAgentAccess(updated)
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .font(.callout)
                    }
                }
                .padding(.leading, 18)
            }
        }
    }
}
#endif
