import Foundation

public enum CaptureChannel: String, Codable, Sendable, Equatable {
    case iosShortcuts = "ios_shortcuts"
    case manualTest = "manual_test"

    public var displayLabel: String {
        switch self {
        case .iosShortcuts: "iOS Shortcuts"
        case .manualTest: "Simulated Test"
        }
    }
}

public enum NotificationOrigin: String, Codable, Sendable, Equatable {
    case iphone
    case mac
    case unknown

    public var displayLabel: String {
        switch self {
        case .iphone: "iPhone"
        case .mac: "Mac"
        case .unknown: "Unknown"
        }
    }
}

public struct IncomingNotificationPayload: Equatable, Sendable {
    public var app: String
    public var title: String?
    public var subtitle: String?
    public var body: String?
    public var receivedAt: Date
    public var channel: CaptureChannel
    public var sourceMetadata: [String: String]

    public init(
        app: String,
        title: String? = nil,
        subtitle: String? = nil,
        body: String? = nil,
        receivedAt: Date = Date(),
        channel: CaptureChannel = .iosShortcuts,
        sourceMetadata: [String: String] = [:]
    ) {
        self.app = app
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.receivedAt = receivedAt
        self.channel = channel
        self.sourceMetadata = sourceMetadata
    }
}

public struct NormalizedNotification: Equatable, Sendable {
    public var appLabel: String
    public var title: String
    public var subtitle: String
    public var body: String
    public var dedupKey: String
    public var capturedAt: Double
    public var channel: CaptureChannel
    public var origin: NotificationOrigin
    public var metadataJSON: String

    public init(
        appLabel: String,
        title: String,
        subtitle: String,
        body: String,
        dedupKey: String,
        capturedAt: Double,
        channel: CaptureChannel,
        origin: NotificationOrigin,
        metadataJSON: String
    ) {
        self.appLabel = appLabel
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.dedupKey = dedupKey
        self.capturedAt = capturedAt
        self.channel = channel
        self.origin = origin
        self.metadataJSON = metadataJSON
    }
}

public struct CapturedNotification: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let captureUUID: String
    public let sourceID: String
    public let sourceEventID: String
    public let captureChannel: CaptureChannel
    public let origin: NotificationOrigin
    public let appLabel: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let capturedAt: Double
    public let deviceID: String
    public let metadataJSON: String

    public init(
        id: Int64,
        captureUUID: String,
        sourceID: String,
        sourceEventID: String,
        captureChannel: CaptureChannel,
        origin: NotificationOrigin,
        appLabel: String,
        title: String,
        subtitle: String,
        body: String,
        capturedAt: Double,
        deviceID: String,
        metadataJSON: String
    ) {
        self.id = id
        self.captureUUID = captureUUID
        self.sourceID = sourceID
        self.sourceEventID = sourceEventID
        self.captureChannel = captureChannel
        self.origin = origin
        self.appLabel = appLabel
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.capturedAt = capturedAt
        self.deviceID = deviceID
        self.metadataJSON = metadataJSON
    }

    public var capturedDate: Date {
        Date(timeIntervalSince1970: capturedAt)
    }

    public var displayTitle: String {
        if !title.isEmpty { return title }
        if !subtitle.isEmpty { return subtitle }
        return appLabel
    }

    public var displayPreview: String {
        if !body.isEmpty { return body }
        if !subtitle.isEmpty && subtitle != displayTitle { return subtitle }
        return "No message body exposed"
    }
}

public enum CaptureSkipReason: Equatable, Sendable {
    case capturePaused
    case appDisabled(String)
    case appNotConfigured(String)
    case emptyPayload

    public var message: String {
        switch self {
        case .capturePaused:
            "Capture is paused in Notifdex."
        case .appDisabled(let app):
            "\(app) capture is turned off in Notifdex."
        case .appNotConfigured(let app):
            "\(app) is not enabled in Notifdex. Add it in Capture to save its alerts."
        case .emptyPayload:
            "Notification had no app name or content to capture."
        }
    }
}

public enum CaptureOutcome: Equatable, Sendable {
    case captured(CapturedNotification)
    case duplicate(CapturedNotification)
    case skipped(CaptureSkipReason)
    case queued(appLabel: String)

    public var summaryMessage: String {
        switch self {
        case .captured(let item):
            "Captured \(item.appLabel) notification."
        case .duplicate(let item):
            "Already captured this \(item.appLabel) notification."
        case .skipped(let reason):
            reason.message
        case .queued(let appLabel):
            appLabel.isEmpty
                ? "Queued notification for delivery."
                : "Queued \(appLabel) notification for delivery."
        }
    }
}

public struct CaptureAppConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var labels: [String]
    public var enabled: Bool
    public var isBuiltIn: Bool

    public init(id: String, name: String, labels: [String], enabled: Bool = true, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.labels = labels
        self.enabled = enabled
        self.isBuiltIn = isBuiltIn
    }

    public func matches(appLabel: String) -> Bool {
        let normalized = CaptureNormalizer.normalizeAppLabel(appLabel).lowercased()
        return labels.contains { CaptureNormalizer.normalizeAppLabel($0).lowercased() == normalized }
            || CaptureNormalizer.normalizeAppLabel(name).lowercased() == normalized
    }
}

public enum AppAutomationStatus: Equatable, Sendable {
    case active(lastCapturedAt: Double, count: Int)
    case awaitingShortcut
    case paused(count: Int)
}

public struct SkippedAppSuggestion: Identifiable, Equatable, Sendable {
    public var id: String { existingAppID ?? CaptureNormalizer.normalizeAppLabel(appLabel).lowercased() }
    public let appLabel: String
    public let skippedCount: Int
    public let lastSkippedAt: Double
    public let existingAppID: String?

    public init(appLabel: String, skippedCount: Int, lastSkippedAt: Double, existingAppID: String?) {
        self.appLabel = appLabel
        self.skippedCount = skippedCount
        self.lastSkippedAt = lastSkippedAt
        self.existingAppID = existingAppID
    }

    public var isConfiguredInCatalog: Bool { existingAppID != nil }
}

public struct CaptureSettingsState: Codable, Equatable, Sendable {
    public var deviceID: String
    public var sourceID: String
    public var paused: Bool
    public var apps: [CaptureAppConfig]
    public var verifiedAppLabels: [String]
    public var dismissedSkippedAppLabels: [String]

    enum CodingKeys: String, CodingKey {
        case deviceID
        case sourceID
        case paused
        case apps
        case verifiedAppLabels
        case dismissedSkippedAppLabels
    }

    public init(
        deviceID: String,
        sourceID: String? = nil,
        paused: Bool = false,
        apps: [CaptureAppConfig] = CaptureSettingsState.defaultApps,
        verifiedAppLabels: [String] = [],
        dismissedSkippedAppLabels: [String] = []
    ) {
        self.deviceID = deviceID
        self.sourceID = sourceID ?? "\(deviceID):ios_shortcuts"
        self.paused = paused
        self.apps = apps
        self.verifiedAppLabels = verifiedAppLabels
        self.dismissedSkippedAppLabels = dismissedSkippedAppLabels
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let deviceID = try container.decode(String.self, forKey: .deviceID)
        self.deviceID = deviceID
        self.sourceID = try container.decodeIfPresent(String.self, forKey: .sourceID) ?? "\(deviceID):ios_shortcuts"
        self.paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        self.apps = try container.decodeIfPresent([CaptureAppConfig].self, forKey: .apps) ?? CaptureSettingsState.defaultApps
        self.verifiedAppLabels = try container.decodeIfPresent([String].self, forKey: .verifiedAppLabels) ?? []
        self.dismissedSkippedAppLabels = try container.decodeIfPresent([String].self, forKey: .dismissedSkippedAppLabels) ?? []
    }

    public static let defaultApps: [CaptureAppConfig] = [
        CaptureAppConfig(id: "mail", name: "Mail", labels: ["Mail"], enabled: true, isBuiltIn: true),
        CaptureAppConfig(id: "messages", name: "Messages", labels: ["Messages"], enabled: true, isBuiltIn: true),
        CaptureAppConfig(id: "phone", name: "Phone", labels: ["Phone"], enabled: true, isBuiltIn: true)
    ]

    public func appConfig(for appLabel: String) -> CaptureAppConfig? {
        apps.first(where: { $0.matches(appLabel: appLabel) })
    }

    public func isAppEnabled(_ appLabel: String) -> Bool {
        appConfig(for: appLabel)?.enabled ?? false
    }

    public func isVerified(app: CaptureAppConfig) -> Bool {
        verifiedAppLabels.contains { app.matches(appLabel: $0) }
    }

    public func isSkippedAppDismissed(_ appLabel: String) -> Bool {
        let normalized = CaptureNormalizer.normalizeAppLabel(appLabel)
        guard !normalized.isEmpty else { return false }
        if let matched = appConfig(for: normalized) {
            return dismissedSkippedAppLabels.contains { matched.matches(appLabel: $0) }
        }
        return dismissedSkippedAppLabels.contains {
            CaptureNormalizer.normalizeAppLabel($0).caseInsensitiveCompare(normalized) == .orderedSame
        }
    }

    public func skippedAppSuggestions(from logs: [IntentExecutionLogEntry]) -> [SkippedAppSuggestion] {
        struct Accumulator {
            var appLabel: String
            var count: Int
            var lastTimestamp: Double
            var existingAppID: String?
        }

        var grouped: [String: Accumulator] = [:]
        for entry in logs where entry.outcome == "skipped" {
            if entry.detail == CaptureSkipReason.capturePaused.message
                || entry.detail == CaptureSkipReason.emptyPayload.message {
                continue
            }
            let normalized = CaptureNormalizer.normalizeAppLabel(entry.appLabel)
            guard !normalized.isEmpty, normalized != "(empty)" else { continue }
            guard !isAppEnabled(normalized), !isSkippedAppDismissed(normalized) else { continue }

            let matched = appConfig(for: normalized)
            let displayLabel = matched?.name ?? normalized
            let key = matched?.id ?? normalized.lowercased()

            if var existing = grouped[key] {
                existing.count += 1
                existing.lastTimestamp = max(existing.lastTimestamp, entry.timestamp)
                grouped[key] = existing
            } else {
                grouped[key] = Accumulator(
                    appLabel: displayLabel,
                    count: 1,
                    lastTimestamp: entry.timestamp,
                    existingAppID: matched?.id
                )
            }
        }

        return grouped.values
            .map {
                SkippedAppSuggestion(
                    appLabel: $0.appLabel,
                    skippedCount: $0.count,
                    lastSkippedAt: $0.lastTimestamp,
                    existingAppID: $0.existingAppID
                )
            }
            .sorted { lhs, rhs in
                if lhs.lastSkippedAt != rhs.lastSkippedAt {
                    return lhs.lastSkippedAt > rhs.lastSkippedAt
                }
                return lhs.appLabel.localizedCaseInsensitiveCompare(rhs.appLabel) == .orderedAscending
            }
    }
}

public struct IntentExecutionLogEntry: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let timestamp: Double
    public let appLabel: String
    public let outcome: String
    public let detail: String

    public init(id: Int64, timestamp: Double, appLabel: String, outcome: String, detail: String) {
        self.id = id
        self.timestamp = timestamp
        self.appLabel = appLabel
        self.outcome = outcome
        self.detail = detail
    }

    public var date: Date {
        Date(timeIntervalSince1970: timestamp)
    }
}

public struct CaptureStats: Equatable, Sendable {
    public let totalCount: Int
    public let lastCapturedAt: Double?
    public let countByApp: [String: Int]
    public let lastCapturedByApp: [String: Double]

    public init(
        totalCount: Int = 0,
        lastCapturedAt: Double? = nil,
        countByApp: [String: Int] = [:],
        lastCapturedByApp: [String: Double] = [:]
    ) {
        self.totalCount = totalCount
        self.lastCapturedAt = lastCapturedAt
        self.countByApp = countByApp
        self.lastCapturedByApp = lastCapturedByApp
    }
}

public struct CaptureStoreError: Error, LocalizedError, CustomStringConvertible, CustomDebugStringConvertible, Equatable {
    public let message: String
    public let sqliteCode: Int32?
    public init(_ message: String, sqliteCode: Int32? = nil) {
        self.message = message
        self.sqliteCode = sqliteCode
    }
    public var errorDescription: String? { message }
    public var description: String {
        if let sqliteCode {
            return "CaptureStoreError(sqlite: \(sqliteCode))"
        }
        return "CaptureStoreError(redacted)"
    }
    public var debugDescription: String { description }
}

// MARK: - Redacted Model Descriptions (Issue #384)
// Guarantees `String(describing:)` and `String(reflecting:)` never emit notification text,
// sender names, app labels, or metadata payloads into crash logs or diagnostics.

extension IncomingNotificationPayload: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "IncomingNotificationPayload(receivedAt: \(Int64(receivedAt.timeIntervalSince1970)), channel: \(channel.rawValue), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension NormalizedNotification: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "NormalizedNotification(capturedAt: \(Int64(capturedAt)), channel: \(channel.rawValue), origin: \(origin.rawValue), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CapturedNotification: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CapturedNotification(id: \(id), capturedAt: \(Int64(capturedAt)), channel: \(captureChannel.rawValue), origin: \(origin.rawValue), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CaptureOutcome: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        switch self {
        case .captured(let record):
            return "CaptureOutcome.captured(id: \(record.id))"
        case .duplicate(let record):
            return "CaptureOutcome.duplicate(id: \(record.id))"
        case .skipped:
            return "CaptureOutcome.skipped(reason: <redacted>)"
        case .queued:
            return "CaptureOutcome.queued(app: <redacted>)"
        }
    }
    public var debugDescription: String { description }
}

extension IntentExecutionLogEntry: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "IntentExecutionLogEntry(id: \(id), timestamp: \(Int64(timestamp)), outcome: \(outcome), detail: <redacted>)"
    }
    public var debugDescription: String { description }
}
