import Foundation
import NotifdexConnectors
import NotifdexCore

/// Result of partitioning inbox items into actionable "For You" items waiting on the user
/// vs. automated, read, or quiet items tucked into the Inbox footer.
struct ForYouQueuePartition: Equatable {
    let waitingItems: [HybridInboxItem]
    let quietItems: [HybridInboxItem]

    var waitingCount: Int { waitingItems.count }
    var quietCount: Int { quietItems.count }
}

/// Deterministic, honest 3-tier CTA presentation derived directly from `ReplyRoutePlan`.
struct ForYouCardCTAState: Equatable {
    let tier: ReplyCTATier
    let primaryLabel: String
    let primarySystemImage: String
    let secondaryOpenLabel: String?
    let secondaryOpenURL: URL?
    let secondaryOpenFallbackURL: URL?

    static func resolve(from plan: ReplyRoutePlan?) -> ForYouCardCTAState {
        guard let plan else {
            return ForYouCardCTAState(
                tier: .copyDraft,
                primaryLabel: "Copy draft",
                primarySystemImage: "doc.on.clipboard",
                secondaryOpenLabel: nil,
                secondaryOpenURL: nil,
                secondaryOpenFallbackURL: nil
            )
        }

        let symbol: String
        switch plan.ctaTier {
        case .directAPI:
            symbol = "paperplane.fill"
        case .copyAndOpenChat:
            symbol = "arrow.up.forward.app"
        case .copyDraft:
            symbol = "doc.on.clipboard"
        }

        return ForYouCardCTAState(
            tier: plan.ctaTier,
            primaryLabel: plan.primaryActionLabel,
            primarySystemImage: symbol,
            secondaryOpenLabel: plan.secondaryOpenLabel,
            secondaryOpenURL: plan.secondaryOpenURL,
            secondaryOpenFallbackURL: plan.secondaryOpenFallbackURL
        )
    }
}

/// Pure, deterministic ranking & filtering engine for the iOS `For You` tab.
enum ForYouQueueEngine {
    private static let automatedSenderTokens: [String] = [
        "noreply", "no-reply", "donotreply", "do-not-reply",
        "notifications@", "automated", "mailer-daemon", "system alert"
    ]

    private static let automatedContentTokens: [String] = [
        "verification code", "one-time passcode", "security code", "2fa code", "otp",
        "your package", "out for delivery", "has been delivered", "tracking number",
        "receipt for your", "order confirmed", "weekly digest", "daily digest",
        "unsubscribe", "backup complete", "low battery", "storage almost full"
    ]

    private static let quietApps: Set<String> = [
        "calendar", "reminders", "weather", "news", "app store", "wallet", "find my", "home", "clock"
    ]

    /// Partitions `items` into ranked actionable threads waiting on the user and quiet/automated items.
    static func partition(_ items: [HybridInboxItem]) -> ForYouQueuePartition {
        var waiting: [HybridInboxItem] = []
        var quiet: [HybridInboxItem] = []

        for item in items {
            let entry = item.primary
            if entry.individuallyHidden || entry.filtered || entry.isRead || entry.done || isLikelyAutomatedOrQuiet(entry) {
                quiet.append(item)
            } else {
                waiting.append(item)
            }
        }

        waiting.sort { lhs, rhs in
            let lhsScore = priorityScore(for: lhs.primary)
            let rhsScore = priorityScore(for: rhs.primary)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }
            if lhs.primary.capturedAt != rhs.primary.capturedAt {
                return lhs.primary.capturedAt > rhs.primary.capturedAt
            }
            return lhs.id > rhs.id
        }

        return ForYouQueuePartition(waitingItems: waiting, quietItems: quiet)
    }

    static func isLikelyAutomatedOrQuiet(_ entry: InboxEntry) -> Bool {
        let normalizedApp = CaptureNormalizer.normalizeAppLabel(entry.app).lowercased()
        if quietApps.contains(normalizedApp) {
            return true
        }

        let senderHaystack = "\(entry.title) \(entry.subtitle)".lowercased()
        if automatedSenderTokens.contains(where: { senderHaystack.contains($0) }) {
            return true
        }

        let bodyHaystack = "\(entry.title) \(entry.subtitle) \(entry.body)".lowercased()
        if automatedContentTokens.contains(where: { bodyHaystack.contains($0) }) {
            return true
        }

        return false
    }

    private static func priorityScore(for entry: InboxEntry) -> Int {
        var score = 0
        if entry.isFlagged { score += 30 }
        if entry.dueAt != nil && !entry.done { score += 20 }
        if entry.personID != nil && !(entry.personID?.isEmpty ?? true) { score += 10 }
        if entry.saved { score += 5 }
        return score
    }

    static func senderInitials(for entry: InboxEntry) -> String {
        let raw = entry.personName.isEmpty ? entry.title : entry.personName
        let words = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" })
            .prefix(2)
        let letters = words.compactMap { $0.first.map(String.init) }.joined().uppercased()
        if !letters.isEmpty {
            return letters
        }
        let fallback = entry.app.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1).uppercased()
        return fallback.isEmpty ? "?" : fallback
    }
}
