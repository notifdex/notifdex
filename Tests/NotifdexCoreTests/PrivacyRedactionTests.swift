import Foundation
import XCTest
@testable import NotifdexCore

final class PrivacyRedactionTests: XCTestCase {
    private let sentinels = [
        "SENTINEL_PII_TITLE",
        "SENTINEL_PII_SUBTITLE",
        "SENTINEL_PII_BODY",
        "SENTINEL_SENDER_NAME",
        "sentinel@example.com",
        "+15550199999",
        "SENTINEL_NOTE_TEXT",
        "SENTINEL_APP_NAME",
        "SENTINEL_WORKSPACE_NAME",
        "SENTINEL_FOLDER_NAME",
        "SENTINEL_HANDLE_XYZ",
        "SENTINEL_LOCATION_ADDR",
        "/Users/sentinel_user/"
    ]

    private func assertRedacted(_ value: Any, label: String, file: StaticString = #filePath, line: UInt = #line) {
        let described = String(describing: value)
        let reflected = String(reflecting: value)
        for sentinel in sentinels {
            XCTAssertFalse(
                described.contains(sentinel),
                "String(describing:) for \(label) leaked sentinel '\(sentinel)': \(described)",
                file: file,
                line: line
            )
            XCTAssertFalse(
                reflected.contains(sentinel),
                "String(reflecting:) for \(label) leaked sentinel '\(sentinel)': \(reflected)",
                file: file,
                line: line
            )
        }
    }

    func testCorePIIBearingModelsRedactDescriptionsAndDebugDescriptions() {
        let obs = Observation(
            sourceID: "mac-local",
            sourceEventID: "evt-1",
            capturedAt: 1_766_200_000,
            description: "SENTINEL_APP_NAME, SENTINEL_PII_TITLE, SENTINEL_PII_BODY, from iPhone",
            title: "SENTINEL_PII_TITLE",
            subtitle: "SENTINEL_PII_SUBTITLE",
            body: "SENTINEL_PII_BODY",
            explicitOrigin: .iphone,
            explicitAppLabel: "SENTINEL_APP_NAME"
        )
        assertRedacted(obs, label: "Observation")

        let storedObs = StoredObservation(
            id: 42,
            appLabel: "SENTINEL_APP_NAME",
            title: "SENTINEL_PII_TITLE",
            body: "SENTINEL_PII_BODY",
            capturedAt: 1_766_200_000
        )
        assertRedacted(storedObs, label: "StoredObservation")

        let appSummary = AppCaptureSummary(appLabel: "SENTINEL_APP_NAME", count: 7, lastCapturedAt: 1_766_200_000)
        assertRedacted(appSummary, label: "AppCaptureSummary")

        let inboxEntry = InboxEntry(
            id: 101,
            app: "SENTINEL_APP_NAME",
            title: "SENTINEL_PII_TITLE",
            subtitle: "SENTINEL_PII_SUBTITLE",
            body: "SENTINEL_PII_BODY",
            capturedAt: 1_766_200_000,
            saved: true,
            dueAt: nil,
            done: false,
            personID: "person-1",
            personName: "SENTINEL_SENDER_NAME",
            subject: "SENTINEL_PII_TITLE",
            individuallyHidden: false,
            titleFiltered: false,
            bodyFiltered: false,
            isRead: false,
            isFlagged: true,
            personRuleID: nil
        )
        assertRedacted(inboxEntry, label: "InboxEntry")

        let person = PersonRecord(id: "person-1", name: "SENTINEL_SENDER_NAME", source: .appleContacts, sourceOrigin: "SENTINEL_HANDLE_XYZ")
        assertRedacted(person, label: "PersonRecord")

        let identity = PersonIdentity(id: "id-1", platform: "SENTINEL_APP_NAME", identifier: "sentinel@example.com")
        assertRedacted(identity, label: "PersonIdentity")

        let personNote = PersonNote(id: "pn-1", title: "SENTINEL_PII_TITLE", body: "SENTINEL_NOTE_TEXT", createdAt: 10, updatedAt: 20)
        assertRedacted(personNote, label: "PersonNote")

        let folder = NoteFolder(id: "fld-1", name: "SENTINEL_FOLDER_NAME")
        assertRedacted(folder, label: "NoteFolder")

        let personalNote = PersonalNote(id: "n-1", folderID: "fld-1", title: "SENTINEL_PII_TITLE", body: "SENTINEL_NOTE_TEXT", createdAt: 10, updatedAt: 20)
        assertRedacted(personalNote, label: "PersonalNote")

        let workspace = WorkspaceRecord(id: "ws-1", name: "SENTINEL_WORKSPACE_NAME")
        assertRedacted(workspace, label: "WorkspaceRecord")

        let ruleMatch = InboxRuleMatch(app: "SENTINEL_APP_NAME", field: .body, text: "SENTINEL_PII_BODY")
        assertRedacted(ruleMatch, label: "InboxRuleMatch")

        let filter = InboxFilter(id: 1, match: ruleMatch)
        assertRedacted(filter, label: "InboxFilter")

        let matchPreview = PersonMatchPreview(
            observationID: 101,
            app: "SENTINEL_APP_NAME",
            title: "SENTINEL_PII_TITLE",
            personID: "person-1",
            personName: "SENTINEL_SENDER_NAME",
            existingCount: 3
        )
        assertRedacted(matchPreview, label: "PersonMatchPreview")

        let matchRule = PersonMatchRule(id: "mr-1", app: "SENTINEL_APP_NAME", title: "SENTINEL_PII_TITLE", matchMode: .exact, hasConflict: false)
        assertRedacted(matchRule, label: "PersonMatchRule")

        let dirEntry = PeopleDirectoryEntry(
            person: person,
            initials: "SS",
            pinned: true,
            category: "SENTINEL_WORKSPACE_NAME",
            workspaceNames: ["SENTINEL_WORKSPACE_NAME"],
            interactionCount: 5,
            lastInteractionAt: 1_766_200_000,
            topApp: "SENTINEL_APP_NAME",
            handlesCount: 2,
            primaryHandle: "sentinel@example.com"
        )
        assertRedacted(dirEntry, label: "PeopleDirectoryEntry")

        let unlinked = FrequentUnlinkedSender(
            title: "SENTINEL_SENDER_NAME",
            app: "SENTINEL_APP_NAME",
            alertCount: 9,
            lastCapturedAt: 1_766_200_000,
            sampleObservationID: 101
        )
        assertRedacted(unlinked, label: "FrequentUnlinkedSender")

        let channelHandle = PersonChannelHandle(identity: identity, matchedRule: matchRule, hasExactRule: true)
        assertRedacted(channelHandle, label: "PersonChannelHandle")

        let channelRule = PersonChannelRule(rule: matchRule, canSaveAsHandle: true, suggestedPlatform: "SENTINEL_APP_NAME", looksLikeIdentifier: true)
        assertRedacted(channelRule, label: "PersonChannelRule")

        let channelGroup = PersonChannelGroup(platform: "SENTINEL_APP_NAME", handles: [channelHandle], unpairedRules: [channelRule])
        assertRedacted(channelGroup, label: "PersonChannelGroup")

        let relNode = RelationshipNode(
            personID: "person-1",
            displayName: "SENTINEL_SENDER_NAME",
            interactionCount: 4,
            previousWindowCount: 2,
            totalInteractionCount: 6,
            lastInteractionAt: 1_766_200_000,
            appCounts: ["SENTINEL_APP_NAME": 4],
            workspaceIDs: ["ws-1"],
            openFollowUpCount: 1,
            computedRing: RelationshipRing.allCases[0],
            pinned: true,
            manualRing: nil,
            category: "SENTINEL_WORKSPACE_NAME",
            excludedFromNetwork: false
        )
        assertRedacted(relNode, label: "RelationshipNode")

        let watchAlert = WatchPulseAlert(
            id: 101,
            observationIDs: [101],
            app: "SENTINEL_APP_NAME",
            sender: "SENTINEL_SENDER_NAME",
            title: "SENTINEL_PII_TITLE",
            preview: "SENTINEL_PII_BODY",
            capturedAt: 1_766_200_000
        )
        assertRedacted(watchAlert, label: "WatchPulseAlert")

        let watchBucket = WatchAppUnreadBucket(app: "SENTINEL_APP_NAME", unreadCount: 3)
        assertRedacted(watchBucket, label: "WatchAppUnreadBucket")

        let watchSnapshot = WatchPulseSnapshot(
            unreadCount: 1,
            todayCount: 1,
            flaggedCount: 0,
            savedCount: 0,
            todayVisibleCount: 1,
            unreadByApp: [watchBucket],
            unreadAlerts: [watchAlert],
            todayAlerts: [watchAlert]
        )
        assertRedacted(watchSnapshot, label: "WatchPulseSnapshot")

        let hybridItem = HybridInboxItem(
            primary: inboxEntry,
            observationIDs: [101],
            provenanceBadges: ["iPhone"],
            channels: [.iosShortcuts]
        )
        assertRedacted(hybridItem, label: "HybridInboxItem")

        let syncObs = SyncedObservationRecord(
            syncUUID: "sync-1",
            sourceID: "ios-1",
            sourceEventID: "evt-1",
            origin: .iphone,
            captureChannel: .iosShortcuts,
            originDeviceID: "dev-1",
            appLabel: "SENTINEL_APP_NAME",
            title: "SENTINEL_PII_TITLE",
            subtitle: "SENTINEL_PII_SUBTITLE",
            body: "SENTINEL_PII_BODY",
            capturedAt: 1_766_200_000,
            logicalKey: "lk-1"
        )
        assertRedacted(syncObs, label: "SyncedObservationRecord")

        let syncBatch = SyncBatch(
            senderDeviceID: "dev-1",
            exportedAt: 1_766_200_000,
            observations: [syncObs]
        )
        assertRedacted(syncBatch, label: "SyncBatch")

        let attendee = CalendarAttendeeRecord(id: "att-1", name: "SENTINEL_SENDER_NAME", email: "sentinel@example.com")
        assertRedacted(attendee, label: "CalendarAttendeeRecord")

        let calEvent = CalendarEventRecord(
            id: "ev-1",
            title: "SENTINEL_PII_TITLE",
            startDate: Date(timeIntervalSince1970: 1_766_200_000),
            endDate: Date(timeIntervalSince1970: 1_766_203_600),
            calendarID: "cal-1",
            calendarTitle: "SENTINEL_WORKSPACE_NAME",
            sourceTitle: "iCloud",
            location: "SENTINEL_LOCATION_ADDR",
            notes: "SENTINEL_NOTE_TEXT",
            attendees: [attendee]
        )
        assertRedacted(calEvent, label: "CalendarEventRecord")

        let contact = AppleContactRecord(
            id: "cn-1",
            displayName: "SENTINEL_SENDER_NAME",
            organizationName: "SENTINEL_WORKSPACE_NAME",
            phoneNumbers: ["+15550199999"],
            emailAddresses: ["sentinel@example.com"],
            socialProfiles: [AppleContactSocialProfile(platform: "X", handle: "SENTINEL_HANDLE_XYZ")]
        )
        assertRedacted(contact, label: "AppleContactRecord")

        let customCond = CustomHideRuleCondition(field: .body, op: .contains, value: "SENTINEL_PII_BODY")
        assertRedacted(customCond, label: "CustomHideRuleCondition")

        let customRule = CustomHideRule(
            id: "cr-1",
            apps: ["SENTINEL_APP_NAME"],
            pattern: "SENTINEL_PII_TITLE",
            conditions: [customCond],
            updatedAt: 20
        )
        assertRedacted(customRule, label: "CustomHideRule")
    }

    func testSafeErrorFormatterNeverLeaksUserPathsOrRawDescriptions() {
        let storeErr = StoreError(
            description: "unable to open /Users/sentinel_user/capture.db with SENTINEL_PII_BODY",
            operation: "open_database",
            sqliteCode: 14,
            sqliteExtendedCode: 14
        )
        let formattedStore = SafeErrorFormatter.format(storeErr)
        XCTAssertTrue(formattedStore.contains("open_database"), "Got: \(formattedStore)")
        XCTAssertTrue(formattedStore.contains("sqlite 14"), "Got: \(formattedStore)")
        XCTAssertFalse(formattedStore.contains("/Users/sentinel_user/"))
        XCTAssertFalse(formattedStore.contains("SENTINEL_PII_BODY"))

        let nsErr = NSError(
            domain: NSCocoaErrorDomain,
            code: 260,
            userInfo: [
                NSLocalizedDescriptionKey: "The file '/Users/sentinel_user/SENTINEL_PII_BODY.db' couldn't be opened."
            ]
        )
        let formattedNS = SafeErrorFormatter.format(nsErr)
        XCTAssertTrue(formattedNS.contains("NSCocoaErrorDomain"), "Got: \(formattedNS)")
        XCTAssertTrue(formattedNS.contains("260"), "Got: \(formattedNS)")
        XCTAssertFalse(formattedNS.contains("/Users/sentinel_user/"))
        XCTAssertFalse(formattedNS.contains("SENTINEL_PII_BODY"))

        let decodingErr = DecodingError.dataCorrupted(
            .init(codingPath: [], debugDescription: "Invalid JSON near SENTINEL_PII_BODY sentinel@example.com")
        )
        let formattedDecode = SafeErrorFormatter.format(decodingErr)
        XCTAssertEqual(formattedDecode, "decoding error (data corrupted)")
        XCTAssertFalse(formattedDecode.contains("SENTINEL_PII_BODY"))
        XCTAssertFalse(formattedDecode.contains("sentinel@example.com"))
    }

    func testPrivacyCrashBoundaryDocumentsZeroSDKAndAppleOptInBoundary() {
        XCTAssertFalse(PrivacyCrashBoundary.usesThirdPartyCrashOrTelemetrySDK)
        XCTAssertFalse(PrivacyCrashBoundary.allowsSensitiveLoggingInRelease)
        XCTAssertTrue(PrivacyRuntimeStatus.crashReportingBoundary.contains("zero telemetry"))
        XCTAssertTrue(PrivacyRuntimeStatus.crashReportingBoundary.contains("TestFlight"))
    }
}
