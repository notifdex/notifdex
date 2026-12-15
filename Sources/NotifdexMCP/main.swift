import Foundation
import NotifdexCore

private func runMCPServer() throws {
    var dbPath = AgentAccessSettingsStore.defaultDatabaseURL().path
    var settingsPath = AgentAccessSettingsStore.defaultURL().path
    var auditDbPath = AgentAccessSettingsStore.defaultAuditDatabaseURL().path

    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--db" where i + 1 < args.count:
            i += 1
            dbPath = args[i]
        case "--settings" where i + 1 < args.count:
            i += 1
            settingsPath = args[i]
        case "--audit-db" where i + 1 < args.count:
            i += 1
            auditDbPath = args[i]
        default:
            break
        }
        i += 1
    }

    let settingsStore = AgentAccessSettingsStore(url: URL(fileURLWithPath: settingsPath))
    let store = try CaptureStore(readOnlyPath: dbPath, busyTimeoutMs: 5000)
    let auditStore = try? MCPAuditStore(path: auditDbPath)

    // Keep one handler across the stdio session so `clientInfo.name` from `initialize` persists,
    // while reloading `agent-access.json` on every request so policy changes apply immediately.
    let handler = AgentMCPHandler(
        store: store,
        policyProvider: {
            (try? settingsStore.load()) ?? AgentReadPolicy.defaultSecure(enabled: false)
        },
        auditStore: auditStore
    )

    while let line = readLine(strippingNewline: true) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
        if let responseData = handler.handleMessageData(data),
           let responseText = String(data: responseData, encoding: .utf8) {
            print(responseText)
            fflush(stdout)
        }
    }
}

do {
    try runMCPServer()
} catch {
    fputs("notifdex-mcp error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
