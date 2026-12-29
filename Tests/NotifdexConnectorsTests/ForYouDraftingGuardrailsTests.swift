import Foundation
import XCTest
import NotifdexArchive
@testable import NotifdexConnectors

final class ForYouDraftingGuardrailsTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_770_000_000)

    // MARK: - 1. DraftContextCoverage & DraftContextProvenance

    func testDraftContextCoverageRawValuesAndCodableRoundTrip() throws {
        XCTAssertEqual(DraftContextCoverage.threadHistoryTwoWay.rawValue, "thread_history_2way")
        XCTAssertEqual(DraftContextCoverage.threadHistoryPartial.rawValue, "thread_history_partial")
        XCTAssertEqual(
            DraftContextCoverage.incomingNotificationPlusUnconfirmedHandoff.rawValue,
            "incoming_notification_plus_unconfirmed_handoff"
        )
        XCTAssertEqual(DraftContextCoverage.incomingNotificationOnly.rawValue, "incoming_notification_only")

        let allCases: [DraftContextCoverage] = [
            .threadHistoryTwoWay,
            .threadHistoryPartial,
            .incomingNotificationPlusUnconfirmedHandoff,
            .incomingNotificationOnly
        ]
        let encoded = try JSONEncoder().encode(allCases)
        let decoded = try JSONDecoder().decode([DraftContextCoverage].self, from: encoded)
        XCTAssertEqual(decoded, allCases)
    }

    func testProvenanceThreadHistoryTwoWayOfficialAPIAndLocalBridge() {
        let apiInbound = makeMessage(id: "m1", tier: .officialAPI, direction: .inbound, body: "Can you review PR #42?")
        let apiOutbound = makeMessage(id: "m2", tier: .officialAPI, direction: .outbound, body: "On it.")
        let ctxNoStyle = ReplyDraftContext(appID: "GitHub", recentMessages: [apiInbound, apiOutbound])
        XCTAssertEqual(
            ctxNoStyle.provenance,
            DraftContextProvenance(coverage: .threadHistoryTwoWay, caption: "From thread history", isSparse: false)
        )

        let bridgeInbound = makeMessage(id: "m3", tier: .localBridge, direction: .inbound, body: "Dinner at 7?")
        let bridgeOutbound = makeMessage(id: "m4", tier: .localBridge, direction: .outbound, body: "Works for me.")
        let ctxWithStyle = ReplyDraftContext(
            appID: "Messages",
            recentMessages: [bridgeInbound, bridgeOutbound],
            globalStyleNotes: "concise warm"
        )
        XCTAssertEqual(
            DraftContextProvenance.resolve(from: ctxWithStyle),
            DraftContextProvenance(
                coverage: .threadHistoryTwoWay,
                caption: "From thread history + your style",
                isSparse: false
            )
        )
    }

    func testProvenanceUserExportArchiveCaptions() {
        let exportInbound = makeMessage(id: "e1", tier: .userExport, direction: .inbound, body: "Hey, catching up!")
        let exportOutbound = makeMessage(id: "e2", tier: .userExport, direction: .outbound, body: "Great to hear from you.")

        let twoWayExport = ReplyDraftContext(appID: "LinkedIn", recentMessages: [exportInbound, exportOutbound])
        XCTAssertEqual(
            twoWayExport.provenance,
            DraftContextProvenance(coverage: .threadHistoryTwoWay, caption: "From imported archive", isSparse: false)
        )

        let twoWayExportWithStyle = ReplyDraftContext(
            appID: "LinkedIn",
            recentMessages: [exportInbound, exportOutbound],
            personStyleNotes: "warm casual"
        )
        XCTAssertEqual(
            twoWayExportWithStyle.provenance,
            DraftContextProvenance(
                coverage: .threadHistoryTwoWay,
                caption: "From imported archive + your style",
                isSparse: false
            )
        )

        let partialExport = ReplyDraftContext(appID: "WhatsApp", recentMessages: [exportInbound])
        XCTAssertEqual(
            partialExport.provenance,
            DraftContextProvenance(coverage: .threadHistoryPartial, caption: "From imported archive", isSparse: false)
        )

        // Export + unconfirmed handoff still reports imported archive rather than live thread history.
        let handoff = makeMessage(
            id: "h1",
            tier: .notificationObserved,
            direction: .outboundHandoffUnconfirmed,
            body: "Copied draft"
        )
        let exportPlusHandoff = ReplyDraftContext(appID: "WhatsApp", recentMessages: [exportInbound, handoff])
        XCTAssertEqual(
            exportPlusHandoff.provenance,
            DraftContextProvenance(coverage: .threadHistoryPartial, caption: "From imported archive", isSparse: false)
        )
    }

    func testProvenanceThreadHistoryPartialSingleSided() {
        let inboundOnly = makeMessage(id: "p1", tier: .officialAPI, direction: .inbound, body: "Status update?")
        let ctx = ReplyDraftContext(
            appID: "Linear",
            recentMessages: [inboundOnly],
            globalStyleNotes: "concise executive"
        )
        XCTAssertEqual(
            ctx.provenance,
            DraftContextProvenance(
                coverage: .threadHistoryPartial,
                caption: "From thread history + your style",
                isSparse: false
            )
        )
    }

    func testProvenanceIncomingNotificationPlusUnconfirmedHandoff() {
        let handoff = makeMessage(
            id: "h1",
            tier: .notificationObserved,
            direction: .outboundHandoffUnconfirmed,
            body: "Sounds good, will check soon"
        )

        let noStyle = ReplyDraftContext(
            appID: "WhatsApp",
            recentMessages: [handoff],
            notificationBody: "Are you free later?"
        )
        XCTAssertEqual(
            noStyle.provenance,
            DraftContextProvenance(
                coverage: .incomingNotificationPlusUnconfirmedHandoff,
                caption: "From alert + prior handoff",
                isSparse: true
            )
        )

        let withStyle = ReplyDraftContext(
            appID: "WhatsApp",
            recentMessages: [handoff],
            notificationBody: "Are you free later?",
            globalStyleNotes: "brief casual"
        )
        XCTAssertEqual(
            withStyle.provenance,
            DraftContextProvenance(
                coverage: .incomingNotificationPlusUnconfirmedHandoff,
                caption: "From alert + prior handoff + your style",
                isSparse: true
            )
        )
    }

    func testProvenanceIncomingNotificationOnlyAllNotesAndStyleCombinations() {
        let neither = ReplyDraftContext(
            appID: "Messages",
            notificationBody: "Hey!",
            personNotes: "   \n  "
        )
        XCTAssertEqual(
            neither.provenance,
            DraftContextProvenance(coverage: .incomingNotificationOnly, caption: "From alert only", isSparse: true)
        )

        let notesOnly = ReplyDraftContext(
            appID: "Messages",
            notificationBody: "Hey!",
            personNotes: "Met at design offsite"
        )
        XCTAssertEqual(
            notesOnly.provenance,
            DraftContextProvenance(coverage: .incomingNotificationOnly, caption: "From alert + notes", isSparse: true)
        )

        let styleOnly = ReplyDraftContext(
            appID: "Messages",
            notificationBody: "Hey!",
            globalStyleNotes: "brief neutral"
        )
        XCTAssertEqual(
            styleOnly.provenance,
            DraftContextProvenance(
                coverage: .incomingNotificationOnly,
                caption: "From alert + your style",
                isSparse: true
            )
        )

        let notesAndStyle = ReplyDraftContext(
            appID: "Messages",
            notificationBody: "Hey!",
            personNotes: "Met at design offsite",
            personStyleNotes: "warm friendly"
        )
        XCTAssertEqual(
            notesAndStyle.provenance,
            DraftContextProvenance(
                coverage: .incomingNotificationOnly,
                caption: "From alert + notes + your style",
                isSparse: true
            )
        )
    }

    // MARK: - 2. DraftContextAssembler Prompt Envelope Coverage & Sparse Warning

    func testAssemblerEmitsContextCoverageAndSparseWarningWhenIncomingOnly() throws {
        let context = DraftContextAssembler.assemble(
            request: DraftAssemblyRequest(
                appID: "Messages",
                notificationTitle: "Alex",
                notificationBody: "Did you see my last message?",
                senderDisplayName: "Alex Kim",
                personNotes: "Private CRM note: negotiating Q4 renewal"
            ),
            recentMessages: [],
            globalStyleNotes: "concise neutral"
        )

        let envelope = try XCTUnwrap(context.promptEnvelope)
        XCTAssertTrue(envelope.contains("Context Coverage: incoming_notification_only"))
        XCTAssertTrue(
            envelope.contains("Prior thread history is unavailable; NOTIFICATION_PREVIEW may be truncated.")
        )
    }

    func testAssemblerEmitsContextCoverageWithoutSparseWarningWhenHistoryOrHandoffExists() throws {
        let inbound = makeMessage(id: "m1", tier: .officialAPI, direction: .inbound, body: "Ready to merge?")
        let outbound = makeMessage(id: "m2", tier: .officialAPI, direction: .outbound, body: "Checking CI.")
        let twoWayContext = DraftContextAssembler.assemble(
            request: DraftAssemblyRequest(appID: "GitHub", notificationBody: "CI green!"),
            recentMessages: [inbound, outbound]
        )
        let twoWayEnvelope = try XCTUnwrap(twoWayContext.promptEnvelope)
        XCTAssertTrue(twoWayEnvelope.contains("Context Coverage: thread_history_2way"))
        XCTAssertFalse(
            twoWayEnvelope.contains("Prior thread history is unavailable; NOTIFICATION_PREVIEW may be truncated.")
        )

        let handoff = makeMessage(
            id: "h1",
            tier: .notificationObserved,
            direction: .outboundHandoffUnconfirmed,
            body: "Drafted earlier"
        )
        let handoffContext = DraftContextAssembler.assemble(
            request: DraftAssemblyRequest(appID: "WhatsApp", notificationBody: "Ping"),
            recentMessages: [handoff]
        )
        let handoffEnvelope = try XCTUnwrap(handoffContext.promptEnvelope)
        XCTAssertTrue(handoffEnvelope.contains("Context Coverage: incoming_notification_plus_unconfirmed_handoff"))
        XCTAssertFalse(
            handoffEnvelope.contains("Prior thread history is unavailable; NOTIFICATION_PREVIEW may be truncated.")
        )
    }

    // MARK: - 3. AppleFoundationModelsDraftGenerator Instructions & Unframed Fallback Prompt

    func testAppleFoundationModelsSystemInstructionsContainAllGuardrails() {
        let instructions = AppleFoundationModelsDraftGenerator.systemInstructions

        // Grounding & anti-hallucination
        XCTAssertTrue(instructions.contains("Ground every draft strictly in the provided context"))
        XCTAssertTrue(instructions.contains("Never invent prior messages, plans, dates, times, calendar availability, promises, links, or facts"))

        // Sparse incoming-only rule
        XCTAssertTrue(instructions.contains("incoming_notification_only"))
        XCTAssertTrue(instructions.contains("non-committal"))
        XCTAssertTrue(instructions.contains("clarifying question"))

        // Unconfirmed handoff rule
        XCTAssertTrue(instructions.contains("[Me (Handoff)]"))
        XCTAssertTrue(instructions.contains("Me (Unconfirmed Handoff)"))
        XCTAssertTrue(instructions.contains("never assert you definitely sent them"))

        // Private Person Notes rule
        XCTAssertTrue(instructions.contains("Person Notes"))
        XCTAssertTrue(instructions.contains("never quote or reveal private notes verbatim"))
    }

    func testUnframedFallbackPromptDistinguishesUnconfirmedHandoffAndEmitsCoverage() {
        let generator = AppleFoundationModelsDraftGenerator()
        let inbound = makeMessage(id: "m1", tier: .notificationObserved, direction: .inbound, body: "Are we still on?")
        let outbound = makeMessage(id: "m2", tier: .localBridge, direction: .outbound, body: "Yes, confirmed.")
        let handoff = makeMessage(
            id: "m3",
            tier: .notificationObserved,
            direction: .outboundHandoffUnconfirmed,
            body: "Draft copied to clipboard"
        )

        let unframedContext = ReplyDraftContext(
            appID: "WhatsApp",
            recentMessages: [inbound, outbound, handoff],
            notificationBody: "Are we still on?",
            promptEnvelope: nil
        )
        let prompt = generator.buildPrompt(for: unframedContext)

        XCTAssertTrue(prompt.contains("[Them] Are we still on?"))
        XCTAssertTrue(prompt.contains("[Me] Yes, confirmed."))
        XCTAssertTrue(prompt.contains("[Me (Unconfirmed Handoff)] Draft copied to clipboard"))
        XCTAssertFalse(prompt.contains("[Me] Draft copied to clipboard"))
        XCTAssertTrue(prompt.contains("Context Coverage: thread_history_partial"))

        let sparseContext = ReplyDraftContext(
            appID: "Messages",
            recentMessages: [],
            notificationBody: "Quick question",
            promptEnvelope: nil
        )
        let sparsePrompt = generator.buildPrompt(for: sparseContext)
        XCTAssertTrue(sparsePrompt.contains("Context Coverage: incoming_notification_only"))
        XCTAssertTrue(
            sparsePrompt.contains("Prior thread history is unavailable; NOTIFICATION_PREVIEW may be truncated.")
        )
    }

    // MARK: - 4. Zero Private Note Leakage & Zero Fabricated Schedule Claims

    func testGroundedAndLocalGeneratorsNeverEchoPrivatePersonNotesOrFabricateScheduleClaims() async throws {
        let secretNote = "PRIVATE_CRM_NOTE_DO_NOT_LEAK_94821: hesitant on pricing, prefers async"
        let styleVariants = [
            "concise executive, use bullet points, direct next steps",
            "formal professional, detailed",
            "neutral, detailed",
            "casual brief",
            "warm friendly, direct next steps"
        ]
        let forbiddenSchedulePhrases = [
            "tied up",
            "focused block",
            "next block",
            "later today",
            "in the middle of"
        ]

        let grounded = GroundedReplyDraftGenerator()
        let local = LocalDeterministicDraftGenerator()

        for style in styleVariants {
            let context = DraftContextAssembler.assemble(
                request: DraftAssemblyRequest(
                    appID: "Messages",
                    notificationTitle: "Jordan",
                    notificationBody: "Can you check the latest doc when you get a minute?",
                    senderDisplayName: "Jordan Lee",
                    personNotes: secretNote
                ),
                conversationSubject: "Launch Plan",
                recentMessages: [],
                globalStyleNotes: style
            )

            for generator in [grounded as any ReplyDraftGenerating, local as any ReplyDraftGenerating] {
                let result = try await generator.generateDrafts(context: context)
                XCTAssertEqual(result.options.count, 3)
                XCTAssertEqual(Set(result.options.map(\.body)).count, 3, "All 3 options must remain distinct for style: \(style)")

                for option in result.options {
                    XCTAssertFalse(
                        option.body.contains("PRIVATE_CRM_NOTE_DO_NOT_LEAK_94821"),
                        "Private personNotes leaked into draft (\(generator.generatorKind), \(option.label)): \(option.body)"
                    )
                    XCTAssertFalse(
                        option.body.localizedCaseInsensitiveContains("Keeping our context in mind"),
                        "Legacy private-note wrapper leaked into draft: \(option.body)"
                    )
                    XCTAssertFalse(
                        option.body.localizedCaseInsensitiveContains("Context noted:"),
                        "Legacy private-note bullet leaked into draft: \(option.body)"
                    )

                    for forbidden in forbiddenSchedulePhrases {
                        XCTAssertFalse(
                            option.body.localizedCaseInsensitiveContains(forbidden),
                            "Fabricated schedule claim '\(forbidden)' leaked into draft (\(generator.generatorKind), \(option.label), style=\(style)): \(option.body)"
                        )
                    }
                }
            }
        }
    }

    // MARK: - 5. AppleFoundationModelsDraftGenerator.parseOptions Separator & Prefix Parsing

    func testParseOptionsSplitsVariedDashSeparatorsAndStripsPrefixes() {
        let cases: [(name: String, raw: String, expected: [String])] = [
            (
                "spaces around separator lines and CRLF",
                "Sounds good, I will take a look.\r\n  ---  \r\nThanks for flagging — checking now.\r\n----\r\nGot it, will follow up shortly.",
                [
                    "Sounds good, I will take a look.",
                    "Thanks for flagging — checking now.",
                    "Got it, will follow up shortly."
                ]
            ),
            (
                "inline --- separators",
                "Sure thing! --- Let me double check and get back to you. --- Will review soon.",
                [
                    "Sure thing!",
                    "Let me double check and get back to you.",
                    "Will review soon."
                ]
            ),
            (
                "em-dash and spaced dash lines with leading/trailing separators",
                "---\nOption 1:\nGot it, thanks!\n———\n**Option 2:** Checking details now.\n- - -\n3. Will follow up after review.\n---",
                [
                    "Got it, thanks!",
                    "Checking details now.",
                    "Will follow up after review."
                ]
            ),
            (
                "no space after newline separator and numbered headers",
                "1. Quick ack here.\n---2. Follow up here.\n---Suggested Reply 3: Defer here.\n---\n4. Ignored fourth option.",
                [
                    "Quick ack here.",
                    "Follow up here.",
                    "Defer here."
                ]
            )
        ]

        for testCase in cases {
            let options = AppleFoundationModelsDraftGenerator.parseOptions(from: testCase.raw)
            XCTAssertEqual(
                options.map(\.body),
                testCase.expected,
                "Failed parseOptions case: \(testCase.name)"
            )
            XCTAssertLessThanOrEqual(options.count, 3)
            for (idx, option) in options.enumerated() {
                XCTAssertEqual(option.id, "afm::option_\(idx + 1)")
                XCTAssertEqual(option.label, "Suggested Reply \(idx + 1)")
                XCTAssertEqual(option.generatorKind, .appleFoundationModels)
                XCTAssertFalse(option.body.contains("\n---"), "Option body leaked raw separator: \(option.body)")
                XCTAssertFalse(option.body.contains(" --- "), "Option body leaked inline separator: \(option.body)")
            }
        }
    }

    func testParseOptionsStripsMarkdownListPrefixesAndOuterWrappingQuotes() {
        let cases: [(name: String, raw: String, expected: [String])] = [
            (
                "leading markdown list prefixes (-, *, •, 1., 2))",
                "  - Sounds good, thanks!\n---\n* Checking details now.\n---\n• Will follow up soon.",
                [
                    "Sounds good, thanks!",
                    "Checking details now.",
                    "Will follow up soon."
                ]
            ),
            (
                "numbered list prefixes and option labels combined with bullets",
                "1. Quick ack here.\n---\n2) Follow up shortly.\n---\nOption 3:\n- Defer for now.",
                [
                    "Quick ack here.",
                    "Follow up shortly.",
                    "Defer for now."
                ]
            ),
            (
                "outer straight double, curly double, and single quotes",
                "\"Got it, thanks!\"\n---\n“Checking on this now.”\n---\n'Will follow up shortly.'",
                [
                    "Got it, thanks!",
                    "Checking on this now.",
                    "Will follow up shortly."
                ]
            ),
            (
                "combined list prefix and outer quotes with extra whitespace",
                "  - \"Quoted reply.\"  \n---\n*  “Curly quoted reply.” \n---\n1.  'Single quoted reply.'  ",
                [
                    "Quoted reply.",
                    "Curly quoted reply.",
                    "Single quoted reply."
                ]
            ),
            (
                "preserves internal contractions and internal quotes",
                "I'll check \"Phase 1\" now.\n---\n- \"I'll check \"Phase 1\" now.\"\n---\n• 'I'll check \"Phase 1\" now.'",
                [
                    "I'll check \"Phase 1\" now.",
                    "I'll check \"Phase 1\" now.",
                    "I'll check \"Phase 1\" now."
                ]
            ),
            (
                "does not strip separate quoted phrases or non-list decimals/emphasis",
                "\"Phase 1\" is done, moving to \"Phase 2\"\n---\n1.5 hours works for me.\n---\n'Yes' or 'No'",
                [
                    "\"Phase 1\" is done, moving to \"Phase 2\"",
                    "1.5 hours works for me.",
                    "'Yes' or 'No'"
                ]
            ),
            (
                "skips empty bullet or empty quoted segments and trims plain text",
                "  -   \n---\n\"\"\n---\n   \tClean plain text reply.  \n",
                [
                    "Clean plain text reply."
                ]
            )
        ]

        for testCase in cases {
            let options = AppleFoundationModelsDraftGenerator.parseOptions(from: testCase.raw)
            XCTAssertEqual(
                options.map(\.body),
                testCase.expected,
                "Failed parseOptions hardening case: \(testCase.name)"
            )
            for option in options {
                XCTAssertEqual(
                    option.body,
                    option.body.trimmingCharacters(in: .whitespacesAndNewlines),
                    "Option body must have trimmed whitespace: \(option.body)"
                )
            }
        }
    }

    // MARK: - Helpers

    private func makeMessage(
        id: String,
        tier: ArchiveSourceTier,
        direction: ArchiveMessageDirection,
        body: String
    ) -> ArchiveMessage {
        ArchiveMessage(
            messageID: id,
            conversationID: "conv-1",
            providerMessageID: "pm-\(id)",
            sourceTier: tier,
            direction: direction,
            senderHandle: direction == .inbound ? "sender@example.com" : "me",
            bodyPlain: body,
            sentAt: baseDate
        )
    }
}
