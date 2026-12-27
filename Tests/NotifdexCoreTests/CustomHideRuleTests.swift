import XCTest
import NotifdexCore

final class CustomHideRuleTests: XCTestCase {

    // MARK: - Shared NotificationRuleMatcher Tests

    func testAllWordsAndQuotedExactPhraseParityWithAgentEgressEvaluator() {
        let text = "Your Weekly Digest from Acme Corp is ready"
        XCTAssertTrue(NotificationRuleMatcher.matchesText(text, pattern: "weekly acme", mode: .allWords))
        XCTAssertFalse(NotificationRuleMatcher.matchesText(text, pattern: "weekly missing", mode: .allWords))
        XCTAssertTrue(NotificationRuleMatcher.matchesText(text, pattern: "\"weekly digest\"", mode: .allWords))
        XCTAssertFalse(NotificationRuleMatcher.matchesText(text, pattern: "\"weekly acme\"", mode: .allWords))

        // Parity with AgentEgressEvaluator.matchesBlockedWord
        let lower = text.lowercased()
        for rule in ["weekly acme", "weekly missing", "\"weekly digest\"", "\"weekly acme\"", "digest"] {
            XCTAssertEqual(
                AgentEgressEvaluator.matchesBlockedWord(lower, rule: rule),
                NotificationRuleMatcher.matchesText(text, pattern: rule, mode: .allWords),
                "Parity mismatch for rule: \(rule)"
            )
        }
    }

    func testAnyWordSupportsWhitespaceAndCommaSeparatedPhrases() {
        let text = "Limited time offer: save 30% today"
        XCTAssertTrue(NotificationRuleMatcher.matchesText(text, pattern: "promo discount offer", mode: .anyWord))
        XCTAssertFalse(NotificationRuleMatcher.matchesText(text, pattern: "promo discount sale", mode: .anyWord))

        // Comma-separated phrases
        XCTAssertTrue(NotificationRuleMatcher.matchesText(text, pattern: "free shipping, limited time offer", mode: .anyWord))
        XCTAssertFalse(NotificationRuleMatcher.matchesText(text, pattern: "free shipping, flash sale", mode: .anyWord))
    }

    func testExactPhraseAndRegexModesAndValidation() throws {
        let text = "Flash Deal: 50% OFF all items!"
        XCTAssertTrue(NotificationRuleMatcher.matchesText(text, pattern: "50% off", mode: .exactPhrase))
        XCTAssertFalse(NotificationRuleMatcher.matchesText(text, pattern: "flash items", mode: .exactPhrase))

        XCTAssertTrue(NotificationRuleMatcher.matchesText(text, pattern: #"\b(promo|deal)\s*:\s*\d+%"#, mode: .regex))
        XCTAssertFalse(NotificationRuleMatcher.matchesText(text, pattern: #"\binvoice\s+#\d+"#, mode: .regex))

        // Validation rejects invalid regex, overly long regex, empty pattern, and all-apps .app rule
        let badRegex = CustomHideRule(apps: [], field: .any, matchMode: .regex, pattern: "[unclosed")
        XCTAssertThrowsError(try NotificationRuleMatcher.validate(badRegex))

        let longRegex = CustomHideRule(apps: [], field: .any, matchMode: .regex, pattern: String(repeating: "a", count: 300))
        XCTAssertThrowsError(try NotificationRuleMatcher.validate(longRegex))

        let emptyPattern = CustomHideRule(apps: ["Mail"], field: .title, matchMode: .allWords, pattern: "   ")
        XCTAssertThrowsError(try NotificationRuleMatcher.validate(emptyPattern))

        let globalAppRule = CustomHideRule(apps: [], field: .app, matchMode: .allWords, pattern: "")
        XCTAssertThrowsError(try NotificationRuleMatcher.validate(globalAppRule))

        let validAppRule = CustomHideRule(apps: ["Mail"], field: .app, matchMode: .allWords, pattern: "")
        XCTAssertNoThrow(try NotificationRuleMatcher.validate(validAppRule))
    }

    func testFieldAndMultiAppScopingIncludingDirectionMarks() {
        let rule = CustomHideRule(
            apps: ["WhatsApp", "Slack"],
            field: .title,
            matchMode: .allWords,
            pattern: "build bot"
        )
        // Direction mark U+200E in app label is canonicalized
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            rule,
            app: "\u{200E}WhatsApp",
            title: "CI Build Bot #42",
            subtitle: "",
            body: "All checks passed"
        ))
        // Different app should not match
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            rule,
            app: "Mail",
            title: "CI Build Bot #42",
            subtitle: "",
            body: "All checks passed"
        ))
        // Wrong field (only in body, not title) should not match
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            rule,
            app: "Slack",
            title: "Deploy Notice",
            subtitle: "",
            body: "CI Build Bot #42 finished"
        ))

        // Subtitle scoping
        let subtitleRule = CustomHideRule(apps: [], field: .subtitle, matchMode: .exactPhrase, pattern: "marketing")
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            subtitleRule,
            app: "Mail",
            title: "Hello",
            subtitle: "Acme Marketing Team",
            body: "Check this out"
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            subtitleRule,
            app: "Mail",
            title: "Marketing",
            subtitle: "Support",
            body: "Check this out"
        ))
    }

    // MARK: - SQLite Storage, UDF Evaluation, Read-Only WAL & Agent Egress

    func testStoreCustomHideRulesHidePreviewEditToggleDeleteAndBlockAgents() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbPath = dir.appendingPathComponent("capture.db").path

        let store = try CaptureStore(path: dbPath)
        let run = try store.startRun(at: 1_000)
        let samples = [
            Observation(sourceID: "mac-local", sourceEventID: "e1", capturedAt: 1_001, description: "Mail, Weekly Promo Digest, Save 25% today", title: "Weekly Promo Digest", subtitle: "Marketing", body: "Save 25% today", explicitAppLabel: "Mail"),
            Observation(sourceID: "mac-local", sourceEventID: "e2", capturedAt: 1_002, description: "Slack, CI Build Bot, Green build 402", title: "CI Build Bot", subtitle: "#deploys", body: "Green build 402", explicitAppLabel: "Slack"),
            Observation(sourceID: "mac-local", sourceEventID: "e3", capturedAt: 1_003, description: "Messages, Alice, Lunch at noon?", title: "Alice", subtitle: "", body: "Lunch at noon?", explicitAppLabel: "Messages"),
            Observation(sourceID: "mac-local", sourceEventID: "e4", capturedAt: 1_004, description: "Mail, Order Shipped, Tracking #9910", title: "Order Shipped", subtitle: "Store", body: "Tracking #9910", explicitAppLabel: "Mail")
        ]
        for obs in samples {
            _ = try store.record(obs, runID: run)
        }

        let promoRule = CustomHideRule(
            id: "rule-promo",
            apps: ["Mail"],
            field: .titleAndBody,
            matchMode: .allWords,
            pattern: "promo 25%"
        )

        XCTAssertEqual(try store.previewCustomHideRule(promoRule), 1)
        try store.saveCustomHideRule(promoRule, at: 1_020)

        let visible = try store.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50))
        XCTAssertEqual(visible.map(\.title), ["Order Shipped", "Alice", "CI Build Bot"])

        let hidden = try store.inbox(InboxQuery(scope: .hidden(app: nil), limit: 50))
        XCTAssertEqual(hidden.count, 1)
        XCTAssertEqual(hidden[0].title, "Weekly Promo Digest")
        XCTAssertTrue(hidden[0].customRuleFiltered)
        XCTAssertTrue(hidden[0].filtered)

        // AgentEgressEvaluator blocks custom-rule-hidden alerts
        let hiddenCollapsed = try store.collapsedInbox(InboxQuery(scope: .hidden(app: nil), limit: 50))
        let agentPolicy = AgentReadPolicy(enabled: true, allowedApps: nil, maxLookbackHours: nil)
        let decision = AgentEgressEvaluator.evaluate(
            try XCTUnwrap(hiddenCollapsed.first),
            policy: agentPolicy,
            now: 1_100
        )
        if case .blocked(let reasons) = decision {
            XCTAssertTrue(reasons.contains { $0.ruleID == "policy:hide_rule_custom" })
        } else {
            XCTFail("Expected custom-rule-hidden alert to be blocked by AgentEgressEvaluator")
        }

        // Read-only WAL reader immediately observes custom hide rules and updates when writer edits them
        let roStore = try CaptureStore(readOnlyPath: dbPath)
        let roVisibleBefore = try roStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50))
        XCTAssertEqual(roVisibleBefore.count, 3)

        // Edit rule in-place to match all apps with regex matching both promo and build bot
        var editedRule = promoRule
        editedRule.apps = []
        editedRule.field = .any
        editedRule.matchMode = .regex
        editedRule.pattern = #"(promo|build\s+bot)"#
        try store.saveCustomHideRule(editedRule, at: 1_030)

        let roVisibleAfterEdit = try roStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50))
        XCTAssertEqual(roVisibleAfterEdit.map(\.title), ["Order Shipped", "Alice"])

        // Pause rule -> all 4 alerts become visible again
        try store.setCustomHideRuleEnabled(id: promoRule.id, enabled: false, at: 1_040)
        XCTAssertEqual(try store.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50)).count, 4)

        // Re-enable then delete
        try store.setCustomHideRuleEnabled(id: promoRule.id, enabled: true, at: 1_050)
        XCTAssertEqual(try store.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50)).count, 2)

        try store.removeCustomHideRule(id: promoRule.id, at: 1_060)
        XCTAssertEqual(try store.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50)).count, 4)
        XCTAssertTrue(try store.customHideRules().isEmpty)
    }

    // MARK: - Multi-Device CloudKit Sync & FilterSync.tla Semantics

    func testCustomHideRulesSyncEditConflictAndTombstoneAcrossDevices() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let macStore = try CaptureStore(path: dir.appendingPathComponent("mac.db").path)
        let iosStore = try CaptureStore(path: dir.appendingPathComponent("ios.db").path)
        try macStore.pairDevice(deviceID: "mac-1", displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: "ios-1", displayName: "iPhone", platform: .iphone, at: 100)

        // Record a noisy alert + normal alert on Mac
        let run = try macStore.startRun(at: 200)
        let macSamples = [
            Observation(sourceID: "mac-local", sourceEventID: "m1", capturedAt: 201, description: "Mail, Flash Sale 40%, Buy now", title: "Flash Sale 40%", subtitle: "", body: "Buy now", explicitAppLabel: "Mail"),
            Observation(sourceID: "mac-local", sourceEventID: "m2", capturedAt: 202, description: "Messages, Bob, See you at 5", title: "Bob", subtitle: "", body: "See you at 5", explicitAppLabel: "Messages")
        ]
        for obs in macSamples {
            _ = try macStore.record(obs, runID: run)
        }

        let rule = CustomHideRule(
            id: "sync-rule-1",
            apps: ["Mail"],
            field: .title,
            matchMode: .anyWord,
            pattern: "sale, promo",
            enabled: true
        )
        try macStore.saveCustomHideRule(rule, at: 210)

        // Export from Mac -> hidden alert must NOT leak to batch, custom rule MUST sync
        let batch1 = try macStore.exportSyncBatch(deviceID: "mac-1", at: 220)
        XCTAssertEqual(batch1.customHideRules.count, 1)
        XCTAssertEqual(batch1.observations.map(\.title), ["Bob"], "Custom-rule-hidden alert must never leak to CloudKit")

        let applied1 = try iosStore.applySyncBatch(batch1, localDeviceID: "ios-1", at: 221)
        XCTAssertEqual(applied1.appliedHideRules, 1)
        XCTAssertEqual(try iosStore.customHideRules().first?.pattern, "sale, promo")

        // Equal-timestamp concurrent edit conflict: Mac has enabled=true, iPhone has enabled=false at t=300
        var macEdited = rule
        macEdited.pattern = "sale, discount"
        macEdited.enabled = true
        try macStore.saveCustomHideRule(macEdited, at: 300)

        var iosEdited = rule
        iosEdited.pattern = "sale, coupon"
        iosEdited.enabled = false
        try iosStore.saveCustomHideRule(iosEdited, at: 300)

        let macBatch = try macStore.exportSyncBatch(deviceID: "mac-1", at: 305)
        let iosBatch = try iosStore.exportSyncBatch(deviceID: "ios-1", at: 305)
        _ = try iosStore.applySyncBatch(macBatch, localDeviceID: "ios-1", at: 306)
        _ = try macStore.applySyncBatch(iosBatch, localDeviceID: "mac-1", at: 306)

        // Both devices converge to the exact same state and conservative hide-wins (enabled == true)
        let macResolved = try XCTUnwrap(try macStore.customHideRules().first)
        let iosResolved = try XCTUnwrap(try iosStore.customHideRules().first)
        XCTAssertEqual(macResolved, iosResolved)
        XCTAssertTrue(macResolved.enabled, "Conservative tie-break: enabled must win over disabled on equal timestamp")

        // Delete on iPhone at t=400 -> tombstone removes rule on Mac and suppresses stale batch1
        try iosStore.removeCustomHideRule(id: rule.id, at: 400)
        let deleteBatch = try iosStore.exportSyncBatch(deviceID: "ios-1", at: 405)
        _ = try macStore.applySyncBatch(deleteBatch, localDeviceID: "mac-1", at: 406)
        XCTAssertTrue(try macStore.customHideRules().isEmpty)

        // Re-applying stale batch1 must not resurrect the deleted rule
        _ = try macStore.applySyncBatch(batch1, localDeviceID: "mac-1", at: 410)
        XCTAssertTrue(try macStore.customHideRules().isEmpty)
    }

    // MARK: - Option B Structured Condition Builder Tests (Issue #363)

    func testStructuredConditionsAndCombinatorWithTopLevelAppScope() throws {
        // Multi-field AND: App in [Mail] AND Title contains "Digest" AND Body contains "unsubscribe"
        let andRule = CustomHideRule(
            id: "structured-and",
            apps: ["Mail"],
            combinator: .all,
            conditions: [
                CustomHideRuleCondition(field: .title, op: .contains, value: "Digest"),
                CustomHideRuleCondition(field: .body, op: .contains, value: "unsubscribe")
            ]
        )
        XCTAssertNoThrow(try NotificationRuleMatcher.validate(andRule))
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            andRule,
            app: "Mail",
            title: "Weekly Digest: Updates",
            subtitle: "",
            body: "Click to unsubscribe anytime."
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            andRule,
            app: "Mail",
            title: "Weekly Digest: Updates",
            subtitle: "",
            body: "Important account notice."
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            andRule,
            app: "Slack",
            title: "Weekly Digest",
            subtitle: "",
            body: "unsubscribe"
        ))

        // Option B key advantage: Specific Apps + OR combinator
        // (Mail or Slack) AND (Any text contains "promo" OR Body contains "unsubscribe")
        let appScopedOrRule = CustomHideRule(
            id: "structured-app-or",
            apps: ["Mail", "Slack"],
            combinator: .any,
            conditions: [
                CustomHideRuleCondition(field: .any, op: .contains, value: "promo"),
                CustomHideRuleCondition(field: .body, op: .contains, value: "unsubscribe")
            ]
        )
        XCTAssertNoThrow(try NotificationRuleMatcher.validate(appScopedOrRule))
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            appScopedOrRule,
            app: "Slack",
            title: "#announcements",
            subtitle: "",
            body: "Weekly promo roundup"
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            appScopedOrRule,
            app: "Slack",
            title: "Alex Rivera",
            subtitle: "#eng-core",
            body: "Can you review PR #363?"
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            appScopedOrRule,
            app: "X",
            title: "Promo Bot",
            subtitle: "",
            body: "Flash promo deal"
        ))

        // Equals operator (case-insensitive trimmed) and Regex operator
        let equalsAndRegexRule = CustomHideRule(
            id: "structured-eq-regex",
            apps: [],
            combinator: .all,
            conditions: [
                CustomHideRuleCondition(field: .subtitle, op: .equals, value: "Marketing"),
                CustomHideRuleCondition(field: .any, op: .regex, value: #"\b(promo|deal)\s+\d+%"#)
            ]
        )
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            equalsAndRegexRule,
            app: "Mail",
            title: "Flash deal 40% off",
            subtitle: "  marketing  ",
            body: "Today only"
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            equalsAndRegexRule,
            app: "Mail",
            title: "Flash deal 40% off",
            subtitle: "Acme Marketing Team",
            body: "Today only"
        ))

        // Validation catches empty condition value and invalid regex in any row
        let emptyConditionValue = CustomHideRule(
            apps: ["Mail"],
            combinator: .all,
            conditions: [CustomHideRuleCondition(field: .title, op: .contains, value: "   ")]
        )
        XCTAssertThrowsError(try NotificationRuleMatcher.validate(emptyConditionValue))

        let badRegexRow = CustomHideRule(
            apps: [],
            combinator: .any,
            conditions: [
                CustomHideRuleCondition(field: .title, op: .contains, value: "sale"),
                CustomHideRuleCondition(field: .body, op: .regex, value: "[unclosed")
            ]
        )
        XCTAssertThrowsError(try NotificationRuleMatcher.validate(badRegexRow))
    }

    func testStructuredConditionsPersistPreviewAndSyncAcrossDevices() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let macStore = try CaptureStore(path: dir.appendingPathComponent("mac.db").path)
        let iosStore = try CaptureStore(path: dir.appendingPathComponent("ios.db").path)
        try macStore.pairDevice(deviceID: "mac-1", displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: "ios-1", displayName: "iPhone", platform: .iphone, at: 100)

        let run = try macStore.startRun(at: 200)
        let samples = [
            Observation(sourceID: "mac-local", sourceEventID: "s1", capturedAt: 201, description: "Mail, Weekly Digest, Click to unsubscribe", title: "Weekly Digest", subtitle: "Newsletter", body: "Click to unsubscribe", explicitAppLabel: "Mail"),
            Observation(sourceID: "mac-local", sourceEventID: "s2", capturedAt: 202, description: "Slack, #announcements, Weekly promo roundup", title: "#announcements", subtitle: "", body: "Weekly promo roundup", explicitAppLabel: "Slack"),
            Observation(sourceID: "mac-local", sourceEventID: "s3", capturedAt: 203, description: "Slack, Alex, Review PR #363", title: "Alex", subtitle: "", body: "Review PR #363", explicitAppLabel: "Slack"),
            Observation(sourceID: "mac-local", sourceEventID: "s4", capturedAt: 204, description: "X, Promo Bot, Flash promo", title: "Promo Bot", subtitle: "", body: "Flash promo", explicitAppLabel: "X")
        ]
        for obs in samples {
            _ = try macStore.record(obs, runID: run)
        }

        let structuredRule = CustomHideRule(
            id: "structured-sync-1",
            apps: ["Mail", "Slack"],
            combinator: .any,
            conditions: [
                CustomHideRuleCondition(field: .body, op: .contains, value: "unsubscribe"),
                CustomHideRuleCondition(field: .any, op: .contains, value: "promo")
            ]
        )

        let preview = try macStore.previewCustomHideRuleDetails(structuredRule)
        XCTAssertEqual(preview.count, 2)
        XCTAssertEqual(Set(preview.sampleAlerts.map(\.title)), Set(["Weekly Digest", "#announcements"]))

        try macStore.saveCustomHideRule(structuredRule, at: 210)
        let visible = try macStore.inbox(InboxQuery(scope: .inbox(app: nil, saved: false), limit: 50))
        XCTAssertEqual(Set(visible.map(\.title)), Set(["Alex", "Promo Bot"]))

        // Sync structured rule to iOS and verify full fidelity + convergence
        let batch = try macStore.exportSyncBatch(deviceID: "mac-1", at: 220)
        XCTAssertEqual(batch.customHideRules.first?.combinator, .any)
        XCTAssertEqual(batch.customHideRules.first?.conditions.count, 2)

        _ = try iosStore.applySyncBatch(batch, localDeviceID: "ios-1", at: 221)
        let syncedRule = try XCTUnwrap(try iosStore.customHideRules().first)
        XCTAssertEqual(syncedRule.combinator, .any)
        XCTAssertEqual(syncedRule.conditions.map(\.field), [.body, .any])
        XCTAssertEqual(syncedRule.conditions.map(\.op), [.contains, .contains])
        XCTAssertEqual(syncedRule.conditions.map(\.value), ["unsubscribe", "promo"])

        // Legacy v16 JSON payload (without combinator/conditions keys) still decodes cleanly
        let legacyJSON = #"{"id":"legacy-1","apps":["Mail"],"field":"title","matchMode":"any_word","pattern":"sale, promo","enabled":true,"updatedAt":123}"#
        let decodedLegacy = try JSONDecoder().decode(CustomHideRule.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.combinator, .all)
        XCTAssertTrue(decodedLegacy.conditions.isEmpty)
        let projected = decodedLegacy.editableConditionsAndCombinator()
        XCTAssertEqual(projected.combinator, .any)
        XCTAssertEqual(projected.conditions.map(\.value), ["sale", "promo"])
    }

    // MARK: - Sender, Contacts & Name-List Conditions (Issue #440)

    func testSenderContactsAndNameListMatchingAndFailOpen() throws {
        let contacts = [
            AppleContactRecord(
                id: "c1",
                displayName: "Jane Doe",
                phoneNumbers: ["+1 (415) 555-0100"],
                emailAddresses: ["jane@example.com"]
            ),
            AppleContactRecord(
                id: "c2",
                displayName: "Front Desk",
                organizationName: "Acme HQ",
                phoneNumbers: ["415-555-0123"]
            )
        ]
        let authorizedIndex = ContactsLookupIndex(authState: .authorized, contacts: contacts)
        let deniedIndex = ContactsLookupIndex(authState: .denied, contacts: [])

        // Example A: Phone Contacts allowlist ("Hide when Sender is not in Contacts")
        let phoneContactsRule = CustomHideRule(
            id: "phone-contacts-only",
            apps: ["Phone"],
            combinator: .all,
            conditions: [
                CustomHideRuleCondition(field: .sender, op: .notInContacts)
            ]
        )
        XCTAssertNoThrow(try NotificationRuleMatcher.validate(phoneContactsRule))
        XCTAssertTrue(phoneContactsRule.usesContactsCondition)
        XCTAssertTrue(phoneContactsRule.requiresV2SyncEncoding)

        // Known contact by resolved name or raw phone number -> NOT hidden
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            phoneContactsRule, app: "Phone", title: "Jane Doe", subtitle: "", body: "Missed Call",
            contactsIndex: authorizedIndex
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            phoneContactsRule, app: "Phone", title: "\u{200E}415-555-0100", subtitle: "", body: "Missed Call",
            contactsIndex: authorizedIndex
        ))
        // Unknown caller, Siri suggestion ("Maybe: Jane Doe"), and Spam Risk -> HIDDEN
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            phoneContactsRule, app: "Phone", title: "+1 (415) 555-0199", subtitle: "", body: "Missed Call",
            contactsIndex: authorizedIndex
        ))
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            phoneContactsRule, app: "Phone", title: "Maybe: Jane Doe", subtitle: "", body: "Missed Call",
            contactsIndex: authorizedIndex
        ))
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            phoneContactsRule, app: "Phone", title: "Spam Risk", subtitle: "", body: "Missed Call",
            contactsIndex: authorizedIndex
        ))

        // Fail-open when Contacts access is unavailable/denied: NEVER hides
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            phoneContactsRule, app: "Phone", title: "+1 (415) 555-0199", subtitle: "", body: "Missed Call",
            contactsIndex: deniedIndex
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            phoneContactsRule, app: "Phone", title: "Jane Doe", subtitle: "", body: "Missed Call",
            contactsIndex: .unavailable
        ))

        // Example B: Messages from Contacts minus banned names (Any: not in Contacts OR is one of [Front Desk, Work Bot])
        let messagesBannedRule = CustomHideRule(
            id: "messages-contacts-minus-banned",
            apps: ["Messages"],
            combinator: .any,
            conditions: [
                CustomHideRuleCondition(field: .sender, op: .notInContacts),
                CustomHideRuleCondition(field: .sender, op: .isOneOf, values: ["Front Desk", "Work Bot"])
            ]
        )
        XCTAssertNoThrow(try NotificationRuleMatcher.validate(messagesBannedRule))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            messagesBannedRule, app: "Messages", title: "Jane Doe", subtitle: "", body: "Hey!",
            contactsIndex: authorizedIndex
        ))
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            messagesBannedRule, app: "Messages", title: "Front Desk", subtitle: "", body: "Package arrived",
            contactsIndex: authorizedIndex
        ))
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            messagesBannedRule, app: "Messages", title: "+1 (415) 555-0199", subtitle: "", body: "Promo code",
            contactsIndex: authorizedIndex
        ))
        // Even when Contacts is denied, explicit banned sender still hides while unknown fails open!
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            messagesBannedRule, app: "Messages", title: "Front Desk", subtitle: "", body: "Package arrived",
            contactsIndex: deniedIndex
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            messagesBannedRule, app: "Messages", title: "+1 (415) 555-0199", subtitle: "", body: "Promo code",
            contactsIndex: deniedIndex
        ))

        // Example C: Phone Contacts + approved VIP exceptions (All: not in Contacts AND is not one of [Delivery Gate, +1 415-555-0888])
        let phoneVipRule = CustomHideRule(
            id: "phone-contacts-plus-vip",
            apps: ["Phone"],
            combinator: .all,
            conditions: [
                CustomHideRuleCondition(field: .sender, op: .notInContacts),
                CustomHideRuleCondition(field: .sender, op: .isNotOneOf, values: ["Delivery Gate", "+1 415-555-0888"])
            ]
        )
        XCTAssertNoThrow(try NotificationRuleMatcher.validate(phoneVipRule))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            phoneVipRule, app: "Phone", title: "Delivery Gate", subtitle: "", body: "Buzzing in",
            contactsIndex: authorizedIndex
        ))
        XCTAssertFalse(NotificationRuleMatcher.matchesRule(
            phoneVipRule, app: "Phone", title: "4155550888", subtitle: "", body: "On-call alert",
            contactsIndex: authorizedIndex
        ))
        XCTAssertTrue(NotificationRuleMatcher.matchesRule(
            phoneVipRule, app: "Phone", title: "+1 (415) 555-0199", subtitle: "", body: "Unknown call",
            contactsIndex: authorizedIndex
        ))

        // Validation rejects empty value list for isOneOf / isNotOneOf and sender-only operators on text fields
        let emptyListRule = CustomHideRule(
            apps: ["Phone"],
            combinator: .all,
            conditions: [CustomHideRuleCondition(field: .sender, op: .isOneOf, values: ["  "])]
        )
        XCTAssertThrowsError(try NotificationRuleMatcher.validate(emptyListRule))

        let invalidFieldOpRule = CustomHideRule(
            apps: ["Phone"],
            combinator: .all,
            conditions: [CustomHideRuleCondition(field: .body, op: .notInContacts)]
        )
        XCTAssertThrowsError(try NotificationRuleMatcher.validate(invalidFieldOpRule))
    }

    func testContactsLookupIndexPersistenceFailOpenAndBackwardCompatibleSync() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let macPath = dir.appendingPathComponent("mac.db").path
        let iosPath = dir.appendingPathComponent("ios.db").path
        let macStore = try CaptureStore(path: macPath)
        let iosStore = try CaptureStore(path: iosPath)
        try macStore.pairDevice(deviceID: "mac-1", displayName: "Mac", platform: .mac, at: 100)
        try iosStore.pairDevice(deviceID: "ios-1", displayName: "iPhone", platform: .iphone, at: 100)

        let run = try macStore.startRun(at: 200)
        _ = try macStore.record(
            Observation(sourceID: "mac-local", sourceEventID: "p1", capturedAt: 201, description: "Phone, Jane Doe, Missed Call", title: "Jane Doe", subtitle: "", body: "Missed Call", explicitAppLabel: "Phone"),
            runID: run
        )
        _ = try macStore.record(
            Observation(sourceID: "mac-local", sourceEventID: "p2", capturedAt: 202, description: "Phone, +1 (415) 555-0199, Missed Call", title: "+1 (415) 555-0199", subtitle: "", body: "Missed Call", explicitAppLabel: "Phone"),
            runID: run
        )

        let senderRule = CustomHideRule(
            id: "sender-rule-1",
            apps: ["Phone"],
            combinator: .all,
            conditions: [CustomHideRuleCondition(field: .sender, op: .notInContacts)]
        )
        let legacyRule = CustomHideRule(
            id: "legacy-rule-1",
            apps: ["Mail"],
            combinator: .all,
            conditions: [CustomHideRuleCondition(field: .body, op: .contains, value: "unsubscribe")]
        )
        try macStore.saveCustomHideRule(senderRule, at: 210)
        try macStore.saveCustomHideRule(legacyRule, at: 211)

        // Before Contacts access is granted: fail-open (both Phone alerts stay visible)
        let beforeGrant = try macStore.inbox(InboxQuery(scope: .inbox(app: "Phone", saved: false), limit: 50))
        XCTAssertEqual(beforeGrant.count, 2)

        // Populate device-local Contacts lookup index with authorized state
        try macStore.replaceAppleContactsLookupIndex(
            contacts: [AppleContactRecord(id: "c1", displayName: "Jane Doe", phoneNumbers: ["+1 415-555-0100"])],
            authState: .authorized,
            at: 220
        )
        let status = try macStore.appleContactsLookupStatus()
        XCTAssertEqual(status.authState, .authorized)
        XCTAssertTrue(status.isAvailable)
        XCTAssertGreaterThanOrEqual(status.keyCount, 2)

        // Now only Jane Doe stays visible; unknown caller is hidden
        let afterGrant = try macStore.inbox(InboxQuery(scope: .inbox(app: "Phone", saved: false), limit: 50))
        XCTAssertEqual(afterGrant.map(\.title), ["Jane Doe"])

        // Read-only connection sees the same SQLite-backed Contacts index
        let readOnlyStore = try CaptureStore(readOnlyPath: macPath)
        let roVisible = try readOnlyStore.inbox(InboxQuery(scope: .inbox(app: "Phone", saved: false), limit: 50))
        XCTAssertEqual(roVisible.map(\.title), ["Jane Doe"])

        // Backward-compatible CloudKit sync:
        // - customHideRules contains ONLY legacy-compatible rules (older clients won't fail decoding)
        // - extendedHideRules contains sender/contacts rules
        // - Device-local Contacts lookup keys NEVER leak into SyncBatch
        let batch = try macStore.exportSyncBatch(deviceID: "mac-1", at: 230)
        XCTAssertEqual(batch.customHideRules.map(\.id), ["legacy-rule-1"])
        XCTAssertEqual(batch.extendedHideRules.map(\.id), ["sender-rule-1"])

        _ = try iosStore.applySyncBatch(batch, localDeviceID: "ios-1", at: 231)
        let iosRuleIDs = Set(try iosStore.customHideRules().map(\.id))
        XCTAssertEqual(iosRuleIDs, Set(["legacy-rule-1", "sender-rule-1"]))
        // iOS device has NOT granted Contacts access yet -> lookup index remains unavailable (never synced)
        XCTAssertEqual(try iosStore.appleContactsLookupStatus().authState, .notDetermined)
        XCTAssertEqual(try iosStore.appleContactsLookupStatus().keyCount, 0)

        // Revoking Contacts access on Mac clears keys and reverts to fail-open immediately
        try macStore.setAppleContactsLookupAuthState(.denied, at: 240)
        let afterRevoke = try macStore.inbox(InboxQuery(scope: .inbox(app: "Phone", saved: false), limit: 50))
        XCTAssertEqual(afterRevoke.count, 2)
        XCTAssertEqual(try macStore.appleContactsLookupStatus().keyCount, 0)
    }
}
