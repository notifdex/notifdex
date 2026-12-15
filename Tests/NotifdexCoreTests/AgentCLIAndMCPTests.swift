import Foundation
import NotifdexCore
import XCTest

final class AgentCLIAndMCPTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("notifdex-cli-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAgentAccessSettingsStoreDefaultsDisabledDenyAllAndPersistsWith0600Permissions() throws {
        let settingsURL = directory.appendingPathComponent("agent-access.json")
        let store = AgentAccessSettingsStore(url: settingsURL)

        let defaultPolicy = try store.load()
        XCTAssertFalse(defaultPolicy.enabled, "Local Agent Access must default to disabled (opt-in).")
        XCTAssertEqual(defaultPolicy.allowedApps, [], "Fresh v2 policy must default-deny with an empty allowlist.")
        XCTAssertEqual(defaultPolicy.maxLookbackHours, 168)
        XCTAssertEqual(defaultPolicy.maxLimit, 25)
        XCTAssertNil(defaultPolicy.allowedWorkspaceIDs)

        let custom = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Messages", "Mail"],
            allowedWorkspaceIDs: ["ws-1"],
            maxLimit: 25,
            maxLookbackHours: 72,
            blockedWords: ["salary", "\"wire transfer\""],
            appOverrides: [
                "Messages": AgentAppPolicyOverride(
                    fields: .titleOnly,
                    protectionMode: .custom,
                    customProtections: AgentProtectionFlags(blockOTPCodes: true, blockFinancialAlerts: true, redactSensitiveDetails: true, redactContacts: false),
                    includeGlobalBlockedWords: true,
                    ignoredGlobalBlockedWords: ["salary"],
                    blockedWords: ["secret"]
                )
            ]
        )
        try store.save(custom)
        let loaded = try store.load()
        XCTAssertEqual(loaded, custom)

        let attrs = try FileManager.default.attributesOfItem(atPath: settingsURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)
    }

    func testEscapeTerminalTextNeutralizesControlAndANSISequences() {
        let malicious = "\u{001B}[31mALERT\u{001B}[0m\r\nFake\tLine\u{0000}"
        let escaped = NotifdexReadService.escapeTerminalText(malicious)
        XCTAssertFalse(escaped.contains("\u{001B}"))
        XCTAssertFalse(escaped.contains("\r"))
        XCTAssertFalse(escaped.contains("\u{0000}"))
        XCTAssertTrue(escaped.contains("\\x1B[31mALERT\\x1B[0m\\x0D Fake Line\\x00"))
    }

    func testBlockedWordMatchingSupportsSingleWordMultiWordGapsAndQuotedExactPhrases() {
        let text = "chase sapphire card wire transfer approved for q3 salary review"
        XCTAssertTrue(AgentEgressEvaluator.matchesBlockedWord(text, rule: "salary"))
        XCTAssertTrue(AgentEgressEvaluator.matchesBlockedWord(text, rule: "chase card"))
        XCTAssertTrue(AgentEgressEvaluator.matchesBlockedWord(text, rule: "\"wire transfer\""))
        XCTAssertFalse(AgentEgressEvaluator.matchesBlockedWord(text, rule: "\"chase card\""))
        XCTAssertFalse(AgentEgressEvaluator.matchesBlockedWord(text, rule: "payroll"))
    }

    func testMCPHandlerEnforcesDefaultDenyRedactionPaginationAndAuditLogging() throws {
        let dbURL = directory.appendingPathComponent("capture.db")
        let auditURL = directory.appendingPathComponent("mcp-audit.db")
        let writer = try CaptureStore(path: dbURL.path)
        let now: Double = 1_760_000_000

        let (visibleID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "#eng · Maya", subtitle: "Release",
            body: "Contact maya@acme.example about deploy",
            capturedAt: now - 30, origin: .mac, channel: .macosAX
        )
        let (secondID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "#design · Priya", subtitle: "",
            body: "Design review starts in 10 minutes",
            capturedAt: now - 60, origin: .mac, channel: .macosAX
        )
        let (otpID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "89421", subtitle: "",
            body: "Your verification code is 492817",
            capturedAt: now - 20, origin: .iphone, channel: .macosAX
        )
        let (oldID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "Old thread", subtitle: "",
            body: "Way outside lookback window",
            capturedAt: now - (10 * 86_400), origin: .mac, channel: .macosAX
        )
        let (hiddenID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "Hidden alert", subtitle: "",
            body: "Secret 999999",
            capturedAt: now - 10, origin: .mac, channel: .macosAX
        )
        _ = otpID
        _ = oldID

        let personID = try writer.createPerson(name: "Maya Lin", linking: visibleID)
        try writer.addIdentity(person: personID, platform: "Slack", identifier: "maya@acme.example")
        try writer.schedule(visibleID, dueAt: now + 3600)
        try writer.schedule(hiddenID, dueAt: now + 1800)
        try writer.hideAlert(hiddenID, at: now)

        let roStore = try CaptureStore(readOnlyPath: dbURL.path)
        let auditStore = try MCPAuditStore(path: auditURL.path)

        // 1. When disabled, get_status & get_policy_scope work, but content tools return isError=true.
        let disabledHandler = AgentMCPHandler(
            readService: NotifdexReadService(store: roStore, policy: AgentReadPolicy.defaultSecure(enabled: false)),
            auditStore: auditStore,
            nowProvider: { now }
        )
        let statusResp = try callMCP(disabledHandler, method: "tools/call", params: ["name": "get_status", "arguments": [:]])
        let statusResult = try XCTUnwrap(statusResp["result"] as? [String: Any])
        XCTAssertEqual(statusResult["isError"] as? Bool, false)
        let statusText = try XCTUnwrap((statusResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertFalse(statusText.contains("Secret 999999"))

        let deniedResp = try callMCP(disabledHandler, method: "tools/call", params: ["name": "list_notifications", "arguments": [:]])
        let deniedResult = try XCTUnwrap(deniedResp["result"] as? [String: Any])
        XCTAssertEqual(deniedResult["isError"] as? Bool, true)

        // 2. Enabled with default-deny empty allowlist still blocks content tools with actionable notice.
        let emptyAllowHandler = AgentMCPHandler(
            readService: NotifdexReadService(store: roStore, policy: AgentReadPolicy.defaultSecure(enabled: true)),
            auditStore: auditStore,
            nowProvider: { now }
        )
        let emptyResp = try callMCP(emptyAllowHandler, method: "tools/call", params: ["name": "list_notifications", "arguments": [:]])
        let emptyResult = try XCTUnwrap(emptyResp["result"] as? [String: Any])
        XCTAssertEqual(emptyResult["isError"] as? Bool, true)

        // 3. Enabled with Slack + Messages allowed, 7-day lookback, 1-per-page pagination, and redaction.
        let activePolicy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Slack", "Messages"],
            maxLimit: 1,
            maxLookbackHours: 168,
            protections: AgentProtectionFlags(blockOTPCodes: true, blockFinancialAlerts: true, redactSensitiveDetails: true, redactContacts: true)
        )
        let handler = AgentMCPHandler(
            readService: NotifdexReadService(store: roStore, policy: activePolicy),
            auditStore: auditStore,
            nowProvider: { now }
        )

        let initResp = try callMCP(handler, method: "initialize", params: ["clientInfo": ["name": "Claude Code"]])
        let initResult = try XCTUnwrap(initResp["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, AgentMCPHandler.protocolVersion)
        XCTAssertEqual(handler.connectedClientName, "Claude Code")

        let listToolsResp = try callMCP(handler, method: "tools/list", params: [:])
        let tools = try XCTUnwrap((listToolsResp["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, 6)

        // Page 1 returns visibleID with email redacted, hasMore=true, nextCursor="obs_<visibleID>".
        let page1Resp = try callMCP(handler, method: "tools/call", params: [
            "name": "list_notifications",
            "arguments": ["limit": 1]
        ])
        let page1Text = try XCTUnwrap(((page1Resp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let page1 = try JSONDecoder().decode(AgentNotificationPageDTO.self, from: Data(page1Text.utf8))
        XCTAssertEqual(page1.items.map(\.id), [visibleID])
        XCTAssertTrue(page1.items[0].body.contains("[email redacted]"))
        XCTAssertFalse(page1.items[0].body.contains("maya@acme.example"))
        XCTAssertTrue(page1.hasMore)
        XCTAssertEqual(page1.nextCursor, "obs_\(visibleID)")

        // Page 2 using cursor returns secondID, never otpID / oldID / hiddenID.
        let page2Resp = try callMCP(handler, method: "tools/call", params: [
            "name": "list_notifications",
            "arguments": ["cursor": page1.nextCursor ?? "", "limit": 1]
        ])
        let page2Text = try XCTUnwrap(((page2Resp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let page2 = try JSONDecoder().decode(AgentNotificationPageDTO.self, from: Data(page2Text.utf8))
        XCTAssertEqual(page2.items.map(\.id), [secondID])
        XCTAssertFalse(page2.hasMore)
        XCTAssertNil(page2.nextCursor)

        // search_people respects redactContacts=true (omits handles).
        let peopleResp = try callMCP(handler, method: "tools/call", params: [
            "name": "search_people",
            "arguments": ["query": "Maya"]
        ])
        let peopleText = try XCTUnwrap(((peopleResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let peopleDTOs = try JSONDecoder().decode([AgentPersonDTO].self, from: Data(peopleText.utf8))
        XCTAssertEqual(peopleDTOs.count, 1)
        XCTAssertTrue(peopleDTOs[0].identities.isEmpty, "Handles must be omitted when redactContacts is enabled.")

        // Verify mcp-audit.db recorded queries with clientName="Claude Code".
        let queries = try auditStore.recentQueries(limit: 10)
        XCTAssertTrue(queries.contains(where: { $0.clientName == "Claude Code" && $0.toolName == "list_notifications" }))
    }

    func testEgressFilterBlocksMultilingualOTPFinancialAndRedactsSensitiveSpansAcrossAllFields() throws {
        let dbURL = directory.appendingPathComponent("egress.db")
        let writer = try CaptureStore(path: dbURL.path)
        let now: Double = 1_760_000_000

        // 1. Multilingual OTPs & authenticator app must be blocked.
        _ = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Auth", subtitle: "", body: "Tu código de verificación es 831 044",
            capturedAt: now - 50, origin: .iphone, channel: .macosAX
        )
        _ = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "1Password", title: "1Password", subtitle: "", body: "Copied 123456",
            capturedAt: now - 45, origin: .mac, channel: .macosAX
        )
        // 2. Financial app and financial cue must be blocked.
        _ = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Chase", title: "Sapphire Alert", subtitle: "", body: "Charge of $142.80 at Blue Bottle",
            capturedAt: now - 40, origin: .iphone, channel: .macosAX
        )
        // 3. Allowed Slack alert with magic link, SSN, email, and phone across title/subtitle/body -> redacted inline.
        let (redactedID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "Contact +1-555-019-2834", subtitle: "owner@acme.example",
            body: "Magic link https://auth.acme.example/magic?token=secret123 SSN 123-45-6789",
            capturedAt: now - 30, origin: .mac, channel: .macosAX
        )

        let roStore = try CaptureStore(readOnlyPath: dbURL.path)
        let policy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Messages", "1Password", "Chase", "Slack"],
            maxLimit: 25,
            maxLookbackHours: 24,
            protections: AgentProtectionFlags(
                blockOTPCodes: true,
                blockFinancialAlerts: true,
                redactSensitiveDetails: true,
                redactContacts: true
            )
        )
        let handler = AgentMCPHandler(
            readService: NotifdexReadService(store: roStore, policy: policy),
            nowProvider: { now }
        )

        let resp = try callMCP(handler, method: "tools/call", params: ["name": "list_notifications", "arguments": [:]])
        let text = try XCTUnwrap(((resp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let page = try JSONDecoder().decode(AgentNotificationPageDTO.self, from: Data(text.utf8))

        XCTAssertEqual(page.items.map(\.id), [redactedID], "OTP, 1Password, and Chase alerts must all be dropped.")
        let item = try XCTUnwrap(page.items.first)
        XCTAssertFalse(text.contains("831 044"))
        XCTAssertFalse(text.contains("secret123"))
        XCTAssertFalse(text.contains("123-45-6789"))
        XCTAssertFalse(text.contains("owner@acme.example"))
        XCTAssertFalse(text.contains("555-019-2834"))
        XCTAssertTrue(item.title.contains("[phone redacted]"))
        XCTAssertTrue(item.subtitle.contains("[email redacted]"))
        XCTAssertTrue(item.body.contains("[link redacted]"))
        XCTAssertTrue(item.body.contains("[number redacted]"))

        // 4. Inline card redaction when blockFinancialAlerts is disabled.
        let cardRedacted = AgentEgressEvaluator.redact(
            "My card ending in 4829 was replaced",
            flags: AgentProtectionFlags(blockOTPCodes: false, blockFinancialAlerts: false, redactSensitiveDetails: true, redactContacts: false)
        )
        XCTAssertTrue(cardRedacted.text.contains("[card redacted]"))
        XCTAssertFalse(cardRedacted.text.contains("4829"))
    }

    func testPerAppFieldVisibilityCustomBlockedWordsAndGlobalWordIgnore() throws {
        let dbURL = directory.appendingPathComponent("per-app.db")
        let writer = try CaptureStore(path: dbURL.path)
        let now: Double = 1_760_000_000

        let (mailSalaryID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Mail", title: "HR", subtitle: "Q3", body: "Salary bands attached",
            capturedAt: now - 50, origin: .mac, channel: .macosAX
        )
        let (slackSalaryID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "#general", subtitle: "Hiring", body: "Salary benchmark doc",
            capturedAt: now - 40, origin: .mac, channel: .macosAX
        )
        let (slackIncidentID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "#ops", subtitle: "", body: "Incident #418 resolved",
            capturedAt: now - 30, origin: .mac, channel: .macosAX
        )
        let (msgID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "Alex Rivera", subtitle: "Mobile", body: "Private dinner text",
            capturedAt: now - 20, origin: .iphone, channel: .macosAX
        )
        _ = mailSalaryID
        _ = slackIncidentID

        let roStore = try CaptureStore(readOnlyPath: dbURL.path)
        let policy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Mail", "Slack", "Messages"],
            maxLimit: 25,
            maxLookbackHours: 168,
            blockedWords: ["salary"],
            appOverrides: [
                "Slack": AgentAppPolicyOverride(
                    fields: .all,
                    protectionMode: .custom,
                    customProtections: AgentProtectionFlags(),
                    includeGlobalBlockedWords: true,
                    ignoredGlobalBlockedWords: ["salary"],
                    blockedWords: ["incident"]
                ),
                "Messages": AgentAppPolicyOverride(
                    fields: .titleOnly,
                    protectionMode: .global
                )
            ]
        )

        let handler = AgentMCPHandler(
            readService: NotifdexReadService(store: roStore, policy: policy),
            nowProvider: { now }
        )
        let resp = try callMCP(handler, method: "tools/call", params: ["name": "list_notifications", "arguments": [:]])
        let text = try XCTUnwrap(((resp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        let page = try JSONDecoder().decode(AgentNotificationPageDTO.self, from: Data(text.utf8))

        // Mail blocked by global "salary"; Slack incident blocked by Slack-only "incident";
        // Slack salary allowed because Slack ignores "salary"; Messages allowed with Title only.
        XCTAssertEqual(page.items.map(\.id), [msgID, slackSalaryID])
        let msgDTO = page.items[0]
        XCTAssertEqual(msgDTO.title, "Alex Rivera")
        XCTAssertEqual(msgDTO.subtitle, "")
        XCTAssertEqual(msgDTO.body, "")
        XCTAssertEqual(msgDTO.hiddenFields, ["subtitle", "body"])
        XCTAssertFalse(text.contains("Private dinner text"))
    }

    func testLegacyV1AgentAccessPolicyDecodesCleanlyAndAuditStorePrunesExpiredEntries() throws {
        let v1JSON = """
        {
          "enabled": true,
          "allowedApps": ["Calendar"],
          "maxLimit": 30
        }
        """
        let decoded = try JSONDecoder().decode(AgentReadPolicy.self, from: Data(v1JSON.utf8))
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertTrue(decoded.enabled)
        XCTAssertEqual(decoded.allowedApps, ["Calendar"])
        XCTAssertEqual(decoded.maxLimit, 30)
        XCTAssertTrue(decoded.protections.blockOTPCodes)

        let auditURL = directory.appendingPathComponent("ttl-audit.db")
        let auditStore = try MCPAuditStore(path: auditURL.path, retentionDays: 7)
        let now: Double = 1_760_000_000
        try auditStore.recordQuery(
            id: "old-q",
            occurredAt: now - (10 * 86_400),
            clientName: "OldClient",
            toolName: "list_notifications",
            argsSummary: "default",
            events: [MCPAuditEventRecord(appLabel: "Slack", decision: .shared, detail: "Old")]
        )
        try auditStore.recordQuery(
            id: "fresh-q",
            occurredAt: now,
            clientName: "FreshClient",
            toolName: "list_notifications",
            argsSummary: "default",
            events: [MCPAuditEventRecord(appLabel: "Slack", decision: .shared, detail: "Fresh")]
        )
        let remaining = try auditStore.recentQueries(limit: 10)
        XCTAssertEqual(remaining.map(\.id), ["fresh-q"])
    }

    func testSetAppAllowedTogglesRepeatedlyAndMigratesLegacyNilAllowlist() {
        var policy = AgentReadPolicy.defaultSecure()
        XCTAssertFalse(policy.isAppAllowed("Slack"))
        XCTAssertFalse(policy.isAppAllowed("Messages"))

        policy.setAppAllowed("Slack", allowed: true, allKnownApps: ["Messages", "Slack", "WhatsApp"])
        XCTAssertTrue(policy.isAppAllowed("Slack"))
        XCTAssertFalse(policy.isAppAllowed("Messages"))

        policy.setAppAllowed("Messages", allowed: true, allKnownApps: ["Messages", "Slack", "WhatsApp"])
        XCTAssertTrue(policy.isAppAllowed("Slack"))
        XCTAssertTrue(policy.isAppAllowed("Messages"))

        policy.setAppAllowed("Slack", allowed: false, allKnownApps: ["Messages", "Slack", "WhatsApp"])
        XCTAssertFalse(policy.isAppAllowed("Slack"))
        XCTAssertTrue(policy.isAppAllowed("Messages"))

        // Legacy v1 unrestricted policy (allowedApps == nil): turning off one app keeps the other known apps on.
        var legacy = AgentReadPolicy(enabled: true, allowedApps: nil)
        XCTAssertTrue(legacy.isAppAllowed("Mail"))
        XCTAssertTrue(legacy.isAppAllowed("Slack"))
        legacy.setAppAllowed("Mail", allowed: false, allKnownApps: ["Mail", "Messages", "Slack"])
        XCTAssertFalse(legacy.isAppAllowed("Mail"))
        XCTAssertTrue(legacy.isAppAllowed("Messages"))
        XCTAssertTrue(legacy.isAppAllowed("Slack"))
    }

    func testBlockedReasonSummariesAndFilteringBySelectedReasons() throws {
        let dbURL = directory.appendingPathComponent("blocked-reasons.db")
        let writer = try CaptureStore(path: dbURL.path)
        let now: Double = 1_760_000_000

        let (titleHiddenID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "Weekly Digest", subtitle: "",
            body: "Summary of updates",
            capturedAt: now - 30, origin: .mac, channel: .macosAX
        )
        try writer.addHideRule(InboxRuleMatch(app: "Slack", field: .title, text: "Weekly Digest"), at: now)

        let (otpID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Messages", title: "BankAuth", subtitle: "",
            body: "Your verification code is 482910",
            capturedAt: now - 20, origin: .iphone, channel: .macosAX
        )
        let (keywordID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Slack", title: "HR", subtitle: "",
            body: "Updated salary band",
            capturedAt: now - 15, origin: .mac, channel: .macosAX
        )
        let (appOffID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Discord", title: "Server", subtitle: "",
            body: "Hello there",
            capturedAt: now - 10, origin: .mac, channel: .macosAX
        )

        let roStore = try CaptureStore(readOnlyPath: dbURL.path)
        let policy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Slack", "Messages"],
            maxLimit: 25,
            maxLookbackHours: 168,
            blockedWords: ["salary"]
        )
        let service = NotifdexReadService(store: roStore, policy: policy)
        let preview = try service.previewRecent(limit: 50, now: now)
        let blockedOnly = preview.filter { !$0.decision.isAllowed }

        let summaries = AgentEgressEvaluator.blockReasonSummaries(for: blockedOnly)
        let summaryByKey = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, $0) })

        XCTAssertEqual(summaryByKey["policy:hide_rule_title"]?.label, "Hidden in Notifdex (Title hide rule)")
        XCTAssertEqual(summaryByKey["policy:hide_rule_title"]?.count, 1)
        XCTAssertEqual(summaryByKey["filter:otp_2fa"]?.count, 1)
        XCTAssertEqual(summaryByKey["policy:not_allowlisted"]?.count, 1)
        XCTAssertEqual(summaryByKey["filter:keyword:blocked word: salary"]?.count, 1)

        // Empty selection returns all blocked items.
        XCTAssertEqual(
            Set(AgentEgressEvaluator.filterBlockedItems(blockedOnly, selectedReasonKeys: []).map(\.id)),
            Set([titleHiddenID, otpID, keywordID, appOffID])
        )
        // Single reason filter isolates Title hide rule.
        XCTAssertEqual(
            AgentEgressEvaluator.filterBlockedItems(blockedOnly, selectedReasonKeys: ["policy:hide_rule_title"]).map(\.id),
            [titleHiddenID]
        )
        // Multi-reason filter returns union of selected reasons.
        XCTAssertEqual(
            Set(AgentEgressEvaluator.filterBlockedItems(
                blockedOnly,
                selectedReasonKeys: ["policy:hide_rule_title", "filter:otp_2fa"]
            ).map(\.id)),
            Set([titleHiddenID, otpID])
        )
    }

    func testBlockHighlightsIdentifyExactMatchedSpansAcrossRulesAndFields() throws {
        let dbURL = directory.appendingPathComponent("blocked-highlights.db")
        let writer = try CaptureStore(path: dbURL.path)
        let now: Double = 1_760_000_000

        let (multiID, _, _) = try writer.recordDirectObservation(
            sourceID: "mac-1:notificationcenter", originDeviceID: "mac-1",
            appLabel: "Chase",
            title: "Security alert",
            subtitle: "Account notice",
            body: "Your verification code is 492817 for Charge of $85.00 and wire transfer salary review",
            capturedAt: now - (10 * 86_400),
            origin: .iphone,
            channel: .macosAX
        )
        try writer.addHideRule(InboxRuleMatch(app: "Chase", field: .title, text: "Security alert"), at: now)

        let roStore = try CaptureStore(readOnlyPath: dbURL.path)
        let policy = AgentReadPolicy(
            enabled: true,
            allowedApps: ["Slack"],
            maxLimit: 25,
            maxLookbackHours: 24,
            blockedWords: ["salary", "\"wire transfer\""]
        )
        let service = NotifdexReadService(store: roStore, policy: policy)
        let preview = try service.previewRecent(limit: 20, now: now)
        let evaluated = try XCTUnwrap(preview.first { $0.id == multiID })
        guard case .blocked(let reasons) = evaluated.decision else {
            return XCTFail("Expected item to be blocked")
        }

        let highlights = AgentEgressEvaluator.blockHighlights(for: evaluated.item.primary, reasons: reasons)

        // Title hide rule highlights the full title.
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .title && $0.ruleID == "policy:hide_rule_title" && $0.matchedText == "Security alert"
        }))
        // App off / banking app highlights the app name.
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .app && $0.ruleID == "policy:not_allowlisted" && $0.matchedText == "Chase"
        }))
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .app && $0.ruleID == "filter:financial" && $0.matchedText == "Chase"
        }))
        // Lookback exceeded marks the timestamp.
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .timestamp && $0.ruleID == "policy:lookback_exceeded"
        }))
        // OTP rule highlights both the cue and the digits in the body.
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .body && $0.ruleID == "filter:otp_2fa" && $0.matchedText.lowercased() == "verification code"
        }))
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .body && $0.ruleID == "filter:otp_2fa" && $0.matchedText == "492817"
        }))
        // Financial cue highlights the charge phrase in the body.
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .body && $0.ruleID == "filter:financial" && $0.matchedText.lowercased() == "charge of $"
        }))
        // Blocked words highlight both single-word and quoted exact phrase matches.
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .body && $0.ruleID == "filter:keyword" && $0.matchedText.lowercased() == "salary"
        }))
        XCTAssertTrue(highlights.contains(where: {
            $0.field == .body && $0.ruleID == "filter:keyword" && $0.matchedText.lowercased() == "wire transfer"
        }))
    }

    private func callMCP(_ handler: AgentMCPHandler, method: String, params: [String: Any]) throws -> [String: Any] {
        let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
        let reqData = try JSONSerialization.data(withJSONObject: req)
        let respData = try XCTUnwrap(handler.handleMessageData(reqData))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: respData) as? [String: Any])
    }
}
