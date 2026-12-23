import Foundation

public struct InboxQuery: Equatable {
    public enum Scope: Equatable {
        case inbox(app: String?, saved: Bool)
        case flagged(app: String?)
        case hidden(app: String?)
        case person(String)
        case followUps
    }

    public enum ReadFilter: Hashable, Sendable {
        case all, unread, read
    }

    public enum Order: String, Hashable, Sendable {
        case newestFirst, oldestFirst
    }

    public var scope: Scope
    public var search: String
    public var limit: Int

    public var readFilter: ReadFilter
    public var order: Order
    public var workspaceID: String?

    public init(scope: Scope = .inbox(app: nil, saved: false), search: String = "", limit: Int = 50,
                readFilter: ReadFilter = .all, order: Order? = nil, workspaceID: String? = nil) {
        self.scope = scope
        self.search = search
        self.limit = limit
        self.readFilter = readFilter
        if let order {
            self.order = order
        } else if case .followUps = scope {
            self.order = .oldestFirst
        } else {
            self.order = .newestFirst
        }
        self.workspaceID = workspaceID
    }
}

public struct InboxEntry: Identifiable, Equatable {
    public let id: Int64
    public let app: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let capturedAt: Double
    public let saved: Bool
    public let dueAt: Double?
    public let done: Bool
    public let personID: String?
    public let personName: String
    public let subject: String
    public let individuallyHidden: Bool
    public let titleFiltered: Bool
    public let bodyFiltered: Bool
    public let appFiltered: Bool
    public let customRuleFiltered: Bool
    public var filtered: Bool { titleFiltered || bodyFiltered || appFiltered || customRuleFiltered }
    public let isRead: Bool
    public let isFlagged: Bool
    public let personRuleID: String?

    public init(
        id: Int64,
        app: String,
        title: String,
        subtitle: String,
        body: String,
        capturedAt: Double,
        saved: Bool,
        dueAt: Double?,
        done: Bool,
        personID: String?,
        personName: String,
        subject: String,
        individuallyHidden: Bool,
        titleFiltered: Bool,
        bodyFiltered: Bool,
        appFiltered: Bool = false,
        customRuleFiltered: Bool = false,
        isRead: Bool,
        isFlagged: Bool,
        personRuleID: String?
    ) {
        self.id = id
        self.app = app
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.capturedAt = capturedAt
        self.saved = saved
        self.dueAt = dueAt
        self.done = done
        self.personID = personID
        self.personName = personName
        self.subject = subject
        self.individuallyHidden = individuallyHidden
        self.titleFiltered = titleFiltered
        self.bodyFiltered = bodyFiltered
        self.appFiltered = appFiltered
        self.customRuleFiltered = customRuleFiltered
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.personRuleID = personRuleID
    }
}

public struct PersonNote: Identifiable {
    public let id: String
    public let title: String
    public let body: String
    public let createdAt: Double
    public let updatedAt: Double
}

public struct NoteFolder: Identifiable {
    public let id: String
    public let name: String
}

public struct PersonalNote: Identifiable {
    public let id: String
    public let folderID: String?
    public let title: String
    public let body: String
    public let createdAt: Double
    public let updatedAt: Double
}

public struct WorkspaceRecord: Identifiable, Equatable {
    public let id: String
    public let name: String
}

public struct PersonRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let source: PersonSource
    public let sourceOrigin: String

    public init(
        id: String,
        name: String,
        source: PersonSource = .manual,
        sourceOrigin: String = ""
    ) {
        self.id = id
        self.name = name
        self.source = source
        self.sourceOrigin = sourceOrigin
    }

    public var isAppleContact: Bool { source == .appleContacts }
}

public struct PersonIdentity: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let platform: String
    public let identifier: String

    public init(id: String, platform: String, identifier: String) {
        self.id = id
        self.platform = platform
        self.identifier = identifier
    }
}


public struct InboxRuleMatch: Hashable, Sendable {
    public enum Field: String, CaseIterable, Identifiable, Codable, Sendable {
        case title, body, app
        public var id: String { rawValue }

        public var displayLabel: String {
            switch self {
            case .title: "Title"
            case .body: "Body"
            case .app: "All from app"
            }
        }
    }

    public let app: String
    public let field: Field
    public let text: String

    public init(app: String, field: Field, text: String) {
        self.app = app
        self.field = field
        self.text = field == .app ? app : text
    }

    /// Deterministic cross-device identifier for deduplicating rules and tombstones.
    public var canonicalSyncKey: String {
        "\(app)\u{001F}\(field.rawValue)\u{001F}\(text)"
    }

    public static func == (lhs: InboxRuleMatch, rhs: InboxRuleMatch) -> Bool {
        lhs.field == rhs.field && lhs.app.utf8.elementsEqual(rhs.app.utf8)
            && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

public struct InboxFilter: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let match: InboxRuleMatch
    public let enabled: Bool
    public let updatedAt: Double
    public var app: String { match.app }
    public var subject: String { match.text }

    public init(id: Int64, match: InboxRuleMatch, enabled: Bool = true, updatedAt: Double = 0) {
        self.id = id
        self.match = match
        self.enabled = enabled
        self.updatedAt = updatedAt
    }
}


/// Static destinations keep notification text out of the URL we open.
public enum InboxDestination {
    public static func webURL(for app: String) -> URL? {
        let address: String
        switch app {
        case "X": address = "https://x.com/messages"
        case "Gmail": address = "https://mail.google.com/"
        case "WhatsApp": address = "https://web.whatsapp.com/"
        case "Discord": address = "https://discord.com/channels/@me"
        case "Slack": address = "https://app.slack.com/"
        case "LinkedIn": address = "https://www.linkedin.com/messaging/"
        default: return nil
        }
        return URL(string: address)
    }

    public static func nativeURL(for app: String) -> URL? {
        app == "WhatsApp" ? URL(string: "whatsapp://") : nil
    }

    public static func bundleIdentifier(for app: String) -> String? {
        switch app {
        case "Messages": "com.apple.MobileSMS"
        default: nil
        }
    }

    public static func canOpen(_ app: String) -> Bool {
        bundleIdentifier(for: app) != nil || nativeURL(for: app) != nil || webURL(for: app) != nil
    }
}


public enum PersonMatchMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case exact = "exact"
    case startsWith = "starts_with"
    case endsWith = "ends_with"
    case contains = "contains"

    public static let minimumSubstringLength = 3

    public var displayName: String {
        switch self {
        case .exact: return "Exact"
        case .startsWith: return "Starts with"
        case .endsWith: return "Ends with"
        case .contains: return "Contains"
        }
    }

    public var sentenceVerb: String {
        switch self {
        case .exact: return "matching"
        case .startsWith: return "starting with"
        case .endsWith: return "ending with"
        case .contains: return "containing"
        }
    }

    public var minimumLength: Int {
        self == .exact ? 1 : Self.minimumSubstringLength
    }
}

public struct PersonMatchPreview: Identifiable {
    public var id: Int64 { observationID }
    public let observationID: Int64
    public let app: String
    public let title: String
    public let personID: String
    public let personName: String
    public let existingCount: Int
}

public struct PersonMatchRule: Identifiable, Equatable, Sendable {
    public let id: String
    public let app: String
    public let title: String
    public let matchMode: PersonMatchMode
    public let hasConflict: Bool

    public init(
        id: String,
        app: String,
        title: String,
        matchMode: PersonMatchMode = .exact,
        hasConflict: Bool
    ) {
        self.id = id
        self.app = app
        self.title = title
        self.matchMode = matchMode
        self.hasConflict = hasConflict
    }
}
