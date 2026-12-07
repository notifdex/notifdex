import Foundation

/// Structured, prompt-injection-aware JSON payload for a single collapsed notification item.
public struct AgentNotificationDTO: Codable, Equatable, Sendable {
    public let id: Int64
    public let observationIDs: [Int64]
    public let app: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let capturedAt: Double
    public let capturedAtISO: String
    public let isRead: Bool
    public let isFlagged: Bool
    public let saved: Bool
    public let dueAt: Double?
    public let done: Bool
    public let personID: String?
    public let personName: String?
    public let provenanceBadges: [String]
    public let channels: [String]
    public let untrustedNotificationContent: Bool

    public init(from item: HybridInboxItem) {
        let entry = item.primary
        self.id = entry.id
        self.observationIDs = item.observationIDs
        self.app = entry.app
        self.title = entry.title
        self.subtitle = entry.subtitle
        self.body = entry.body
        self.capturedAt = entry.capturedAt
        self.capturedAtISO = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: entry.capturedAt))
        self.isRead = entry.isRead
        self.isFlagged = entry.isFlagged
        self.saved = entry.saved
        self.dueAt = entry.dueAt
        self.done = entry.done
        self.personID = entry.personID
        self.personName = entry.personName.isEmpty ? nil : entry.personName
        self.provenanceBadges = item.provenanceBadges
        self.channels = item.channels.map(\.rawValue)
        self.untrustedNotificationContent = true
    }
}

public struct AgentPersonDTO: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let workspaceIDs: [String]
    public let identities: [PersonIdentity]

    public init(id: String, name: String, workspaceIDs: [String], identities: [PersonIdentity]) {
        self.id = id
        self.name = name
        self.workspaceIDs = workspaceIDs
        self.identities = identities
    }
}

/// Pure, zero-dependency JSON-RPC 2.0 MCP server handler for `notifdex-mcp`.
/// Operates strictly through `NotifdexReadService` (read-only SQLite + opt-in policy).
public final class AgentMCPHandler {
    public static let protocolVersion = "2024-11-05"
    public static let serverName = "notifdex-mcp"
    public static let serverVersion = "0.1.0"

    private let readService: NotifdexReadService

    public init(readService: NotifdexReadService) {
        self.readService = readService
    }

    /// Processes a single JSON-RPC 2.0 request line and returns a JSON-encoded response,
    /// or `nil` for JSON-RPC notifications (no `id` field).
    public func handleMessageData(_ data: Data) -> Data? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encodeJSON(errorResponse(id: NSNull(), code: -32700, message: "Parse error"))
        }
        guard let method = obj["method"] as? String else {
            if let id = obj["id"] {
                return encodeJSON(errorResponse(id: id, code: -32600, message: "Invalid Request"))
            }
            return nil
        }
        let id = obj["id"]
        let params = obj["params"] as? [String: Any] ?? [:]

        // Notifications have no `id` and expect no reply.
        guard let requestID = id else {
            return nil
        }

        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": Self.protocolVersion,
                "capabilities": [
                    "tools": [:] as [String: Any]
                ],
                "serverInfo": [
                    "name": Self.serverName,
                    "version": Self.serverVersion
                ]
            ]
            return encodeJSON(successResponse(id: requestID, result: result))

        case "ping":
            return encodeJSON(successResponse(id: requestID, result: [:] as [String: Any]))

        case "tools/list":
            return encodeJSON(successResponse(id: requestID, result: ["tools": Self.toolDefinitions]))

        case "tools/call":
            guard let toolName = params["name"] as? String else {
                return encodeJSON(errorResponse(id: requestID, code: -32602, message: "Missing tool name"))
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            let toolResult = callTool(name: toolName, arguments: args)
            return encodeJSON(successResponse(id: requestID, result: toolResult))

        default:
            return encodeJSON(errorResponse(id: requestID, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        do {
            if name == "get_status" {
                let status = try readService.statusSnapshot()
                let jsonText = try encodeEncodableToString(status)
                return toolTextResult(jsonText, isError: false)
            }

            guard readService.policy.enabled else {
                return toolTextResult(
                    "Local Agent Access is disabled in Notifdex. Enable it in agent-access.json ({\"enabled\": true}) to allow read-only queries.",
                    isError: true
                )
            }

            switch name {
            case "list_notifications":
                let scopeRaw = (arguments["scope"] as? String)?.lowercased() ?? "inbox"
                let app = arguments["app"] as? String
                let readRaw = (arguments["read_filter"] as? String)?.lowercased() ?? "all"
                let workspaceID = arguments["workspace_id"] as? String
                let since = Self.parseTimestamp(arguments["since"])
                let limit = (arguments["limit"] as? Int) ?? 25

                let scope: AgentReadScope = switch scopeRaw {
                case "flagged": .flagged(app: app)
                case "saved": .saved(app: app)
                case "followups", "today": .followUps
                default: .inbox(app: app)
                }
                let readFilter: InboxQuery.ReadFilter = switch readRaw {
                case "unread": .unread
                case "read": .read
                default: .all
                }

                let items = try readService.query(AgentReadQuery(
                    scope: scope,
                    readFilter: readFilter,
                    workspaceID: workspaceID,
                    since: since,
                    order: scopeRaw == "followups" || scopeRaw == "today" ? .oldestFirst : .newestFirst,
                    limit: limit
                ))
                let dtos = items.map(AgentNotificationDTO.init(from:))
                return toolTextResult(try encodeEncodableToString(dtos), isError: false)

            case "search_notifications":
                guard let queryText = arguments["query"] as? String,
                      !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return toolTextResult("Missing non-empty 'query' argument.", isError: true)
                }
                let app = arguments["app"] as? String
                let limit = (arguments["limit"] as? Int) ?? 25
                let items = try readService.query(AgentReadQuery(
                    scope: .inbox(app: app),
                    search: queryText,
                    limit: limit
                ))
                let dtos = items.map(AgentNotificationDTO.init(from:))
                return toolTextResult(try encodeEncodableToString(dtos), isError: false)

            case "list_today_followups":
                let limit = (arguments["limit"] as? Int) ?? 25
                let items = try readService.followUps(limit: limit)
                let dtos = items.map(AgentNotificationDTO.init(from:))
                return toolTextResult(try encodeEncodableToString(dtos), isError: false)

            case "search_people":
                let queryText = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let workspaceID = arguments["workspace_id"] as? String
                let people = try readService.people(in: workspaceID)
                let matched = queryText.isEmpty
                    ? people
                    : people.filter { $0.name.localizedCaseInsensitiveContains(queryText) }
                let dtos: [AgentPersonDTO] = try matched.prefix(50).map { person in
                    let ws = Array(try readService.store.workspaceIDs(for: person.id)).sorted()
                    let ids = try readService.store.identities(for: person.id)
                    return AgentPersonDTO(id: person.id, name: person.name, workspaceIDs: ws, identities: ids)
                }
                return toolTextResult(try encodeEncodableToString(dtos), isError: false)

            default:
                return toolTextResult("Unknown tool: \(name)", isError: true)
            }
        } catch {
            return toolTextResult("Notifdex read error: \(error.localizedDescription)", isError: true)
        }
    }

    public static func parseTimestamp(_ value: Any?) -> Double? {
        if let num = value as? Double { return num }
        if let num = value as? Int { return Double(num) }
        if let str = value as? String {
            if let asDouble = Double(str) { return asDouble }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: str) { return date.timeIntervalSince1970 }
            let basic = ISO8601DateFormatter()
            if let date = basic.date(from: str) { return date.timeIntervalSince1970 }
        }
        return nil
    }

    private func toolTextResult(_ text: String, isError: Bool) -> [String: Any] {
        [
            "content": [
                ["type": "text", "text": text]
            ],
            "isError": isError
        ]
    }

    private func encodeEncodableToString<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    private func successResponse(id: Any, result: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func encodeJSON(_ obj: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }

    public static let toolDefinitions: [[String: Any]] = [
        [
            "name": "get_status",
            "description": "Return non-sensitive Notifdex archive status, schema version, sync pairing state, and counts without exposing private message text.",
            "inputSchema": [
                "type": "object",
                "properties": [:] as [String: Any],
                "additionalProperties": false
            ]
        ],
        [
            "name": "list_notifications",
            "description": "List bounded, cross-device-collapsed notifications from Notifdex. Strictly excludes hidden alerts and hide-rule matches.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "scope": ["type": "string", "enum": ["inbox", "flagged", "saved", "followups"]],
                    "app": ["type": "string", "description": "Optional app label filter (e.g., Messages, Mail, X, Slack)."],
                    "read_filter": ["type": "string", "enum": ["all", "unread", "read"]],
                    "workspace_id": ["type": "string", "description": "Optional workspace UUID filter."],
                    "since": ["type": "string", "description": "Optional ISO-8601 timestamp or Unix seconds lower bound."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200]
                ],
                "additionalProperties": false
            ]
        ],
        [
            "name": "search_notifications",
            "description": "Search visible Notifdex notifications by text across app, title, subtitle, body, and linked person name. Excludes hidden alerts.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Non-empty search query."],
                    "app": ["type": "string", "description": "Optional app label filter."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200]
                ],
                "required": ["query"],
                "additionalProperties": false
            ]
        ],
        [
            "name": "list_today_followups",
            "description": "List scheduled open follow-ups ordered by due date. Excludes hidden alerts and collapses cross-device duplicates.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "minimum": 1, "maximum": 200]
                ],
                "additionalProperties": false
            ]
        ],
        [
            "name": "search_people",
            "description": "Search people in Notifdex along with their workspace memberships and linked handles/identities.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Optional name substring filter."],
                    "workspace_id": ["type": "string", "description": "Optional workspace UUID filter."]
                ],
                "additionalProperties": false
            ]
        ]
    ]
}
