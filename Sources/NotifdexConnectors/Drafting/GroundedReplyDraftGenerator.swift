import Foundation
import NotifdexArchive

/// Context-aware, style-guided, 100% offline deterministic reply draft generator (#351).
/// Synthesizes 3 distinct editable draft options ("Quick Reply", "Detailed Reply", "Follow-up")
/// grounded in sanitized conversation context, trusted `personNotes`, and resolved
/// `WritingStyleDirectives` while remaining strictly immune to prompt-injection payloads.
/// Performs zero network I/O and zero PII logging.
public struct GroundedReplyDraftGenerator: ReplyDraftGenerating, Sendable {
    public var generatorKind: ReplyDraftGeneratorKind { .localDeterministic }

    public init() {}

    public func generateDrafts(context: ReplyDraftContext) async throws -> ReplyDraftResult {
        let directives = WritingStyleParser.resolve(
            globalStyleNotes: context.globalStyleNotes,
            personStyleNotes: context.personStyleNotes
        )

        let signals = extractGroundedSignals(from: context)
        let greeting = buildGreeting(firstName: signals.senderFirstName, directives: directives)
        let quickBody = buildQuickReply(signals: signals, directives: directives, greeting: greeting)
        let detailedBody = buildDetailedReply(signals: signals, directives: directives, greeting: greeting)
        let followUpBody = buildFollowUpReply(signals: signals, directives: directives, greeting: greeting)

        let options: [ReplyDraftOption] = [
            ReplyDraftOption(
                id: "grounded::quick_reply",
                label: "Quick Reply",
                body: finalizeDraft(quickBody, directives: directives),
                generatorKind: .localDeterministic
            ),
            ReplyDraftOption(
                id: "grounded::detailed_reply",
                label: "Detailed Reply",
                body: finalizeDraft(detailedBody, directives: directives),
                generatorKind: .localDeterministic
            ),
            ReplyDraftOption(
                id: "grounded::follow_up",
                label: "Follow-up",
                body: finalizeDraft(followUpBody, directives: directives),
                generatorKind: .localDeterministic
            )
        ]

        return ReplyDraftResult(
            options: options,
            generatorKind: .localDeterministic,
            usedStyleScope: context.resolvedStyleScope
        )
    }

    // MARK: - Grounded Signal Extraction (Prompt-Injection Safe)

    private struct GroundedSignals {
        let senderFirstName: String?
        let safeSubject: String?
        let safePersonNoteCue: String?
        let isQuestion: Bool
        let isScheduling: Bool
        let isReviewOrWorkItem: Bool
        let isUrgent: Bool
        let isGitHub: Bool
    }

    private func extractGroundedSignals(from context: ReplyDraftContext) -> GroundedSignals {
        let rawLatestInbound = latestUntrustedText(from: context)
        let safeInbound = PromptInjectionIsolation.stripPromptInjectionDirectives(rawLatestInbound)
        let safeTitle = PromptInjectionIsolation.stripPromptInjectionDirectives(context.notificationTitle ?? "")
        let safeSubjectRaw = PromptInjectionIsolation.stripPromptInjectionDirectives(context.conversationSubject ?? "")

        let combinedSafeLower = [safeInbound, safeTitle, safeSubjectRaw]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()

        let isQuestion = safeInbound.contains("?") || matchesAny(combinedSafeLower, patterns: [
            #"\b(?:can|could|would|will|are|do|did|have)\s+you\b"#,
            #"\b(?:what|when|where|how|which)\s+(?:do|did|is|are|should|would|can)\b"#,
            #"\blet\s+me\s+know\b"#
        ])

        let isScheduling = matchesAny(combinedSafeLower, patterns: [
            #"\b(?:meet|meeting|call|sync|catch\s+up|coffee|lunch|dinner|schedule|calendar|reschedule|slot|time|tomorrow|monday|tuesday|wednesday|thursday|friday)\b"#,
            #"\b\d{1,2}(?::\d{2})?\s*(?:am|pm)\b"#
        ])

        let isGitHub = context.appID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "github"
        let isReviewOrWorkItem = isGitHub || matchesAny(combinedSafeLower, patterns: [
            #"\b(?:pr|pull\s+request|review|issue|merge|deploy|release|spec|doc|draft|feedback|ticket|roadmap|milestone)\b"#
        ])

        let isUrgent = matchesAny(combinedSafeLower, patterns: [
            #"\b(?:urgent|asap|blocked|blocker|outage|incident|critical|failing)\b"#
        ])

        return GroundedSignals(
            senderFirstName: extractSafeFirstName(from: context.senderDisplayName),
            safeSubject: extractSafeSubject(safeSubjectRaw),
            safePersonNoteCue: extractSafePersonNoteCue(from: context.personNotes),
            isQuestion: isQuestion,
            isScheduling: isScheduling,
            isReviewOrWorkItem: isReviewOrWorkItem,
            isUrgent: isUrgent,
            isGitHub: isGitHub
        )
    }

    private func latestUntrustedText(from context: ReplyDraftContext) -> String {
        if let inbound = context.recentMessages.last(where: { $0.direction == .inbound }),
           !inbound.bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return inbound.bodyPlain
        }
        if let body = context.notificationBody,
           !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return body
        }
        if let title = context.notificationTitle,
           !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        return context.conversationSubject ?? ""
    }

    private func extractSafeFirstName(from displayName: String?) -> String? {
        guard let displayName else { return nil }
        let stripped = PromptInjectionIsolation.stripPromptInjectionDirectives(displayName)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        guard let firstToken = stripped.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) else {
            return nil
        }
        let trimmedToken = firstToken.trimmingCharacters(in: CharacterSet.punctuationCharacters)
        guard !trimmedToken.isEmpty,
              trimmedToken.count <= 32,
              !trimmedToken.contains("@"),
              !trimmedToken.contains(":"),
              trimmedToken.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || $0 == "-" || $0 == "'" }) else {
            return nil
        }
        return trimmedToken
    }

    private func extractSafeSubject(_ strippedSubject: String) -> String? {
        let singleLine = strippedSubject
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return nil }
        if singleLine.count <= 48 {
            return "\"\(singleLine)\""
        }
        let truncated = String(singleLine.prefix(45)).trimmingCharacters(in: .whitespacesAndNewlines)
        return truncated.isEmpty ? nil : "\"\(truncated)…\""
    }

    private func extractSafePersonNoteCue(from personNotes: String?) -> String? {
        guard let personNotes else { return nil }
        let sanitized = PromptInjectionIsolation.sanitizeUntrustedText(personNotes, maxChars: 160)
        guard !sanitized.isEmpty else { return nil }
        let firstLine = sanitized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard !firstLine.isEmpty else { return nil }
        let clipped: String
        if firstLine.count <= 72 {
            clipped = firstLine
        } else {
            clipped = String(firstLine.prefix(69)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return clipped.hasSuffix(".") ? String(clipped.dropLast()) : clipped
    }

    // MARK: - Greeting & Punctuation Helpers

    private func buildGreeting(firstName: String?, directives: WritingStyleDirectives) -> String {
        let effectiveStyle: WritingStyleDirectives.GreetingStyle
        if directives.greetingStyle == .automatic {
            switch directives.tone {
            case .executive, .formal:
                effectiveStyle = .formal
            case .neutral:
                effectiveStyle = .standard
            case .casual:
                effectiveStyle = .casual
            case .warm:
                effectiveStyle = .warm
            }
        } else {
            effectiveStyle = directives.greetingStyle
        }

        guard effectiveStyle != .none else { return "" }
        guard let firstName else { return "" }

        switch effectiveStyle {
        case .none:
            return ""
        case .formal:
            return "Hello \(firstName),"
        case .standard, .automatic:
            return "Hi \(firstName),"
        case .casual, .warm:
            return "Hey \(firstName),"
        }
    }

    private func endingPunctuation(for directives: WritingStyleDirectives, enthusiastic: Bool = false) -> String {
        if directives.avoidExclamation {
            return "."
        }
        switch directives.tone {
        case .executive, .formal:
            return "."
        case .neutral:
            return "."
        case .casual:
            return enthusiastic ? "!" : "."
        case .warm:
            return "!"
        }
    }

    private func warmEmojiSuffix(for directives: WritingStyleDirectives) -> String {
        guard directives.allowEmoji && !directives.avoidEmoji else { return "" }
        switch directives.tone {
        case .warm, .casual:
            return " 🙂"
        case .neutral, .formal, .executive:
            return ""
        }
    }

    private func joinGreeting(_ greeting: String, body: String, multiline: Bool) -> String {
        guard !greeting.isEmpty else { return body }
        if multiline {
            return "\(greeting)\n\n\(body)"
        }
        return "\(greeting) \(body)"
    }

    // MARK: - Draft Option Builders

    private func buildQuickReply(
        signals: GroundedSignals,
        directives: WritingStyleDirectives,
        greeting: String
    ) -> String {
        let end = endingPunctuation(for: directives, enthusiastic: true)
        let emoji = warmEmojiSuffix(for: directives)
        let isUltraShort = directives.verbosity == .brief
        let subjectClause = signals.safeSubject.map { " on \($0)" } ?? ""

        let core: String
        switch directives.tone {
        case .executive:
            if signals.isUrgent {
                core = isUltraShort
                    ? "Seen — prioritizing\(subjectClause) now."
                    : "Received — prioritizing\(subjectClause) now and will report back shortly."
            } else if signals.isScheduling {
                core = isUltraShort
                    ? "Checking my calendar now; will confirm shortly."
                    : "Checking my schedule\(subjectClause) now and will confirm a time shortly."
            } else if signals.isQuestion {
                core = isUltraShort
                    ? "On it — confirming and following up shortly."
                    : "Received — confirming the details\(subjectClause) and will reply shortly."
            } else {
                core = isUltraShort
                    ? "Received\(subjectClause) — reviewing shortly."
                    : "Received\(subjectClause). Reviewing now and will share next steps shortly."
            }

        case .formal:
            if signals.isScheduling {
                core = isUltraShort
                    ? "Thank you for reaching out. I will check my schedule and confirm shortly."
                    : "Thank you for reaching out\(subjectClause). I will check my availability and confirm shortly."
            } else if signals.isQuestion {
                core = isUltraShort
                    ? "Thank you for your note. I will confirm the details and get back to you shortly."
                    : "Thank you for your question\(subjectClause). I am reviewing the details and will respond shortly."
            } else {
                core = isUltraShort
                    ? "Thank you for the update\(subjectClause). I will review this shortly."
                    : "Thank you for the update\(subjectClause). I have received your message and will review it shortly."
            }

        case .neutral:
            if signals.isScheduling {
                core = isUltraShort
                    ? "Checking my calendar now — will confirm shortly."
                    : "Thanks for reaching out — checking my calendar\(subjectClause) and will confirm a time soon."
            } else if signals.isQuestion {
                core = isUltraShort
                    ? "Good question — checking now and will reply shortly."
                    : "Thanks for asking — checking the details\(subjectClause) and will follow up shortly."
            } else {
                core = isUltraShort
                    ? "Got it — thanks for the update\(subjectClause)."
                    : "Thanks for the update\(subjectClause) — I saw this and will take a look shortly."
            }

        case .casual:
            if signals.isScheduling {
                core = isUltraShort
                    ? "Checking my calendar now, will confirm soon\(end)\(emoji)"
                    : "Sounds good — let me check my calendar\(subjectClause) and confirm a time soon\(end)\(emoji)"
            } else if signals.isQuestion {
                core = isUltraShort
                    ? "Good question — checking now\(end)\(emoji)"
                    : "Good question — let me double-check\(subjectClause) and get right back to you\(end)\(emoji)"
            } else {
                core = isUltraShort
                    ? "Got it, thanks\(end)\(emoji)"
                    : "Got it, thanks for sending this over\(subjectClause) — I'll take a look soon\(end)\(emoji)"
            }

        case .warm:
            if signals.isScheduling {
                core = isUltraShort
                    ? "Would love to connect — checking my calendar now\(end)\(emoji)"
                    : "So glad you reached out — I'll check my calendar\(subjectClause) and get back to you soon\(end)\(emoji)"
            } else if signals.isQuestion {
                core = isUltraShort
                    ? "Thanks for asking — checking on this for you now\(end)\(emoji)"
                    : "Thanks so much for asking — let me double-check\(subjectClause) and get back to you right away\(end)\(emoji)"
            } else {
                core = isUltraShort
                    ? "Thanks so much for the update\(end)\(emoji)"
                    : "Thanks so much for sending this over\(subjectClause) — really appreciate it and will take a look soon\(end)\(emoji)"
            }
        }

        let useMultiline = directives.tone == .formal && directives.verbosity == .detailed
        return joinGreeting(greeting, body: core, multiline: useMultiline)
    }

    private func buildDetailedReply(
        signals: GroundedSignals,
        directives: WritingStyleDirectives,
        greeting: String
    ) -> String {
        let end = endingPunctuation(for: directives, enthusiastic: false)
        let subjectClause = signals.safeSubject.map { " regarding \($0)" } ?? ""
        let noteSentence: String? = signals.safePersonNoteCue.map { cue in
            switch directives.tone {
            case .executive, .formal:
                return "Keeping our context in mind (\(cue))."
            case .neutral:
                return "Keeping our context in mind (\(cue))."
            case .casual, .warm:
                return "Keeping our context in mind (\(cue))\(end)"
            }
        }

        if directives.bulletPoints {
            var bullets: [String] = []
            if signals.isScheduling {
                bullets.append("- Status: Reviewing availability\(subjectClause).")
                bullets.append("- Next step: I will share 2–3 open times shortly.")
            } else if signals.isReviewOrWorkItem {
                bullets.append("- Status: Reviewing the details\(subjectClause) now.")
                bullets.append("- Next step: I will share concrete feedback and any blockers once verified.")
            } else if signals.isQuestion {
                bullets.append("- Status: Confirming the answer\(subjectClause).")
                bullets.append("- Next step: I will send a full response once I verify the specifics.")
            } else {
                bullets.append("- Status: Received your update\(subjectClause).")
                bullets.append("- Next step: I will review and confirm anything needed from my side.")
            }
            if let cue = signals.safePersonNoteCue {
                bullets.append("- Context noted: \(cue).")
            }
            let intro: String
            switch directives.tone {
            case .executive:
                intro = "Quick summary:"
            case .formal:
                intro = "Thank you for your message. Here is where things stand:"
            case .neutral:
                intro = "Thanks for the update. Here is where things stand:"
            case .casual:
                intro = "Thanks for sending this over — quick rundown:"
            case .warm:
                intro = "Thanks so much for the note — here is where things stand:"
            }
            return joinGreeting(greeting, body: "\(intro)\n\(bullets.joined(separator: "\n"))", multiline: true)
        }

        var sentences: [String] = []
        switch directives.tone {
        case .executive:
            if signals.isScheduling {
                sentences.append("Thanks for coordinating\(subjectClause). I am checking my calendar now and will send open slots shortly.")
            } else if signals.isReviewOrWorkItem {
                sentences.append("I am reviewing\(subjectClause) now and will follow up with a clear decision and any required edits.")
            } else if signals.isQuestion {
                sentences.append("I am verifying the specifics\(subjectClause) and will send a direct answer shortly.")
            } else {
                sentences.append("Thanks for the update\(subjectClause). I am reviewing this now and will align on next steps shortly.")
            }

        case .formal:
            if signals.isScheduling {
                sentences.append("Thank you for reaching out\(subjectClause). I am checking my availability and will send over a few options that work well.")
            } else if signals.isReviewOrWorkItem {
                sentences.append("Thank you for sharing the update\(subjectClause). I am reviewing the details carefully and will provide thorough feedback shortly.")
            } else if signals.isQuestion {
                sentences.append("Thank you for raising this question\(subjectClause). I want to verify every detail before responding so I can give you a complete answer.")
            } else {
                sentences.append("Thank you for the thorough update\(subjectClause). I am reviewing everything on my end and will follow up with any additional thoughts.")
            }

        case .neutral:
            if signals.isScheduling {
                sentences.append("Thanks for coordinating\(subjectClause). I am checking my calendar and will send over a couple of times that work.")
            } else if signals.isReviewOrWorkItem {
                sentences.append("Thanks for flagging this\(subjectClause). I am taking a closer look now and will share feedback once I finish reviewing.")
            } else if signals.isQuestion {
                sentences.append("Thanks for asking\(subjectClause). Let me double-check the details so I can give you an accurate answer.")
            } else {
                sentences.append("Thanks for the update\(subjectClause). I am going through the details now and will let you know if anything else is needed.")
            }

        case .casual:
            if signals.isScheduling {
                sentences.append("Thanks for pinging me\(subjectClause) — I'll check my calendar and toss over a couple times that work\(end)")
            } else if signals.isReviewOrWorkItem {
                sentences.append("Thanks for sending this over\(subjectClause) — I'm looking through it now and will share my thoughts soon\(end)")
            } else if signals.isQuestion {
                sentences.append("Good question\(subjectClause) — let me double-check the details so I give you the right answer\(end)")
            } else {
                sentences.append("Thanks for the heads-up\(subjectClause) — I'm going through it now and will let you know if anything else comes up\(end)")
            }

        case .warm:
            if signals.isScheduling {
                sentences.append("Thanks so much for reaching out\(subjectClause) — I'd love to find a time that works for both of us and will send a few options soon\(end)")
            } else if signals.isReviewOrWorkItem {
                sentences.append("Really appreciate you sharing this\(subjectClause) — I'm taking a close look now and will follow up with thoughtful feedback soon\(end)")
            } else if signals.isQuestion {
                sentences.append("Thanks so much for asking\(subjectClause) — let me double-check the details right away so I can get you a helpful answer\(end)")
            } else {
                sentences.append("Really appreciate the update\(subjectClause) — I'm looking this over now and will get back to you soon\(end)")
            }
        }

        if directives.verbosity != .brief, let noteSentence {
            sentences.append(noteSentence)
        }

        if directives.directActionNextSteps {
            switch directives.tone {
            case .executive, .formal:
                sentences.append("Next step: I will follow up with confirmed ownership and timing.")
            case .neutral, .casual, .warm:
                sentences.append("Next step: I will circle back with a concrete update as soon as I finish checking.")
            }
        } else if directives.verbosity == .detailed {
            switch directives.tone {
            case .executive, .formal:
                sentences.append("Please let me know if there are any additional constraints or deadlines I should factor in.")
            case .neutral:
                sentences.append("Let me know if there is any extra context or timing I should keep in mind.")
            case .casual, .warm:
                sentences.append("Let me know if there's anything else I should keep in mind in the meantime\(end)")
            }
        }

        let multiline = directives.tone == .formal || directives.verbosity == .detailed
        return joinGreeting(greeting, body: sentences.joined(separator: " "), multiline: multiline)
    }

    private func buildFollowUpReply(
        signals: GroundedSignals,
        directives: WritingStyleDirectives,
        greeting: String
    ) -> String {
        let end = endingPunctuation(for: directives, enthusiastic: false)
        let subjectClause = signals.safeSubject.map { " on \($0)" } ?? ""

        let core: String
        switch directives.tone {
        case .executive:
            if directives.directActionNextSteps {
                core = "Tied up through the next block — next step: I will follow up\(subjectClause) later today with a concrete decision."
            } else {
                core = "Currently in a focused block — I will review\(subjectClause) and circle back later today."
            }
        case .formal:
            if directives.directActionNextSteps {
                core = "Thank you for your message. I am tied up at the moment, and as a next step I will follow up\(subjectClause) later today with a full response."
            } else {
                core = "Thank you for your message. I am tied up at the moment, so I will review\(subjectClause) and follow up later today."
            }
        case .neutral:
            if directives.directActionNextSteps {
                core = "I am tied up right now — next step: I will follow up\(subjectClause) later today once I can give this full attention."
            } else {
                core = "I am tied up right now, so I will circle back\(subjectClause) later today once I have a chance to review."
            }
        case .casual:
            if directives.directActionNextSteps {
                core = "In the middle of something right now — next step is I'll circle back\(subjectClause) later today\(end)"
            } else {
                core = "In the middle of something right now, but I'll circle back\(subjectClause) later today\(end)"
            }
        case .warm:
            if directives.directActionNextSteps {
                core = "In the middle of a few things right now, so I'll make sure to circle back\(subjectClause) later today as my next step\(end)"
            } else {
                core = "In the middle of a few things right now, but I'll definitely circle back\(subjectClause) later today\(end)"
            }
        }

        let multiline = directives.tone == .formal && directives.verbosity == .detailed
        return joinGreeting(greeting, body: core, multiline: multiline)
    }

    private func finalizeDraft(_ body: String, directives: WritingStyleDirectives) -> String {
        var finalized = body.trimmingCharacters(in: .whitespacesAndNewlines)

        if directives.avoidExclamation {
            finalized = finalized.replacingOccurrences(of: "!", with: ".")
        }

        if let signOff = directives.signOff, !signOff.isEmpty {
            let cleanSignOff = directives.avoidExclamation
                ? signOff.replacingOccurrences(of: "!", with: ".")
                : signOff
            finalized += "\n\n\(cleanSignOff)"
        }

        return finalized
    }

    private func matchesAny(_ text: String, patterns: [String]) -> Bool {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            if regex.firstMatch(in: text, range: nsRange) != nil {
                return true
            }
        }
        return false
    }
}

public extension ReplyDraftEngine {
    /// Creates the default on-device grounded `ReplyDraftEngine` combining Apple Foundation Models
    /// (when available on-device) with `GroundedReplyDraftGenerator` as both AFM fallback and engine fallback.
    /// Strictly 100% on-device with zero external network egress (#351).
    static func makeOnDeviceGroundedEngine() -> ReplyDraftEngine {
        let grounded = GroundedReplyDraftGenerator()
        return ReplyDraftEngine(
            primaryGenerator: AppleFoundationModelsDraftGenerator(fallback: grounded),
            fallbackGenerator: grounded
        )
    }
}
