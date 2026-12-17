#if os(macOS)
import NotifdexCore
import SwiftUI

/// Compact pointer in Settings → Agents that links directly to the unified Agents workspace
/// (where per-app fields, redaction rules, live "What AI can see / Blocked" preview, and Query log live).
/// Persists strictly to `agent-access.json` (`0600`) via `AgentAccessSettingsStore`.
@MainActor
struct LocalAgentAccessView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Manage which apps AI assistants can read, per-app field visibility (Title, Subtitle, Body), local 2FA/banking redaction rules, live preview, and MCP query history in the Agents workspace.")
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
                        if enabled, updated.allowedApps == nil {
                            updated.allowedApps = []
                        }
                        model.requestAgentAccessChange(
                            updated,
                            title: enabled ? "Enable Local AI / MCP Access?" : "Disable Local AI / MCP Access"
                        )
                    }
                ))
                .toggleStyle(.switch)
                .padding(14)
            }
            .notifdexSurface(.card)

            HStack(spacing: 8) {
                Button("Open Agents Workspace") {
                    model.openAgentsWorkspace()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .prominent))

                Button("Open Privacy") {
                    model.openPrivacyWorkspace()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))

                Button("Copy MCP Config") {
                    model.copyAgentMCPConfig()
                }
                .buttonStyle(NotifdexGlassButtonStyle(emphasis: .subtle))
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
}
#endif
