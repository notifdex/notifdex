import Foundation

/// Lightweight, read-only snapshot of a captured macOS/iOS notification observation fed into `ArchiveReconciler`.
/// Keeps `NotifdexArchive` strictly decoupled from `NotifdexCore` and guarantees `CaptureStore` is never mutated.
public struct ArchiveObservationDescriptor: Equatable, Hashable, Sendable {
    public let observationID: Int64
    public let appID: String
    public let senderDisplayName: String?
    public let senderHandle: String?
    public let title: String
    public let bodyPreview: String
    public let observedAt: Date
    public let providerThreadID: String?
    public let providerMessageID: String?
    public let sourceURL: URL?

    public init(
        observationID: Int64,
        appID: String,
        senderDisplayName: String? = nil,
        senderHandle: String? = nil,
        title: String,
        bodyPreview: String,
        observedAt: Date,
        providerThreadID: String? = nil,
        providerMessageID: String? = nil,
        sourceURL: URL? = nil
    ) {
        self.observationID = observationID
        self.appID = appID
        self.senderDisplayName = senderDisplayName
        self.senderHandle = senderHandle
        self.title = title
        self.bodyPreview = bodyPreview
        self.observedAt = observedAt
        self.providerThreadID = providerThreadID
        self.providerMessageID = providerMessageID
        self.sourceURL = sourceURL
    }

    /// Combines non-empty trimmed `title` and `subtitle` so repo/issue subjects stored in
    /// notification subtitles are preserved during reconciliation even when `body` is non-empty.
    public static func combinedTitle(title: String, subtitle: String) -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (trimmedTitle.isEmpty, trimmedSubtitle.isEmpty) {
        case (false, false):
            if trimmedTitle.caseInsensitiveCompare(trimmedSubtitle) == .orderedSame {
                return trimmedTitle
            }
            return "\(trimmedTitle) — \(trimmedSubtitle)"
        case (false, true):
            return trimmedTitle
        case (true, false):
            return trimmedSubtitle
        case (true, true):
            return ""
        }
    }
}

/// `PersonChannels`-compatible handle projection derived from an `ArchiveParticipant` (e.g. `github:octocat`).
public struct ArchiveParticipantHandleDescriptor: Equatable, Hashable, Sendable {
    public let channelKind: String
    public let normalizedHandle: String
    public let rawHandle: String
    public let displayName: String

    public init(
        channelKind: String,
        normalizedHandle: String,
        rawHandle: String,
        displayName: String
    ) {
        self.channelKind = channelKind
        self.normalizedHandle = normalizedHandle
        self.rawHandle = rawHandle
        self.displayName = displayName
    }
}

/// Tuning knobs for `ArchiveReconciler` heuristic matching and ambiguity rejection.
public struct ArchiveReconcilerConfiguration: Equatable, Sendable {
    public static let `default` = ArchiveReconcilerConfiguration()

    public let timestampWindowSeconds: TimeInterval
    public let minimumHeuristicConfidence: Double
    public let ambiguityMargin: Double
    public let maxCandidateConversations: Int
    public let maxMessagesPerConversation: Int

    public init(
        timestampWindowSeconds: TimeInterval = 300.0,
        minimumHeuristicConfidence: Double = 0.60,
        ambiguityMargin: Double = 0.05,
        maxCandidateConversations: Int = 500,
        maxMessagesPerConversation: Int = 200
    ) {
        self.timestampWindowSeconds = max(1.0, timestampWindowSeconds)
        self.minimumHeuristicConfidence = min(1.0, max(0.0, minimumHeuristicConfidence))
        self.ambiguityMargin = max(0.0, ambiguityMargin)
        self.maxCandidateConversations = max(1, min(maxCandidateConversations, 500))
        self.maxMessagesPerConversation = max(1, min(maxMessagesPerConversation, 1000))
    }
}

/// Detailed outcome of evaluating or persisting a reconciliation match for an observation.
public struct ArchiveReconciliationResult: Equatable, Sendable {
    public let observationID: Int64
    public let link: ObservationArchiveLink?
    public let wasRejectedAsAmbiguous: Bool

    public init(
        observationID: Int64,
        link: ObservationArchiveLink?,
        wasRejectedAsAmbiguous: Bool = false
    ) {
        self.observationID = observationID
        self.link = link
        self.wasRejectedAsAmbiguous = wasRejectedAsAmbiguous
    }
}

/// Non-destructive reconciler that links captured notification observations to `ArchiveStore` threads/messages.
/// Writes ONLY idempotent rows into `observation_archive_links` in `archive.sqlite` and never mutates observations.
public final class ArchiveReconciler: Sendable {
    public let store: ArchiveStore
    public let configuration: ArchiveReconcilerConfiguration

    public init(
        store: ArchiveStore,
        configuration: ArchiveReconcilerConfiguration = .default
    ) {
        self.store = store
        self.configuration = configuration
    }

    // MARK: - Reconciliation Entry Points

    /// Evaluates `observation` against `ArchiveStore`, persists an idempotent link when uniquely matched,
    /// and returns the persisted `ObservationArchiveLink` (or `nil` if unmatched or ambiguous).
    @discardableResult
    public func reconcile(_ observation: ArchiveObservationDescriptor) throws -> ObservationArchiveLink? {
        try reconcileWithDetails(observation).link
    }

    /// Reconciles a batch of observations in order and returns all persisted links.
    @discardableResult
    public func reconcile(observations: [ArchiveObservationDescriptor]) throws -> [ObservationArchiveLink] {
        var links: [ObservationArchiveLink] = []
        for observation in observations {
            if let link = try reconcile(observation) {
                links.append(link)
            }
        }
        return links
    }

    /// Evaluates `observation`, persists the matched link if non-ambiguous, and returns full result details.
    @discardableResult
    public func reconcileWithDetails(_ observation: ArchiveObservationDescriptor) throws -> ArchiveReconciliationResult {
        let evaluation = try evaluate(observation)
        if let link = evaluation.link {
            try store.upsertObservationLink(link)
        }
        return evaluation
    }

    /// Pure read-only evaluation of `observation` against `ArchiveStore` without writing to the database.
    public func evaluate(_ observation: ArchiveObservationDescriptor) throws -> ArchiveReconciliationResult {
        let trimmedApp = observation.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedApp.isEmpty else {
            return ArchiveReconciliationResult(observationID: observation.observationID, link: nil)
        }

        let allSummaries = try store.listConversations(
            accountID: nil,
            appID: nil,
            limit: configuration.maxCandidateConversations
        )
        let matchingSummaries = allSummaries.filter {
            $0.conversation.appID.caseInsensitiveCompare(trimmedApp) == .orderedSame
        }
        guard !matchingSummaries.isEmpty else {
            return ArchiveReconciliationResult(observationID: observation.observationID, link: nil)
        }

        let candidates = try matchingSummaries.map { summary -> ConversationCandidate in
            let messages = try store.messages(
                conversationID: summary.conversation.conversationID,
                limit: configuration.maxMessagesPerConversation
            )
            return ConversationCandidate(
                conversation: summary.conversation,
                participants: summary.participants,
                messages: messages
            )
        }

        let extractedURLInfo = Self.extractGitHubURLSignals(from: observation)
        let targetThreadID = Self.normalizedThreadID(from: observation.providerThreadID)
            ?? extractedURLInfo?.providerThreadID
        let targetMessageIDs = Self.candidateProviderMessageIDs(
            explicit: observation.providerMessageID,
            extractedFromURL: extractedURLInfo?.providerMessageIDs ?? []
        )

        // Tier 1: Exact provider message ID (explicit or URL comment fragment).
        if !targetMessageIDs.isEmpty {
            if let exactMessageLink = matchByProviderMessageID(
                observation: observation,
                targetMessageIDs: targetMessageIDs,
                targetThreadID: targetThreadID,
                candidates: candidates
            ) {
                return exactMessageLink
            }
        }

        // Tier 2: Exact provider thread ID or GitHub issue/PR URL.
        if let targetThreadID {
            if let threadLink = matchByProviderThreadID(
                observation: observation,
                targetThreadID: targetThreadID,
                candidates: candidates
            ) {
                return threadLink
            }
        }

        // Tier 3: Bounded heuristic (appID + ±5 min window + sender/repo/subject + snippet overlap).
        return matchByHeuristic(observation: observation, candidates: candidates)
    }

    // MARK: - PersonChannels Participant Handle Mapping

    /// Projects an `ArchiveParticipant` (e.g. `github:octocat`) into a `PersonChannels`-compatible handle descriptor.
    public static func handleDescriptor(for participant: ArchiveParticipant) -> ArchiveParticipantHandleDescriptor {
        let normalized = ArchiveHandleNormalizer.normalize(participant.normalizedHandle)
        let providerPrefix: String
        let rawHandle: String

        if let colonIndex = normalized.firstIndex(of: ":") {
            providerPrefix = String(normalized[..<colonIndex])
            rawHandle = String(normalized[normalized.index(after: colonIndex)...])
        } else {
            providerPrefix = ""
            rawHandle = normalized
        }

        let channelKind = canonicalChannelKind(forProvider: providerPrefix)
        let trimmedDisplay = participant.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedDisplay.isEmpty ? rawHandle : trimmedDisplay

        return ArchiveParticipantHandleDescriptor(
            channelKind: channelKind,
            normalizedHandle: normalized,
            rawHandle: rawHandle,
            displayName: displayName
        )
    }

    /// Projects a list of `ArchiveParticipant` records into deduplicated, sorted handle descriptors.
    public static func handleDescriptors(for participants: [ArchiveParticipant]) -> [ArchiveParticipantHandleDescriptor] {
        var seen = Set<String>()
        var descriptors: [ArchiveParticipantHandleDescriptor] = []
        for participant in participants {
            let descriptor = handleDescriptor(for: participant)
            guard !descriptor.normalizedHandle.isEmpty,
                  seen.insert(descriptor.normalizedHandle).inserted else {
                continue
            }
            descriptors.append(descriptor)
        }
        return descriptors.sorted { $0.normalizedHandle < $1.normalizedHandle }
    }

    // MARK: - Private Matching Tiers

    private struct ConversationCandidate {
        let conversation: ArchiveConversation
        let participants: [ArchiveParticipant]
        let messages: [ArchiveMessage]
    }

    private struct ScoredMessageCandidate {
        let conversationID: String
        let message: ArchiveMessage
        let matchMethod: ArchiveLinkMatchMethod
        let confidence: Double
        let timeDelta: TimeInterval
    }

    private func matchByProviderMessageID(
        observation: ArchiveObservationDescriptor,
        targetMessageIDs: Set<String>,
        targetThreadID: String?,
        candidates: [ConversationCandidate]
    ) -> ArchiveReconciliationResult? {
        var matches: [(ArchiveConversation, ArchiveMessage)] = []
        for candidate in candidates {
            if let targetThreadID,
               candidate.conversation.providerThreadID.caseInsensitiveCompare(targetThreadID) != .orderedSame {
                continue
            }
            for message in candidate.messages {
                if targetMessageIDs.contains(message.providerMessageID.lowercased()) {
                    matches.append((candidate.conversation, message))
                }
            }
        }
        guard !matches.isEmpty else { return nil }
        if matches.count > 1 {
            // Multiple accounts synced the same thread/message; disambiguate only if unambiguous.
            return ArchiveReconciliationResult(
                observationID: observation.observationID,
                link: nil,
                wasRejectedAsAmbiguous: true
            )
        }
        let (conversation, message) = matches[0]
        let link = ObservationArchiveLink(
            observationID: observation.observationID,
            archiveMessageID: message.messageID,
            conversationID: conversation.conversationID,
            matchMethod: .providerMessageID,
            confidence: .exact
        )
        return ArchiveReconciliationResult(observationID: observation.observationID, link: link)
    }

    private func matchByProviderThreadID(
        observation: ArchiveObservationDescriptor,
        targetThreadID: String,
        candidates: [ConversationCandidate]
    ) -> ArchiveReconciliationResult? {
        let matchedConversations = candidates.filter {
            $0.conversation.providerThreadID.caseInsensitiveCompare(targetThreadID) == .orderedSame
        }
        guard !matchedConversations.isEmpty else { return nil }
        if matchedConversations.count > 1 {
            return ArchiveReconciliationResult(
                observationID: observation.observationID,
                link: nil,
                wasRejectedAsAmbiguous: true
            )
        }

        let candidate = matchedConversations[0]
        guard !candidate.messages.isEmpty else { return nil }

        if candidate.messages.count == 1 {
            let onlyMessage = candidate.messages[0]
            let link = ObservationArchiveLink(
                observationID: observation.observationID,
                archiveMessageID: onlyMessage.messageID,
                conversationID: candidate.conversation.conversationID,
                matchMethod: .providerThreadID,
                confidence: ArchiveLinkConfidence(0.95)
            )
            return ArchiveReconciliationResult(observationID: observation.observationID, link: link)
        }

        // Select the best message within the exact thread using sender, snippet, and timestamp closeness.
        let normalizedProvider = Self.providerPrefix(forAppID: observation.appID)
        let obsHandles = Self.normalizedObservationHandles(observation: observation, provider: normalizedProvider)
        let obsDisplayName = observation.senderDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var bestMessage = candidate.messages[0]
        var bestScore = -1.0
        var bestDelta = TimeInterval.greatestFiniteMagnitude
        var hasCorroboratingSignal = false

        for message in candidate.messages {
            let delta = abs(message.sentAt.timeIntervalSince(observation.observedAt))
            let handleMatched = Self.matchesSenderHandle(message.senderHandle, observationHandles: obsHandles)
            let displayNameMatched = Self.matchesDisplayName(
                message.senderHandle,
                participants: candidate.participants,
                observationDisplayName: obsDisplayName
            )
            let snippetScore = Self.snippetOverlapScore(preview: observation.bodyPreview, body: message.bodyPlain)

            var score = 0.0
            if delta <= configuration.timestampWindowSeconds {
                score += 0.45 * (1.0 - (delta / configuration.timestampWindowSeconds))
            } else {
                // Soft decay outside window so closest message in an explicitly-identified thread still wins.
                score += 0.10 / (1.0 + delta / 3600.0)
            }
            if handleMatched { score += 0.30 }
            else if displayNameMatched { score += 0.18 }
            score += 0.35 * snippetScore

            if score > bestScore || (score == bestScore && delta < bestDelta) {
                bestScore = score
                bestDelta = delta
                bestMessage = message
                hasCorroboratingSignal = handleMatched || displayNameMatched || snippetScore >= 0.45
                    || delta <= configuration.timestampWindowSeconds
            }
        }

        let confidence = hasCorroboratingSignal ? ArchiveLinkConfidence(0.95) : ArchiveLinkConfidence(0.90)
        let link = ObservationArchiveLink(
            observationID: observation.observationID,
            archiveMessageID: bestMessage.messageID,
            conversationID: candidate.conversation.conversationID,
            matchMethod: .providerThreadID,
            confidence: confidence
        )
        return ArchiveReconciliationResult(observationID: observation.observationID, link: link)
    }

    private func matchByHeuristic(
        observation: ArchiveObservationDescriptor,
        candidates: [ConversationCandidate]
    ) -> ArchiveReconciliationResult {
        let normalizedProvider = Self.providerPrefix(forAppID: observation.appID)
        let obsHandles = Self.normalizedObservationHandles(observation: observation, provider: normalizedProvider)
        let obsDisplayName = observation.senderDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let previewEmpty = observation.bodyPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var scored: [ScoredMessageCandidate] = []

        for candidate in candidates {
            let subjectOrRepoMatch = Self.matchesSubjectOrRepo(
                observationTitle: observation.title,
                observationBody: observation.bodyPreview,
                conversation: candidate.conversation
            )

            for message in candidate.messages {
                let delta = abs(message.sentAt.timeIntervalSince(observation.observedAt))
                guard delta <= configuration.timestampWindowSeconds else {
                    continue
                }

                let timeProximity = 1.0 - (delta / configuration.timestampWindowSeconds)
                let handleMatched = Self.matchesSenderHandle(message.senderHandle, observationHandles: obsHandles)
                let displayNameMatched = Self.matchesDisplayName(
                    message.senderHandle,
                    participants: candidate.participants,
                    observationDisplayName: obsDisplayName
                )
                let senderMatched = handleMatched || displayNameMatched
                let snippetScore = Self.snippetOverlapScore(preview: observation.bodyPreview, body: message.bodyPlain)
                let hasSnippetOverlap = snippetScore >= 0.45

                let matchMethod: ArchiveLinkMatchMethod
                let rawConfidence: Double

                if senderMatched && hasSnippetOverlap {
                    matchMethod = .senderAndSnippet
                    let base = handleMatched ? 0.76 : 0.70
                    let subjectBonus = subjectOrRepoMatch ? 0.06 : 0.0
                    rawConfidence = min(0.92, base + 0.08 * snippetScore + 0.04 * timeProximity + subjectBonus)
                } else if subjectOrRepoMatch && hasSnippetOverlap {
                    matchMethod = .subjectAndTimestamp
                    rawConfidence = min(0.88, 0.68 + 0.12 * snippetScore + 0.08 * timeProximity)
                } else if subjectOrRepoMatch && senderMatched {
                    matchMethod = .subjectAndTimestamp
                    let base = handleMatched ? 0.72 : 0.66
                    rawConfidence = min(0.84, base + 0.10 * timeProximity)
                } else if handleMatched && previewEmpty {
                    matchMethod = .handleAndWindow
                    rawConfidence = min(0.78, 0.64 + 0.14 * timeProximity)
                } else {
                    continue
                }

                guard rawConfidence >= configuration.minimumHeuristicConfidence else {
                    continue
                }

                scored.append(
                    ScoredMessageCandidate(
                        conversationID: candidate.conversation.conversationID,
                        message: message,
                        matchMethod: matchMethod,
                        confidence: rawConfidence,
                        timeDelta: delta
                    )
                )
            }
        }

        guard !scored.isEmpty else {
            return ArchiveReconciliationResult(observationID: observation.observationID, link: nil)
        }

        scored.sort { lhs, rhs in
            if lhs.confidence != rhs.confidence {
                return lhs.confidence > rhs.confidence
            }
            if lhs.timeDelta != rhs.timeDelta {
                return lhs.timeDelta < rhs.timeDelta
            }
            return lhs.message.messageID < rhs.message.messageID
        }

        if scored.count >= 2 {
            let best = scored[0]
            let runnerUp = scored[1]
            if (best.confidence - runnerUp.confidence) < configuration.ambiguityMargin {
                return ArchiveReconciliationResult(
                    observationID: observation.observationID,
                    link: nil,
                    wasRejectedAsAmbiguous: true
                )
            }
        }

        let winner = scored[0]
        let link = ObservationArchiveLink(
            observationID: observation.observationID,
            archiveMessageID: winner.message.messageID,
            conversationID: winner.conversationID,
            matchMethod: winner.matchMethod,
            confidence: ArchiveLinkConfidence(winner.confidence)
        )
        return ArchiveReconciliationResult(observationID: observation.observationID, link: link)
    }

    // MARK: - Private Normalization & Signal Extraction Helpers

    private struct ExtractedURLSignals {
        let providerThreadID: String
        let providerMessageIDs: [String]
    }

    private static func extractGitHubURLSignals(from observation: ArchiveObservationDescriptor) -> ExtractedURLSignals? {
        if let sourceURL = observation.sourceURL,
           let parsed = parseGitHubURL(sourceURL) {
            return parsed
        }
        // Scan title and bodyPreview for an embedded GitHub issue/PR URL if sourceURL was not supplied.
        for candidateText in [observation.title, observation.bodyPreview] {
            if let embedded = findEmbeddedGitHubURL(in: candidateText),
               let parsed = parseGitHubURL(embedded) {
                return parsed
            }
        }
        return nil
    }

    private static func parseGitHubURL(_ url: URL) -> ExtractedURLSignals? {
        guard let host = url.host?.lowercased(),
              host == "github.com" || host == "www.github.com" || host == "api.github.com" else {
            return nil
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        let owner: String
        let repo: String
        let number: Int

        if host == "api.github.com" {
            guard parts.count >= 5,
                  parts[0].lowercased() == "repos",
                  (parts[3].lowercased() == "issues" || parts[3].lowercased() == "pulls"),
                  let parsedNum = Int(parts[4]), parsedNum > 0 else {
                return nil
            }
            owner = parts[1].lowercased()
            repo = parts[2].lowercased()
            number = parsedNum
        } else {
            guard parts.count >= 4,
                  (parts[2].lowercased() == "issues" || parts[2].lowercased() == "pull" || parts[2].lowercased() == "pulls"),
                  let parsedNum = Int(parts[3]), parsedNum > 0 else {
                return nil
            }
            owner = parts[0].lowercased()
            repo = parts[1].lowercased()
            number = parsedNum
        }

        let threadID = "github:\(owner)/\(repo)#\(number)"
        var messageIDs: [String] = []
        if let fragment = url.fragment?.lowercased() {
            if fragment.hasPrefix("issuecomment-") {
                let idPart = String(fragment.dropFirst("issuecomment-".count))
                if !idPart.isEmpty {
                    messageIDs.append("comment:\(idPart)")
                    messageIDs.append(idPart)
                }
            } else if fragment.hasPrefix("discussion_r") {
                let idPart = String(fragment.dropFirst("discussion_r".count))
                if !idPart.isEmpty {
                    messageIDs.append("review_comment:\(idPart)")
                    messageIDs.append(idPart)
                }
            } else if fragment.hasPrefix("issue-") {
                let idPart = String(fragment.dropFirst("issue-".count))
                if !idPart.isEmpty {
                    messageIDs.append("issue:\(idPart)")
                    messageIDs.append(idPart)
                }
            }
        }

        return ExtractedURLSignals(providerThreadID: threadID, providerMessageIDs: messageIDs)
    }

    private static func findEmbeddedGitHubURL(in text: String) -> URL? {
        guard text.localizedCaseInsensitiveContains("github.com/") else { return nil }
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "()[]<>.,;\"'"))
            if cleaned.lowercased().hasPrefix("https://github.com/")
                || cleaned.lowercased().hasPrefix("http://github.com/"),
               let url = URL(string: cleaned) {
                return url
            }
        }
        return nil
    }

    private static func normalizedThreadID(from raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let parsed = parseGitHubURL(url) {
            return parsed.providerThreadID
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("github:") {
            return lower
        }
        if lower.contains("/"), lower.contains("#") {
            return "github:\(lower)"
        }
        return lower
    }

    private static func candidateProviderMessageIDs(
        explicit: String?,
        extractedFromURL: [String]
    ) -> Set<String> {
        var ids = Set<String>()
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            ids.insert(explicit.lowercased())
        }
        for id in extractedFromURL where !id.isEmpty {
            ids.insert(id.lowercased())
        }
        return ids
    }

    private static func providerPrefix(forAppID appID: String) -> String {
        let lower = appID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "twitter" { return "x" }
        return lower
    }

    private static func normalizedObservationHandles(
        observation: ArchiveObservationDescriptor,
        provider: String
    ) -> Set<String> {
        var result = Set<String>()
        if let handle = observation.senderHandle?.trimmingCharacters(in: .whitespacesAndNewlines), !handle.isEmpty {
            let direct = ArchiveHandleNormalizer.normalize(handle)
            result.insert(direct)
            if !provider.isEmpty {
                result.insert(ArchiveHandleNormalizer.normalize(provider: provider, handle: handle))
            }
        }
        return result
    }

    private static func matchesSenderHandle(_ senderHandle: String, observationHandles: Set<String>) -> Bool {
        guard !observationHandles.isEmpty else { return false }
        let normalizedMessageSender = ArchiveHandleNormalizer.normalize(senderHandle)
        if observationHandles.contains(normalizedMessageSender) {
            return true
        }
        if let colonIndex = normalizedMessageSender.firstIndex(of: ":") {
            let bare = String(normalizedMessageSender[normalizedMessageSender.index(after: colonIndex)...])
            if observationHandles.contains(bare) {
                return true
            }
        }
        return false
    }

    private static func matchesDisplayName(
        _ senderHandle: String,
        participants: [ArchiveParticipant],
        observationDisplayName: String?
    ) -> Bool {
        guard let observationDisplayName, !observationDisplayName.isEmpty else { return false }
        let normalizedSender = ArchiveHandleNormalizer.normalize(senderHandle)
        let bareSender: String
        if let colonIndex = normalizedSender.firstIndex(of: ":") {
            bareSender = String(normalizedSender[normalizedSender.index(after: colonIndex)...])
        } else {
            bareSender = normalizedSender
        }
        if observationDisplayName == bareSender || observationDisplayName == "@\(bareSender)" {
            return true
        }
        for participant in participants where participant.normalizedHandle == normalizedSender {
            let candidateName = participant.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !candidateName.isEmpty && candidateName == observationDisplayName {
                return true
            }
        }
        return false
    }

    private static func matchesSubjectOrRepo(
        observationTitle: String,
        observationBody: String,
        conversation: ArchiveConversation
    ) -> Bool {
        let combinedObs = "\(observationTitle) \(observationBody)".lowercased()
        let subject = conversation.subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. Subject substring or strong token overlap
        if subject.count >= 4 {
            if combinedObs.contains(subject) {
                return true
            }
            let titleLower = observationTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if titleLower.count >= 4 && subject.contains(titleLower) {
                return true
            }
            let subjectTokens = normalizedTokens(subject)
            let titleTokens = normalizedTokens(observationTitle)
            if !subjectTokens.isEmpty && !titleTokens.isEmpty {
                let overlap = subjectTokens.intersection(titleTokens).count
                let ratio = Double(overlap) / Double(min(subjectTokens.count, titleTokens.count))
                if ratio >= 0.6 && overlap >= 2 {
                    return true
                }
            }
            // Also inspect subtitle segments when title and subtitle are combined via " — ".
            let titleSegments = observationTitle
                .components(separatedBy: " — ")
                .dropFirst()
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let appLower = conversation.appID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            for segment in titleSegments {
                let segmentLower = segment.lowercased()
                if segmentLower.count >= 4 && segmentLower != appLower && subject.contains(segmentLower) {
                    return true
                }
                let segmentTokens = normalizedTokens(segment)
                if !subjectTokens.isEmpty && !segmentTokens.isEmpty {
                    let overlap = subjectTokens.intersection(segmentTokens).count
                    let ratio = Double(overlap) / Double(min(subjectTokens.count, segmentTokens.count))
                    if ratio >= 0.6 && overlap >= 2 {
                        return true
                    }
                }
            }
        }

        // 2. Repo + issue/PR number from `providerThreadID` (e.g. `github:owner/repo#42`)
        let threadID = conversation.providerThreadID.lowercased()
        let bareThread = threadID.hasPrefix("github:") ? String(threadID.dropFirst("github:".count)) : threadID
        if bareThread.contains("/"), bareThread.contains("#") {
            if combinedObs.contains(bareThread) {
                return true
            }
            if let hashIdx = bareThread.lastIndex(of: "#") {
                let repoSlug = String(bareThread[..<hashIdx])
                let numberToken = String(bareThread[hashIdx...]) // "#42"
                if combinedObs.contains(repoSlug) && combinedObs.contains(numberToken) {
                    return true
                }
            }
        }

        return false
    }

    private static func snippetOverlapScore(preview: String, body: String) -> Double {
        let normalizedPreview = collapseWhitespace(preview).lowercased()
        let normalizedBody = collapseWhitespace(body).lowercased()
        guard !normalizedPreview.isEmpty, !normalizedBody.isEmpty else { return 0.0 }

        // Direct substring containment (handles truncated notification previews cleanly).
        if normalizedPreview.count >= 6 && normalizedBody.contains(normalizedPreview) {
            return 1.0
        }
        if normalizedBody.count >= 6 && normalizedPreview.contains(normalizedBody) {
            return 1.0
        }

        // Strip trailing ellipsis (`...` or `…`) often appended by notification banners.
        let trimmedEllipsis = normalizedPreview
            .trimmingCharacters(in: CharacterSet(charactersIn: ".… "))
        if trimmedEllipsis.count >= 6 && normalizedBody.contains(trimmedEllipsis) {
            return 0.95
        }

        let previewTokens = normalizedTokens(normalizedPreview)
        let bodyTokens = normalizedTokens(normalizedBody)
        guard !previewTokens.isEmpty, !bodyTokens.isEmpty else { return 0.0 }

        let overlap = previewTokens.intersection(bodyTokens).count
        let containment = Double(overlap) / Double(previewTokens.count)
        let jaccard = Double(overlap) / Double(previewTokens.union(bodyTokens).count)
        return max(containment * 0.85, jaccard)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func normalizedTokens(_ text: String) -> Set<String> {
        let parts = text.lowercased().split { ch in
            !(ch.isLetter || ch.isNumber)
        }
        return Set(parts.map(String.init).filter { $0.count >= 3 })
    }

    private static func canonicalChannelKind(forProvider provider: String) -> String {
        switch provider.lowercased() {
        case "github":
            return "GitHub"
        case "x", "twitter":
            return "X"
        case "gmail", "email", "mail":
            return "Gmail"
        case "whatsapp":
            return "WhatsApp"
        case "messages", "imessage", "sms":
            return "Messages"
        case "slack":
            return "Slack"
        case "discord":
            return "Discord"
        case "linkedin":
            return "LinkedIn"
        case "":
            return "Unknown"
        default:
            return provider.prefix(1).uppercased() + provider.dropFirst().lowercased()
        }
    }
}
