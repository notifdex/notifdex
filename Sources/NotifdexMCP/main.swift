import Foundation
import NotifdexCore

private func runMCPServer() throws {
    var dbPath = AgentAccessSettingsStore.defaultDatabaseURL().path
    var settingsPath = AgentAccessSettingsStore.defaultURL().path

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
        default:
            break
        }
        i += 1
    }

    let settingsStore = AgentAccessSettingsStore(url: URL(fileURLWithPath: settingsPath))
    let store = try CaptureStore(readOnlyPath: dbPath, busyTimeoutMs: 5000)

    while let line = readLine(strippingNewline: true) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
        // Reload agent-access.json per request so toggling policy in Notifdex takes effect immediately.
        let policy = (try? settingsStore.load()) ?? AgentReadPolicy(enabled: false)
        let handler = AgentMCPHandler(readService: NotifdexReadService(store: store, policy: policy))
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
