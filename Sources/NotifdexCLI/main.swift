import Foundation
import NotifdexCore

struct CLIMetadata: Codable {
    let name: String
    let contractVersion: Int
    let readOnly: Bool
    let databasePath: String
    let settingsPath: String
    let schemaVersion: Int?
    let agentAccessEnabled: Bool
    let capabilities: [String]
}

private func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(value)
    if let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}

private func printUsage() {
    let help = """
    notifdex — bounded, read-only local notification archive CLI

    USAGE:
      notifdex <command> [options]

    COMMANDS:
      metadata              Machine-readable capabilities, DB path, and contract version
      status                Archive counts and sync health (no private message text)
      inbox                 List visible, collapsed notifications (excludes hidden/rule-filtered)
      search <query>        Search visible notifications
      today                 List open follow-ups ordered by due date
      people                List or search people with workspaces and handles

    COMMON OPTIONS:
      --db <path>           Path to capture.db (default: ~/Library/Application Support/Notifdex/capture.db)
      --settings <path>     Path to agent-access.json (default: ~/Library/Application Support/Notifdex/agent-access.json)
      --allow-read          Explicitly authorize an interactive local read when agent-access.json is disabled
      --json                Output deterministic structured JSON
      --limit <N>           Maximum items to return (bounded to 1..200, default: 25)
      --app <name>          Filter by app label (inbox/search)
      --unread | --read     Filter by read state (inbox)
      --flagged | --saved   Filter by flagged or saved state (inbox)
      --workspace <id|name> Filter by workspace UUID or name (inbox/people)
      --since <iso8601>     Filter notifications captured at or after ISO-8601 timestamp or Unix seconds
      --query <text>        Filter people by name (people)
    """
    print(help)
}

private func run() throws -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let command = args.first, command != "-h", command != "--help" else {
        printUsage()
        return 0
    }

    var dbPath = AgentAccessSettingsStore.defaultDatabaseURL().path
    var settingsPath = AgentAccessSettingsStore.defaultURL().path
    var jsonOutput = false
    var allowInteractiveRead = false
    var limit = 25
    var appFilter: String? = nil
    var readFilter: InboxQuery.ReadFilter = .all
    var flaggedOnly = false
    var savedOnly = false
    var workspaceArg: String? = nil
    var sinceArg: Double? = nil
    var queryArg: String? = nil
    var positionals: [String] = []

    var i = 1
    while i < args.count {
        let arg = args[i]
        func nextValue(_ flag: String) throws -> String {
            guard i + 1 < args.count else {
                throw StoreError(description: "Missing value for \(flag)")
            }
            i += 1
            return args[i]
        }
        switch arg {
        case "--db": dbPath = try nextValue("--db")
        case "--settings": settingsPath = try nextValue("--settings")
        case "--json": jsonOutput = true
        case "--allow-read": allowInteractiveRead = true
        case "--limit":
            let raw = try nextValue("--limit")
            guard let parsed = Int(raw), parsed > 0 else {
                throw StoreError(description: "Invalid --limit value: \(raw)")
            }
            limit = min(parsed, 200)
        case "--app": appFilter = try nextValue("--app")
        case "--unread": readFilter = .unread
        case "--read": readFilter = .read
        case "--flagged": flaggedOnly = true
        case "--saved": savedOnly = true
        case "--workspace": workspaceArg = try nextValue("--workspace")
        case "--since":
            let raw = try nextValue("--since")
            guard let parsed = AgentMCPHandler.parseTimestamp(raw) else {
                throw StoreError(description: "Invalid --since timestamp: \(raw)")
            }
            sinceArg = parsed
        case "--query": queryArg = try nextValue("--query")
        case "-h", "--help":
            printUsage()
            return 0
        default:
            if arg.hasPrefix("-") {
                throw StoreError(description: "Unknown option: \(arg)")
            }
            positionals.append(arg)
        }
        i += 1
    }

    let settingsStore = AgentAccessSettingsStore(url: URL(fileURLWithPath: settingsPath))
    var policy = try settingsStore.load()
    if allowInteractiveRead {
        policy.enabled = true
    }

    if command == "metadata" {
        var schemaVersion: Int? = nil
        if let store = try? CaptureStore(readOnlyPath: dbPath) {
            let service = NotifdexReadService(store: store, policy: policy)
            schemaVersion = try? service.statusSnapshot().schemaVersion
        }
        let meta = CLIMetadata(
            name: "notifdex",
            contractVersion: 1,
            readOnly: true,
            databasePath: dbPath,
            settingsPath: settingsPath,
            schemaVersion: schemaVersion,
            agentAccessEnabled: policy.enabled,
            capabilities: ["metadata", "status", "inbox", "search", "today", "people"]
        )
        if jsonOutput {
            try printJSON(meta)
        } else {
            print("notifdex contract=v\(meta.contractVersion) readOnly=true db=\(NotifdexReadService.escapeTerminalText(meta.databasePath)) agentAccess=\(meta.agentAccessEnabled)")
        }
        return 0
    }

    let store = try CaptureStore(readOnlyPath: dbPath)
    let service = NotifdexReadService(store: store, policy: policy)

    if command == "status" {
        let snap = try service.statusSnapshot()
        if jsonOutput {
            try printJSON(snap)
        } else {
            print("schema=v\(snap.schemaVersion) observations=\(snap.observationCount) people=\(snap.peopleCount) workspaces=\(snap.workspaceCount) followUps=\(snap.openFollowUpCount) syncPaired=\(snap.syncPaired) agentAccess=\(snap.agentAccessEnabled)")
        }
        return 0
    }

    guard policy.enabled else {
        fputs("Local Agent Access is disabled in \(settingsPath). Enable it or pass --allow-read for interactive use.\n", stderr)
        return 2
    }

    func resolveWorkspaceID(_ input: String?) throws -> String? {
        guard let input, !input.isEmpty else { return nil }
        let all = try service.workspaces()
        if let exact = all.first(where: { $0.id == input }) { return exact.id }
        if let byName = all.first(where: { $0.name.caseInsensitiveCompare(input) == .orderedSame }) { return byName.id }
        return input
    }

    let resolvedWorkspaceID = try resolveWorkspaceID(workspaceArg)

    switch command {
    case "inbox":
        let scope: AgentReadScope = flaggedOnly
            ? .flagged(app: appFilter)
            : (savedOnly ? .saved(app: appFilter) : .inbox(app: appFilter))
        let paged = try service.queryEvaluated(AgentReadQuery(
            scope: scope,
            readFilter: readFilter,
            workspaceID: resolvedWorkspaceID,
            since: sinceArg,
            limit: limit
        ))
        let dtos = paged.allowed.map(AgentNotificationDTO.make(from:))
        if jsonOutput {
            try printJSON(dtos)
        } else {
            for item in dtos {
                let app = NotifdexReadService.escapeTerminalText(item.app)
                let title = NotifdexReadService.escapeTerminalText(item.title)
                let body = NotifdexReadService.escapeTerminalText(item.body)
                print("[\(item.capturedAtISO)] [\(app)] \(title): \(body)")
            }
        }
        return 0

    case "search":
        let term = (queryArg ?? positionals.joined(separator: " ")).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            throw StoreError(description: "Usage: notifdex search <query>")
        }
        let paged = try service.queryEvaluated(AgentReadQuery(
            scope: .inbox(app: appFilter),
            search: term,
            workspaceID: resolvedWorkspaceID,
            since: sinceArg,
            limit: limit
        ))
        let dtos = paged.allowed.map(AgentNotificationDTO.make(from:))
        if jsonOutput {
            try printJSON(dtos)
        } else {
            for item in dtos {
                let app = NotifdexReadService.escapeTerminalText(item.app)
                let title = NotifdexReadService.escapeTerminalText(item.title)
                let body = NotifdexReadService.escapeTerminalText(item.body)
                print("[\(item.capturedAtISO)] [\(app)] \(title): \(body)")
            }
        }
        return 0

    case "today":
        let paged = try service.queryEvaluated(
            AgentReadQuery(scope: .followUps, order: .oldestFirst, limit: limit)
        )
        let dtos = paged.allowed.map(AgentNotificationDTO.make(from:))
        if jsonOutput {
            try printJSON(dtos)
        } else {
            for item in dtos {
                let app = NotifdexReadService.escapeTerminalText(item.app)
                let title = NotifdexReadService.escapeTerminalText(item.title)
                print("[\(app)] \(title) (due: \(item.dueAt.map { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0)) } ?? "none"))")
            }
        }
        return 0

    case "people":
        let people = try service.people(in: resolvedWorkspaceID)
        let filterText = (queryArg ?? positionals.joined(separator: " ")).trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = filterText.isEmpty ? people : people.filter { $0.name.localizedCaseInsensitiveContains(filterText) }
        let redactHandles = policy.protections.redactContacts
        let dtos: [AgentPersonDTO] = try matched.prefix(limit).map { person in
            let ws = Array(try store.workspaceIDs(for: person.id)).sorted()
            let ids = redactHandles ? [] : try store.identities(for: person.id)
            return AgentPersonDTO(id: person.id, name: person.name, workspaceIDs: ws, identities: ids)
        }
        if jsonOutput {
            try printJSON(dtos)
        } else {
            for person in dtos {
                let name = NotifdexReadService.escapeTerminalText(person.name)
                let handles = person.identities.map { "\(NotifdexReadService.escapeTerminalText($0.platform)):\(NotifdexReadService.escapeTerminalText($0.identifier))" }.joined(separator: ", ")
                print("\(name)\(handles.isEmpty ? "" : " (\(handles))")")
            }
        }
        return 0

    default:
        throw StoreError(description: "Unknown command: \(command)")
    }
}

do {
    exit(try run())
} catch {
    fputs("notifdex error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
