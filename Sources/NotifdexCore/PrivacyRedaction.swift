import Foundation
#if canImport(CloudKit)
import CloudKit
#endif

// MARK: - Privacy Crash & Telemetry Boundary (Issue #384)

/// Documents Notifdex's zero-PII crash/diagnostic boundary and absence of third-party crash or telemetry SDKs.
public enum PrivacyCrashBoundary {
    /// Notifdex embeds zero third-party crash, analytics, or telemetry SDKs (no Crashlytics, Sentry, MetricKit exfiltration, etc.).
    public static let usesThirdPartyCrashOrTelemetrySDK = false

    /// Release builds emit zero app-controlled diagnostic logs containing user data, notification text,
    /// contact records, file paths, or raw error descriptions.
    public static let allowsSensitiveLoggingInRelease = false

    /// Accurate disclosure of Apple's OS-level opt-in crash reporting boundary (TestFlight / App Store Connect Organizer).
    public static let appleOptInCrashReportingSummary =
        "Notifdex collects zero telemetry and includes no third-party crash or analytics SDKs. " +
        "On Apple platforms, crash logs (.ips) are only shared with Apple or TestFlight if you opt in through macOS, iOS, or watchOS system settings; " +
        "Notifdex scrubs all app-controlled crash messages, model descriptions, queue labels, and error payloads so user notifications, contacts, and notes are never written to crash logs."
}

// MARK: - Safe Error Formatting (Zero PII / Zero File Paths)

/// Maps arbitrary `Error` values (SQLite `StoreError`, CloudKit `CKError`, `DecodingError`, `NSError`)
/// into safe, bounded strings containing only domain, numeric code, and static reason tokens.
/// Never emits raw `localizedDescription`, `sqlite3_errmsg`, `CKRecord` payloads, or `/Users/...` file paths.
public enum SafeErrorFormatter {
    public static func sanitizeIdentifierToken(_ raw: String, fallback: String = "unknown") -> String {
        let filtered = raw.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" || $0 == ":") }
        guard !filtered.isEmpty else { return fallback }
        return String(filtered.prefix(64))
    }

    /// Formats an error safely for UI banners, AppIntent boundaries, sync status, and diagnostics.
    public static func format(_ error: Error) -> String {
        if let storeError = error as? StoreError {
            return formatStoreError(storeError)
        }

        #if canImport(CloudKit)
        if let ckError = error as? CKError {
            return formatCloudKitError(ckError)
        }
        #endif

        if let decodingError = error as? DecodingError {
            return formatDecodingError(decodingError)
        }

        if error is EncodingError {
            return "encoding error"
        }

        if let urlError = error as? URLError {
            return "network error (NSURLErrorDomain code \(urlError.errorCode))"
        }

        let nsError = error as NSError
        let safeDomain = sanitizeIdentifierToken(nsError.domain)
        return "\(safeDomain) (code \(nsError.code))"
    }

    public static func formatStoreError(_ error: StoreError) -> String {
        var context: [String] = []
        if let op = error.operation, !op.isEmpty {
            let safeOp = sanitizeIdentifierToken(op, fallback: "")
            if !safeOp.isEmpty {
                context.append(safeOp)
            }
        }
        if let code = error.sqliteCode {
            if let ext = error.sqliteExtendedCode, ext != code {
                context.append("sqlite \(code)/\(ext)")
            } else {
                context.append("sqlite \(code)")
            }
        }
        guard !context.isEmpty else {
            return "storage error"
        }
        return "storage error [\(context.joined(separator: ", "))]"
    }

    #if canImport(CloudKit)
    public static func formatCloudKitError(_ error: CKError) -> String {
        let reason: String
        switch error.code {
        case .networkUnavailable, .networkFailure:
            reason = "network unavailable"
        case .notAuthenticated:
            reason = "not authenticated"
        case .quotaExceeded:
            reason = "iCloud storage quota exceeded"
        case .requestRateLimited, .zoneBusy, .serviceUnavailable:
            reason = "service temporarily unavailable"
        case .changeTokenExpired:
            reason = "sync token expired"
        case .zoneNotFound, .userDeletedZone:
            reason = "sync zone unavailable"
        case .partialFailure:
            reason = "partial sync failure"
        case .permissionFailure:
            reason = "iCloud permission failure"
        case .incompatibleVersion:
            reason = "incompatible version"
        case .accountTemporarilyUnavailable:
            reason = "iCloud account temporarily unavailable"
        default:
            reason = "sync failed"
        }
        return "CloudKit error (code \(error.code.rawValue): \(reason))"
    }
    #endif

    private static func formatDecodingError(_ error: DecodingError) -> String {
        switch error {
        case .dataCorrupted:
            return "decoding error (data corrupted)"
        case .keyNotFound:
            return "decoding error (missing key)"
        case .typeMismatch:
            return "decoding error (type mismatch)"
        case .valueNotFound:
            return "decoding error (missing value)"
        @unknown default:
            return "decoding error"
        }
    }
}

// MARK: - Redacted Model Descriptions (CustomStringConvertible & CustomDebugStringConvertible)
// Guarantees `String(describing:)` and `String(reflecting:)` emit only opaque IDs, counts,
// timestamps, enums, or schema versions — never notification text, senders, handles, or notes.

extension Observation: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "Observation(capturedAt: \(Int64(capturedAt)), origin: \(origin.rawValue), parserVersion: \(parserVersion), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension StoredObservation: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "StoredObservation(id: \(id), capturedAt: \(Int64(capturedAt)), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension AppCaptureSummary: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AppCaptureSummary(count: \(count), lastCapturedAt: \(Int64(lastCapturedAt)), app: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension InboxEntry: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "InboxEntry(id: \(id), capturedAt: \(Int64(capturedAt)), isRead: \(isRead), isFlagged: \(isFlagged), saved: \(saved), hasPerson: \(personID != nil), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonNote: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonNote(id: \(id), createdAt: \(Int64(createdAt)), updatedAt: \(Int64(updatedAt)), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension NoteFolder: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "NoteFolder(id: \(id), name: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonalNote: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonalNote(id: \(id), hasFolder: \(folderID != nil), updatedAt: \(Int64(updatedAt)), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension WorkspaceRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "WorkspaceRecord(id: \(id), name: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonRecord(id: \(id), source: \(source.rawValue), name: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonIdentity: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonIdentity(id: \(id), handle: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension InboxRuleMatch: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "InboxRuleMatch(field: \(field.rawValue), value: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension InboxFilter: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "InboxFilter(id: \(id), rule: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonMatchPreview: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonMatchPreview(observationID: \(observationID), personID: \(personID), existingCount: \(existingCount), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonMatchRule: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonMatchRule(id: \(id), mode: \(matchMode.rawValue), hasConflict: \(hasConflict), pattern: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PeopleDirectoryEntry: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PeopleDirectoryEntry(personID: \(person.id), pinned: \(pinned), interactions: \(interactionCount), handles: \(handlesCount), details: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PeopleDirectorySection: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PeopleDirectorySection(id: \(id), isPinned: \(isPinnedSection), entryCount: \(entries.count))"
    }
    public var debugDescription: String { description }
}

extension FrequentUnlinkedSender: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "FrequentUnlinkedSender(alertCount: \(alertCount), lastCapturedAt: \(Int64(lastCapturedAt)), sampleObservationID: \(sampleObservationID), sender: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonChannelHandle: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonChannelHandle(id: \(id), isAutoLinking: \(isAutoLinking), hasConflict: \(hasRuleConflict), handle: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonChannelRule: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonChannelRule(id: \(id), canSaveAsHandle: \(canSaveAsHandle), rule: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonChannelGroup: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonChannelGroup(handles: \(handles.count), unpairedRules: \(unpairedRules.count), platform: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension RelationshipProfile: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "RelationshipProfile(personID: \(personID), pinned: \(pinned), excluded: \(excludedFromNetwork), updatedAt: \(Int64(updatedAt)))"
    }
    public var debugDescription: String { description }
}

extension RelationshipNode: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "RelationshipNode(personID: \(personID), interactions: \(interactionCount), ring: \(computedRing.rawValue), name: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension RelationshipNetworkSnapshot: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "RelationshipNetworkSnapshot(nodeCount: \(nodes.count), window: \(window.rawValue))"
    }
    public var debugDescription: String { description }
}

extension WatchPulseAlert: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "WatchPulseAlert(id: \(id), capturedAt: \(Int64(capturedAt)), isRead: \(isRead), isFlagged: \(isFlagged), isSaved: \(isSaved), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension WatchAppUnreadBucket: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "WatchAppUnreadBucket(unreadCount: \(unreadCount), app: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension WatchPulseSnapshot: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "WatchPulseSnapshot(unread: \(unreadCount), today: \(todayCount), flagged: \(flaggedCount), saved: \(savedCount), generatedAt: \(Int64(generatedAt)), alerts: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension HybridInboxItem: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "HybridInboxItem(id: \(id), observationCount: \(observationIDs.count), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension HybridInboxProjection.CollapseCandidate: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CollapseCandidate(capturedAt: \(Int64(capturedAt)), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedObservationRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedObservationRecord(capturedAt: \(Int64(capturedAt)), channel: \(captureChannel.rawValue), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedWorkflowRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedWorkflowRecord(updatedAt: \(Int64(updatedAt)), state: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedHiddenAlertRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedHiddenAlertRecord(updatedAt: \(Int64(updatedAt)), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedHideRuleRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedHideRuleRecord(updatedAt: \(Int64(updatedAt)), rule: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedPersonRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedPersonRecord(id: \(id), updatedAt: \(Int64(updatedAt)), name: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedIdentityRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedIdentityRecord(id: \(id), personID: \(personID), updatedAt: \(Int64(updatedAt)), handle: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedPersonMatchRuleRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedPersonMatchRuleRecord(id: \(id), personID: \(personID), updatedAt: \(Int64(updatedAt)), pattern: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedWorkspaceRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedWorkspaceRecord(id: \(id), updatedAt: \(Int64(updatedAt)), name: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedPersonWorkspaceRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedPersonWorkspaceRecord(personID: \(personID), workspaceID: \(workspaceID), updatedAt: \(Int64(updatedAt)))"
    }
    public var debugDescription: String { description }
}

extension SyncedPersonNoteRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedPersonNoteRecord(id: \(id), personID: \(personID), updatedAt: \(Int64(updatedAt)), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedNoteFolderRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedNoteFolderRecord(id: \(id), updatedAt: \(Int64(updatedAt)), name: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedPersonalNoteRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedPersonalNoteRecord(id: \(id), updatedAt: \(Int64(updatedAt)), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedRelationshipTemplateRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedRelationshipTemplateRecord(content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedPersonTemplateRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedPersonTemplateRecord(personID: \(personID), updatedAt: \(Int64(updatedAt)), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncedUserPreferences: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncedUserPreferences(updatedAt: \(Int64(updatedAt)), payload: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncTombstoneRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncTombstoneRecord(entityType: \(entityType), deletedAt: \(Int64(deletedAt)), entityID: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension SyncBatch: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "SyncBatch(schemaVersion: \(schemaVersion), exportedAt: \(Int64(exportedAt)), observations: \(observations.count), people: \(people.count), notes: \(personNotes.count + personalNotes.count), tombstones: \(tombstones.count))"
    }
    public var debugDescription: String { description }
}

extension CalendarAttendeeRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CalendarAttendeeRecord(status: \(status.rawValue), isCurrentUser: \(isCurrentUser), identity: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CalendarSourceSummary: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CalendarSourceSummary(id: \(id), isSubscribed: \(isSubscribed), title: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CalendarSourceGroup: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CalendarSourceGroup(calendarCount: \(calendars.count), source: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CalendarEventRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CalendarEventRecord(id: \(id), isAllDay: \(isAllDay), attendeeCount: \(attendees.count), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CalendarEventLink: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CalendarEventLink(id: \(id), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CalendarEventDraft: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CalendarEventDraft(isAllDay: \(isAllDay), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension AppleContactGroup: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AppleContactGroup(id: \(id), name: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension AppleContactSocialProfile: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AppleContactSocialProfile(handle: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension AppleContactRecord: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AppleContactRecord(id: \(id), phones: \(phoneNumbers.count), emails: \(emailAddresses.count), socials: \(socialProfiles.count), details: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension AppleContactAutoLinkItem: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AppleContactAutoLinkItem(id: \(id), details: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension AppleContactNameMatchItem: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "AppleContactNameMatchItem(id: \(id), details: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension PersonSuggestion: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PersonSuggestion(details: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension RelationshipTemplate: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "RelationshipTemplate(id: \(id), version: \(version), content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension RelationshipTemplateAssignment: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "RelationshipTemplateAssignment(content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CustomHideRuleCondition: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CustomHideRuleCondition(id: \(id), field: \(field.rawValue), op: \(op.rawValue), value: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CustomHideRulePreviewSample: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CustomHideRulePreviewSample(content: <redacted>)"
    }
    public var debugDescription: String { description }
}

extension CustomHideRule: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "CustomHideRule(id: \(id), enabled: \(enabled), conditionCount: \(conditions.count), rule: <redacted>)"
    }
    public var debugDescription: String { description }
}
