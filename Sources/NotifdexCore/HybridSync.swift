import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum SyncCaptureChannel: String, Codable, Sendable, Equatable {
    case macosAX = "macos_ax"
    case iosShortcuts = "ios_shortcuts"
    case manualTest = "manual_test"
    case remoteSync = "remote_sync"

    public var displayLabel: String {
        switch self {
        case .macosAX: "Mac Notification Center"
        case .iosShortcuts: "iPhone Shortcuts"
        case .manualTest: "Simulated Test"
        case .remoteSync: "Synced"
        }
    }
}

public enum SyncDevicePlatform: String, Codable, Sendable, Equatable {
    case mac
    case iphone
    case ipad
    case watch
    case unknown

    public var displayLabel: String {
        switch self {
        case .mac: "Mac"
        case .iphone: "iPhone"
        case .ipad: "iPad"
        case .watch: "Apple Watch"
        case .unknown: "Device"
        }
    }
}

public enum SyncDeviceStatus: String, Codable, Sendable, Equatable {
    case localOnly = "local_only"
    case paired
    case revoked
}

public struct SyncDeviceRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String { deviceID }
    public let deviceID: String
    public let displayName: String
    public let platform: SyncDevicePlatform
    public let status: SyncDeviceStatus
    public let pairedAt: Double?
    public let revokedAt: Double?
    public let lastSyncedAt: Double?

    public init(
        deviceID: String,
        displayName: String,
        platform: SyncDevicePlatform,
        status: SyncDeviceStatus,
        pairedAt: Double? = nil,
        revokedAt: Double? = nil,
        lastSyncedAt: Double? = nil
    ) {
        self.deviceID = deviceID
        self.displayName = displayName
        self.platform = platform
        self.status = status
        self.pairedAt = pairedAt
        self.revokedAt = revokedAt
        self.lastSyncedAt = lastSyncedAt
    }
}

public struct ObservationProvenance: Equatable, Sendable {
    public let observationID: Int64
    public let syncUUID: String
    public let sourceID: String
    public let origin: NotificationOrigin
    public let channel: SyncCaptureChannel
    public let originDeviceID: String
    public let logicalKey: String
    public let workflowVersion: Int
    public let updatedAt: Double

    public var sourceBadge: String {
        switch channel {
        case .iosShortcuts: "iPhone"
        case .macosAX: origin == .iphone ? "iPhone via Mac" : "Mac"
        case .manualTest: "Test"
        case .remoteSync: origin == .iphone ? "iPhone" : "Mac"
        }
    }
}

public struct HybridInboxItem: Identifiable, Equatable {
    public var id: Int64 { primary.id }
    public let primary: InboxEntry
    public let observationIDs: [Int64]
    public let provenanceBadges: [String]
    public let channels: [SyncCaptureChannel]
}

public enum HybridInboxProjection {
    public static let defaultWindowSeconds: Double = 300

    public struct CollapseCandidate: Equatable {
        public let app: String
        public let title: String
        public let subtitle: String
        public let body: String
        public let capturedAt: Double
        public let sourceID: String

        public init(
            app: String,
            title: String,
            subtitle: String,
            body: String,
            capturedAt: Double,
            sourceID: String
        ) {
            self.app = app
            self.title = title
            self.subtitle = subtitle
            self.body = body
            self.capturedAt = capturedAt
            self.sourceID = sourceID
        }
    }

    /// Counts distinct collapsed alerts using the exact same canonical key, cross-device
    /// source-ID distinction, and `windowSeconds` rules as `collapse(_:provenanceByID:windowSeconds:)`,
    /// without allocating full `HybridInboxItem` wrappers.
    public static func countCollapsed(
        _ candidates: [CollapseCandidate],
        windowSeconds: Double = defaultWindowSeconds
    ) -> Int {
        guard !candidates.isEmpty else { return 0 }
        var groupBucketsByKey: [String: [(capturedAt: Double, sources: Set<String>)]] = [:]
        groupBucketsByKey.reserveCapacity(candidates.count)
        var distinctCount = 0

        for candidate in candidates {
            let key = SyncLogicalKey.make(
                appLabel: candidate.app,
                title: candidate.title,
                subtitle: candidate.subtitle,
                body: candidate.body
            )
            if var buckets = groupBucketsByKey[key],
               let idx = buckets.indices.first(where: { i in
                   !buckets[i].sources.contains(candidate.sourceID)
                       && abs(buckets[i].capturedAt - candidate.capturedAt) <= windowSeconds
               }) {
                buckets[idx].sources.insert(candidate.sourceID)
                groupBucketsByKey[key] = buckets
            } else {
                groupBucketsByKey[key, default: []].append((candidate.capturedAt, [candidate.sourceID]))
                distinctCount += 1
            }
        }
        return distinctCount
    }

    /// Counts distinct collapsed alerts grouped by app using the exact same canonical key,
    /// cross-device source-ID distinction, and `windowSeconds` rules as `collapse(_:provenanceByID:windowSeconds:)`.
    public static func countCollapsedByApp(
        _ candidates: [CollapseCandidate],
        windowSeconds: Double = defaultWindowSeconds
    ) -> [String: Int] {
        guard !candidates.isEmpty else { return [:] }
        var groupBucketsByKey: [String: [(capturedAt: Double, sources: Set<String>)]] = [:]
        groupBucketsByKey.reserveCapacity(candidates.count)
        var countsByApp: [String: Int] = [:]

        for candidate in candidates {
            let key = SyncLogicalKey.make(
                appLabel: candidate.app,
                title: candidate.title,
                subtitle: candidate.subtitle,
                body: candidate.body
            )
            if var buckets = groupBucketsByKey[key],
               let idx = buckets.indices.first(where: { i in
                   !buckets[i].sources.contains(candidate.sourceID)
                       && abs(buckets[i].capturedAt - candidate.capturedAt) <= windowSeconds
               }) {
                buckets[idx].sources.insert(candidate.sourceID)
                groupBucketsByKey[key] = buckets
            } else {
                groupBucketsByKey[key, default: []].append((candidate.capturedAt, [candidate.sourceID]))
                countsByApp[candidate.app, default: 0] += 1
            }
        }
        return countsByApp
    }

    /// Collapses observations of the same logical alert seen by **different** capture sources/devices
    /// within `windowSeconds` while preserving all underlying provenance badges, keeping identical
    /// same-device messages distinct, and never deleting raw rows.
    public static func collapse(
        _ entries: [InboxEntry],
        provenanceByID: [Int64: ObservationProvenance],
        windowSeconds: Double = defaultWindowSeconds
    ) -> [HybridInboxItem] {
        var groups: [HybridInboxItem] = []
        groups.reserveCapacity(entries.count)
        var groupIndicesByKey: [String: [Int]] = [:]
        groupIndicesByKey.reserveCapacity(entries.count)
        var groupSourceIDs: [Set<String>] = []
        groupSourceIDs.reserveCapacity(entries.count)

        for entry in entries {
            let prov = provenanceByID[entry.id]
            // Always compute the canonical logical key from immutable alert fields so
            // pre-upgrade stored logical_key values (e.g. un-normalized phone formats)
            // never prevent cross-device twins from collapsing.
            let key = SyncLogicalKey.make(
                appLabel: entry.app,
                title: entry.title,
                subtitle: entry.subtitle,
                body: entry.body
            )
            let sourceID = prov?.sourceID ?? "local:\(entry.id)"
            let badge = prov?.sourceBadge ?? "Mac"
            let channel = prov?.channel ?? .macosAX

            if let candidateIndices = groupIndicesByKey[key],
               let idx = candidateIndices.first(where: { i in
                   !groupSourceIDs[i].contains(sourceID)
                       && abs(groups[i].primary.capturedAt - entry.capturedAt) <= windowSeconds
               }) {
                let current = groups[idx]
                var badges = current.provenanceBadges
                if !badges.contains(badge) { badges.append(badge) }
                var channels = current.channels
                if !channels.contains(channel) { channels.append(channel) }
                groups[idx] = HybridInboxItem(
                    primary: current.primary,
                    observationIDs: current.observationIDs + [entry.id],
                    provenanceBadges: badges,
                    channels: channels
                )
                groupSourceIDs[idx].insert(sourceID)
            } else {
                let newIndex = groups.count
                groups.append(HybridInboxItem(
                    primary: entry,
                    observationIDs: [entry.id],
                    provenanceBadges: [badge],
                    channels: [channel]
                ))
                groupIndicesByKey[key, default: []].append(newIndex)
                groupSourceIDs.append([sourceID])
            }
        }

        return groups
    }
}

public enum SyncLogicalKey {
    private static let invisibleFormatScalars: CharacterSet = {
        var set = Observation.appLabelDirectionMarks
        set.insert(charactersIn: "\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}")
        return set
    }()

    private static let trimAndInvisibleScalars: CharacterSet =
        CharacterSet.whitespacesAndNewlines.union(invisibleFormatScalars)

    /// Prefix length for canonical notification bodies. iOS APNs truncates long
    /// notification bodies around ~250–256 characters (with or without `...`) while
    /// native macOS desktop apps send 500–700+ characters. Using 160 normalized
    /// characters survives iOS truncation and custom-emoji shortcode expansion while
    /// keeping short and medium messages exact-matched.
    private static let canonicalBodyPrefixLimit = 160

    private static let discordCustomEmojiRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: ":(?=[A-Za-z0-9_~-]{2,32}:)[A-Za-z0-9_~-]*[A-Za-z][A-Za-z0-9_~-]*:"
    )

    private static func strippingInvisibleFormatScalars(_ value: String) -> String {
        String(value.unicodeScalars.filter { !invisibleFormatScalars.contains($0) })
    }

    private static func collapsingWhitespace(_ value: String) -> String {
        value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Canonicalizes Discord notification titles so native macOS Discord desktop
    /// (`Sender (#channel, Category)`) and iOS APNs Discord (`Sender (#channel, Server)`)
    /// collapse to the same key (`Sender (#channel)`), while preserving sender names
    /// containing parentheses and leaving DMs and distinct channels untouched.
    public static func canonicalDiscordTitle(_ rawTitle: String) -> String {
        let cleaned = strippingInvisibleFormatScalars(rawTitle)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.last == ")" else { return cleaned }

        var depth = 0
        var openIndex: String.Index?
        var idx = cleaned.endIndex
        while idx > cleaned.startIndex {
            idx = cleaned.index(before: idx)
            let ch = cleaned[idx]
            if ch == ")" {
                depth += 1
            } else if ch == "(" {
                depth -= 1
                if depth == 0 {
                    openIndex = idx
                    break
                }
            }
        }
        guard let open = openIndex, open > cleaned.startIndex else { return cleaned }
        let beforeOpen = cleaned[..<open]
        guard beforeOpen.last?.isWhitespace == true else { return cleaned }

        let innerStart = cleaned.index(after: open)
        let innerEnd = cleaned.index(before: cleaned.endIndex)
        guard innerStart < innerEnd else { return cleaned }
        let inner = cleaned[innerStart..<innerEnd].trimmingCharacters(in: .whitespacesAndNewlines)

        guard inner.hasPrefix("#") else { return cleaned }
        let sender = beforeOpen.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sender.isEmpty else { return cleaned }

        let channel: String
        if let commaRange = inner.range(of: ",") {
            channel = inner[..<commaRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            channel = inner
        }
        guard !channel.isEmpty else { return cleaned }
        return "\(sender) (\(channel))"
    }

    /// Canonicalizes notification bodies across macOS and iOS by stripping invisible
    /// Unicode bidi/format scalars, collapsing whitespace runs, and prefixing long
    /// bodies (>160 normalized chars) so APNs-truncated iOS alerts match full native
    /// macOS alerts. For Discord, also normalizes `U+FFFC` and `:Shortcode:` custom emojis.
    public static func canonicalBody(_ rawBody: String, canonicalApp: String = "") -> String {
        var text = strippingInvisibleFormatScalars(rawBody)
        if canonicalApp == "discord" {
            text = text.replacingOccurrences(of: "\u{FFFC}", with: " ")
            if let regex = discordCustomEmojiRegex {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
            }
        }
        let collapsed = collapsingWhitespace(text)
        if collapsed.count <= canonicalBodyPrefixLimit {
            return collapsed
        }
        return String(collapsed.prefix(canonicalBodyPrefixLimit))
    }

    /// Canonicalizes phone-number titles (e.g. `+15555550192`, `+1 (555) 555-0192`,
    /// `(555) 555-0192`, and Unicode bidi/NBSP-wrapped variants) while leaving
    /// non-phone display names and short codes unchanged.
    public static func canonicalTitle(_ rawTitle: String) -> String {
        let trimmed = rawTitle.trimmingCharacters(in: trimAndInvisibleScalars)
        guard !trimmed.isEmpty else { return "" }

        let strippedScalars = trimmed.unicodeScalars.filter { !invisibleFormatScalars.contains($0) }
        var hasLeadingPlus = false
        var sawDigitOrPlus = false
        var digits = ""
        digits.reserveCapacity(16)

        for scalar in strippedScalars {
            let v = scalar.value
            if v >= 0x30 && v <= 0x39 { // ASCII '0'...'9'
                digits.unicodeScalars.append(scalar)
                sawDigitOrPlus = true
            } else if v == 0x2B { // '+'
                if sawDigitOrPlus { return trimmed }
                hasLeadingPlus = true
                sawDigitOrPlus = true
            } else if v == 0x20 || v == 0x00A0 || v == 0x28 || v == 0x29 || v == 0x2D
                        || v == 0x2E || v == 0x2F || (v >= 0x2010 && v <= 0x2015) || v == 0x2212 {
                // Allowed phone punctuation: space, NBSP, (), -, ., /, Unicode dashes
                continue
            } else {
                // Any letter, symbol, or non-phone character -> not a pure phone title
                return trimmed
            }
        }

        guard (7...15).contains(digits.count) else { return trimmed }
        if hasLeadingPlus {
            return "+\(digits)"
        }
        if digits.count == 11, digits.first == "1",
           let second = digits.dropFirst().first, ("2"..."9").contains(second) {
            return "+\(digits)"
        }
        if digits.count == 10,
           let first = digits.first, ("2"..."9").contains(first) {
            return "+1\(digits)"
        }
        return digits
    }

    public static func make(appLabel: String, title: String, subtitle: String, body: String) -> String {
        let rawApp = appLabel.trimmingCharacters(in: trimAndInvisibleScalars).lowercased()
        let app = rawApp == "twitter" ? "x" : rawApp

        let resolvedTitle = app == "discord"
            ? canonicalDiscordTitle(title)
            : canonicalTitle(strippingInvisibleFormatScalars(title))
        let resolvedSubtitle = collapsingWhitespace(strippingInvisibleFormatScalars(subtitle))
        let resolvedBody = canonicalBody(body, canonicalApp: app)

        let canonical = [
            app,
            resolvedTitle,
            resolvedSubtitle,
            resolvedBody
        ].joined(separator: "\u{001F}")

        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return String(canonical.hashValue, radix: 16)
        #endif
    }

    public static func canonicalAppName(_ appLabel: String) -> String {
        let stripped = strippingInvisibleFormatScalars(appLabel).trimmingCharacters(in: trimAndInvisibleScalars)
        let lowered = stripped.lowercased()
        if lowered == "twitter" || lowered == "x" {
            return "x"
        }
        return lowered
    }

    /// Strips invisible Unicode directional/format marks and trims surrounding whitespace.
    public static func cleanMatchTitle(_ rawTitle: String) -> String {
        strippingInvisibleFormatScalars(rawTitle).trimmingCharacters(in: trimAndInvisibleScalars)
    }

    /// Evaluates whether an observation's `(app, title)` matches a `person_match_rules` entry
    /// across macOS and iOS, normalizing app labels, stripping invisible Unicode directional/format
    /// marks (such as `U+200E`), trimming whitespace, canonicalizing phone-number titles for exact
    /// matches, and comparing case-insensitively.
    public static func matchesPersonMatchRule(
        obsApp: String,
        obsTitle: String,
        ruleApp: String,
        ruleTitle: String,
        matchMode: PersonMatchMode
    ) -> Bool {
        let canonicalObsApp = canonicalAppName(obsApp)
        let canonicalRuleApp = canonicalAppName(ruleApp)
        guard !canonicalObsApp.isEmpty, !canonicalRuleApp.isEmpty, canonicalObsApp == canonicalRuleApp else {
            return false
        }
        let cleanObsTitle = cleanMatchTitle(obsTitle)
        let cleanRuleTitle = cleanMatchTitle(ruleTitle)
        guard !cleanObsTitle.isEmpty, !cleanRuleTitle.isEmpty else {
            return false
        }
        switch matchMode {
        case .exact:
            return canonicalTitle(cleanObsTitle).lowercased() == canonicalTitle(cleanRuleTitle).lowercased()
        case .startsWith:
            return cleanObsTitle.lowercased().hasPrefix(cleanRuleTitle.lowercased())
        case .endsWith:
            return cleanObsTitle.lowercased().hasSuffix(cleanRuleTitle.lowercased())
        case .contains:
            return cleanObsTitle.lowercased().contains(cleanRuleTitle.lowercased())
        }
    }
}

// MARK: - Cross-Device macOS Forwarding Health Analyzer

public enum MacForwardingHealthStatus: String, Equatable, Sendable {
    case inactive
    case healthy
    case degraded
}

public struct MacForwardingHealthReport: Equatable, Sendable {
    public let status: MacForwardingHealthStatus
    public let affectedApps: [String]
    public let iosOnlyAlertCount: Int
    public let macForwardedAlertCount: Int
    public let summary: String
    public let remediationHint: String?

    public init(
        status: MacForwardingHealthStatus,
        affectedApps: [String],
        iosOnlyAlertCount: Int,
        macForwardedAlertCount: Int,
        summary: String,
        remediationHint: String?
    ) {
        self.status = status
        self.affectedApps = affectedApps
        self.iosOnlyAlertCount = iosOnlyAlertCount
        self.macForwardedAlertCount = macForwardedAlertCount
        self.summary = summary
        self.remediationHint = remediationHint
    }
}

/// Pure, public-API health analyzer mirroring `ForwardingHealthSoundness` in `spec/HybridSync.tla`.
/// Detects when a paired iPhone is syncing recent alerts via iOS Shortcuts for enabled apps while
/// macOS local Accessibility capture has observed zero alerts for those apps in the same window
/// (e.g., macOS `usernotificationsd` `-10814` / stale `appplaceholdersyncd` remote placeholders).
public enum MacForwardingHealthAnalyzer {
    public static func evaluate(
        isPaired: Bool,
        entries: [InboxEntry],
        provenanceByID: [Int64: ObservationProvenance],
        enabledApps: Set<String> = [],
        now: Double = Date().timeIntervalSince1970,
        windowSeconds: Double = 24 * 3600
    ) -> MacForwardingHealthReport {
        guard isPaired else {
            return MacForwardingHealthReport(
                status: .inactive,
                affectedApps: [],
                iosOnlyAlertCount: 0,
                macForwardedAlertCount: 0,
                summary: "Pair iOS & iCloud Sync to monitor macOS iPhone-forwarding health.",
                remediationHint: nil
            )
        }

        let canonicalEnabled = Set(enabledApps.map(SyncLogicalKey.canonicalAppName).filter { !$0.isEmpty })
        let earliest = now - max(0, windowSeconds)
        let recent = entries.filter { entry in
            guard entry.capturedAt >= earliest && entry.capturedAt <= now + 60 else { return false }
            if canonicalEnabled.isEmpty { return true }
            return canonicalEnabled.contains(SyncLogicalKey.canonicalAppName(entry.app))
        }

        var iosCountsByKey: [String: Int] = [:]
        var displayNameByKey: [String: String] = [:]
        var macLocalApps: Set<String> = []
        var macForwardedCount = 0

        for entry in recent {
            let key = SyncLogicalKey.canonicalAppName(entry.app)
            guard !key.isEmpty else { continue }
            if displayNameByKey[key] == nil {
                displayNameByKey[key] = entry.app.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let prov = provenanceByID[entry.id]
            let channel = prov?.channel ?? .macosAX
            switch channel {
            case .iosShortcuts:
                iosCountsByKey[key, default: 0] += 1
            case .macosAX:
                macLocalApps.insert(key)
                if prov?.origin == .iphone {
                    macForwardedCount += 1
                }
            case .manualTest, .remoteSync:
                break
            }
        }

        guard !iosCountsByKey.isEmpty else {
            return MacForwardingHealthReport(
                status: .inactive,
                affectedApps: [],
                iosOnlyAlertCount: 0,
                macForwardedAlertCount: macForwardedCount,
                summary: "No recent iPhone Shortcuts alerts synced in this window.",
                remediationHint: nil
            )
        }

        let missingKeys = iosCountsByKey.keys
            .filter { !macLocalApps.contains($0) }
            .sorted { lhs, rhs in
                (displayNameByKey[lhs] ?? lhs).localizedCaseInsensitiveCompare(displayNameByKey[rhs] ?? rhs) == .orderedAscending
            }

        if missingKeys.isEmpty {
            return MacForwardingHealthReport(
                status: .healthy,
                affectedApps: [],
                iosOnlyAlertCount: 0,
                macForwardedAlertCount: macForwardedCount,
                summary: "Mac Notification Center is receiving alerts for all recently synced iPhone apps.",
                remediationHint: nil
            )
        }

        let affectedApps = missingKeys.map { displayNameByKey[$0] ?? $0 }
        let iosOnlyCount = missingKeys.reduce(0) { $0 + (iosCountsByKey[$1] ?? 0) }
        let appList = affectedApps.joined(separator: ", ")
        return MacForwardingHealthReport(
            status: .degraded,
            affectedApps: affectedApps,
            iosOnlyAlertCount: iosOnlyCount,
            macForwardedAlertCount: macForwardedCount,
            summary: "Mac iPhone-forwarding appears degraded for \(appList) (\(iosOnlyCount) recent iPhone-only alert(s); iOS companion is covering capture).",
            remediationHint: "Check System Settings → Notifications → Allow notifications from iPhone. If an app is missing after a reset, update it in the iPhone App Store or Offload & Reinstall it (iPhone Settings → General → iPhone Storage) to refresh macOS placeholders."
        )
    }
}

// MARK: - Versioned Sync Envelope

public struct SyncedObservationRecord: Codable, Equatable, Sendable {
    public let syncUUID: String
    public let sourceID: String
    public let sourceEventID: String
    public let origin: NotificationOrigin
    public let captureChannel: SyncCaptureChannel
    public let originDeviceID: String
    public let appLabel: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let capturedAt: Double
    public let logicalKey: String
}

public struct SyncedWorkflowRecord: Codable, Equatable, Sendable {
    public let syncUUID: String
    public let isRead: Bool
    public let isFlagged: Bool
    public let saved: Bool
    public let dueAt: Double?
    public let done: Bool
    public let personID: String?
    /// Legacy optional wire field retired in #160 (per-alert workspace routing was replaced by
    /// person-scoped `person_workspaces`). Always exported as `nil` and retained solely for
    /// backward-compatible decoding of v1/pre-#160 CloudKit payloads.
    public let workspaceID: String?
    public let workflowVersion: Int
    public let updatedAt: Double

    public init(
        syncUUID: String,
        isRead: Bool,
        isFlagged: Bool,
        saved: Bool,
        dueAt: Double?,
        done: Bool,
        personID: String?,
        workspaceID: String? = nil,
        workflowVersion: Int,
        updatedAt: Double
    ) {
        self.syncUUID = syncUUID
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.saved = saved
        self.dueAt = dueAt
        self.done = done
        self.personID = personID
        self.workspaceID = workspaceID
        self.workflowVersion = workflowVersion
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        syncUUID = try c.decode(String.self, forKey: .syncUUID)
        isRead = try c.decode(Bool.self, forKey: .isRead)
        isFlagged = try c.decode(Bool.self, forKey: .isFlagged)
        saved = try c.decode(Bool.self, forKey: .saved)
        dueAt = try c.decodeIfPresent(Double.self, forKey: .dueAt)
        done = try c.decode(Bool.self, forKey: .done)
        personID = try c.decodeIfPresent(String.self, forKey: .personID)
        workspaceID = try c.decodeIfPresent(String.self, forKey: .workspaceID)
        workflowVersion = try c.decode(Int.self, forKey: .workflowVersion)
        updatedAt = try c.decode(Double.self, forKey: .updatedAt)
    }
}

/// Privacy-preserving individual hide/restore state marker. Carries zero notification text
/// so locally hidden Mac alerts never leak private content into CloudKit or onto iPhone.
public struct SyncedHiddenAlertRecord: Codable, Equatable, Sendable {
    public let syncUUID: String
    public let logicalKey: String
    public let isHidden: Bool
    public let hiddenVersion: Int
    public let updatedAt: Double

    public init(
        syncUUID: String,
        logicalKey: String,
        isHidden: Bool,
        hiddenVersion: Int,
        updatedAt: Double
    ) {
        self.syncUUID = syncUUID
        self.logicalKey = logicalKey
        self.isHidden = isHidden
        self.hiddenVersion = hiddenVersion
        self.updatedAt = updatedAt
    }
}

public struct SyncedHideRuleRecord: Codable, Equatable, Sendable {
    public let app: String
    public let field: InboxRuleMatch.Field
    public let value: String
    public let enabled: Bool
    public let updatedAt: Double

    public var canonicalKey: String {
        InboxRuleMatch(app: app, field: field, text: value).canonicalSyncKey
    }

    public init(
        app: String,
        field: InboxRuleMatch.Field,
        value: String,
        enabled: Bool = true,
        updatedAt: Double
    ) {
        self.app = app
        self.field = field
        self.value = field == .app ? app : value
        self.enabled = enabled
        self.updatedAt = updatedAt
    }
}

public struct SyncedPersonRecord: Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let updatedAt: Double
    public let pinned: Bool
    public let manualRing: String?
    public let relationshipCategory: String
    public let excludedFromNetwork: Bool
    public let relationshipUpdatedAt: Double
    public let source: String
    public let sourceOrigin: String

    public init(
        id: String,
        displayName: String,
        updatedAt: Double = 0,
        pinned: Bool = false,
        manualRing: String? = nil,
        relationshipCategory: String = "",
        excludedFromNetwork: Bool = false,
        relationshipUpdatedAt: Double = 0,
        source: String = PersonSource.manual.rawValue,
        sourceOrigin: String = ""
    ) {
        self.id = id
        self.displayName = displayName
        self.updatedAt = updatedAt
        self.pinned = pinned
        self.manualRing = manualRing
        self.relationshipCategory = relationshipCategory
        self.excludedFromNetwork = excludedFromNetwork
        self.relationshipUpdatedAt = relationshipUpdatedAt
        self.source = source
        self.sourceOrigin = sourceOrigin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        manualRing = try c.decodeIfPresent(String.self, forKey: .manualRing)
        relationshipCategory = try c.decodeIfPresent(String.self, forKey: .relationshipCategory) ?? ""
        excludedFromNetwork = try c.decodeIfPresent(Bool.self, forKey: .excludedFromNetwork) ?? false
        relationshipUpdatedAt = try c.decodeIfPresent(Double.self, forKey: .relationshipUpdatedAt) ?? 0
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? PersonSource.manual.rawValue
        sourceOrigin = try c.decodeIfPresent(String.self, forKey: .sourceOrigin) ?? ""
    }
}

public struct SyncedIdentityRecord: Codable, Equatable, Sendable {
    public let id: String
    public let personID: String
    public let platform: String
    public let identifier: String
    public let updatedAt: Double

    public init(id: String, personID: String, platform: String, identifier: String, updatedAt: Double) {
        self.id = id
        self.personID = personID
        self.platform = platform
        self.identifier = identifier
        self.updatedAt = updatedAt
    }
}

public struct SyncedPersonMatchRuleRecord: Codable, Equatable, Sendable {
    public let id: String
    public let app: String
    public let title: String
    public let matchMode: PersonMatchMode
    public let personID: String
    public let updatedAt: Double

    public init(
        id: String,
        app: String,
        title: String,
        matchMode: PersonMatchMode = .exact,
        personID: String,
        updatedAt: Double
    ) {
        self.id = id
        self.app = app
        self.title = title
        self.matchMode = matchMode
        self.personID = personID
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, app, title, matchMode, personID, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        app = try c.decode(String.self, forKey: .app)
        title = try c.decode(String.self, forKey: .title)
        matchMode = try c.decodeIfPresent(PersonMatchMode.self, forKey: .matchMode) ?? .exact
        personID = try c.decode(String.self, forKey: .personID)
        updatedAt = try c.decode(Double.self, forKey: .updatedAt)
    }
}

public struct SyncedWorkspaceRecord: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let updatedAt: Double

    public init(id: String, name: String, updatedAt: Double) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
    }
}

public struct SyncedPersonWorkspaceRecord: Codable, Equatable, Sendable {
    public let personID: String
    public let workspaceID: String
    public let updatedAt: Double

    public init(personID: String, workspaceID: String, updatedAt: Double) {
        self.personID = personID
        self.workspaceID = workspaceID
        self.updatedAt = updatedAt
    }
}

public struct SyncedPersonNoteRecord: Codable, Equatable, Sendable {
    public let id: String
    public let personID: String
    public let title: String
    public let body: String
    public let createdAt: Double
    public let updatedAt: Double
}

public struct SyncedNoteFolderRecord: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let updatedAt: Double

    public init(id: String, name: String, updatedAt: Double = 0) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
    }
}

public struct SyncedPersonalNoteRecord: Codable, Equatable, Sendable {
    public let id: String
    public let folderID: String?
    public let title: String
    public let body: String
    public let createdAt: Double
    public let updatedAt: Double
}

public struct SyncedRelationshipTemplateRecord: Codable, Equatable, Sendable {
    public let templateID: String
    public let version: Int
    public let definitionJSON: String

    public init(templateID: String, version: Int, definitionJSON: String) {
        self.templateID = templateID
        self.version = version
        self.definitionJSON = definitionJSON
    }
}

public struct SyncedPersonTemplateRecord: Codable, Equatable, Sendable {
    public let personID: String
    public let templateID: String
    public let version: Int
    public let stageID: String
    public let completedMilestones: [String]
    public let updatedAt: Double

    public init(
        personID: String,
        templateID: String,
        version: Int,
        stageID: String,
        completedMilestones: [String],
        updatedAt: Double
    ) {
        self.personID = personID
        self.templateID = templateID
        self.version = version
        self.stageID = stageID
        self.completedMilestones = completedMilestones
        self.updatedAt = updatedAt
    }
}

public struct SyncedUserPreferences: Codable, Equatable, Sendable {
    public let colorThemeRaw: String?
    public let groupByApp: Bool?
    public let updatedAt: Double

    public init(colorThemeRaw: String? = nil, groupByApp: Bool? = nil, updatedAt: Double) {
        self.colorThemeRaw = colorThemeRaw
        self.groupByApp = groupByApp
        self.updatedAt = updatedAt
    }
}

public struct SyncTombstoneRecord: Codable, Equatable, Sendable {
    public let entityType: String
    public let entityID: String
    public let deletedAt: Double
}

public struct SyncBatch: Codable, Equatable, Sendable {
    public var schemaVersion: Int = 2
    public var senderDeviceID: String
    public var exportedAt: Double
    public var observations: [SyncedObservationRecord]
    public var workflows: [SyncedWorkflowRecord]
    public var people: [SyncedPersonRecord]
    public var personNotes: [SyncedPersonNoteRecord]
    public var noteFolders: [SyncedNoteFolderRecord]
    public var personalNotes: [SyncedPersonalNoteRecord]
    public var tombstones: [SyncTombstoneRecord]
    public var hideRules: [SyncedHideRuleRecord]
    public var customHideRules: [CustomHideRule]
    /// Rules using #440 Sender / Contacts / list conditions, separated from `customHideRules`
    /// so older pre-#440 clients can still decode `SyncBatch` without errors or misreads.
    public var extendedHideRules: [CustomHideRule]
    public var hiddenAlerts: [SyncedHiddenAlertRecord]
    public var identities: [SyncedIdentityRecord]
    public var personMatchRules: [SyncedPersonMatchRuleRecord]
    public var workspaces: [SyncedWorkspaceRecord]
    public var personWorkspaces: [SyncedPersonWorkspaceRecord]
    public var relationshipTemplates: [SyncedRelationshipTemplateRecord]
    public var personTemplates: [SyncedPersonTemplateRecord]
    public var preferences: SyncedUserPreferences?
    public var autoCleanupPolicy: AutoCleanupPolicy?

    public init(
        schemaVersion: Int = 2,
        senderDeviceID: String,
        exportedAt: Double,
        observations: [SyncedObservationRecord] = [],
        workflows: [SyncedWorkflowRecord] = [],
        people: [SyncedPersonRecord] = [],
        personNotes: [SyncedPersonNoteRecord] = [],
        noteFolders: [SyncedNoteFolderRecord] = [],
        personalNotes: [SyncedPersonalNoteRecord] = [],
        tombstones: [SyncTombstoneRecord] = [],
        hideRules: [SyncedHideRuleRecord] = [],
        customHideRules: [CustomHideRule] = [],
        extendedHideRules: [CustomHideRule] = [],
        hiddenAlerts: [SyncedHiddenAlertRecord] = [],
        identities: [SyncedIdentityRecord] = [],
        personMatchRules: [SyncedPersonMatchRuleRecord] = [],
        workspaces: [SyncedWorkspaceRecord] = [],
        personWorkspaces: [SyncedPersonWorkspaceRecord] = [],
        relationshipTemplates: [SyncedRelationshipTemplateRecord] = [],
        personTemplates: [SyncedPersonTemplateRecord] = [],
        preferences: SyncedUserPreferences? = nil,
        autoCleanupPolicy: AutoCleanupPolicy? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.senderDeviceID = senderDeviceID
        self.exportedAt = exportedAt
        self.observations = observations
        self.workflows = workflows
        self.people = people
        self.personNotes = personNotes
        self.noteFolders = noteFolders
        self.personalNotes = personalNotes
        self.tombstones = tombstones
        self.hideRules = hideRules
        self.customHideRules = customHideRules
        self.extendedHideRules = extendedHideRules
        self.hiddenAlerts = hiddenAlerts
        self.identities = identities
        self.personMatchRules = personMatchRules
        self.workspaces = workspaces
        self.personWorkspaces = personWorkspaces
        self.relationshipTemplates = relationshipTemplates
        self.personTemplates = personTemplates
        self.preferences = preferences
        self.autoCleanupPolicy = autoCleanupPolicy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        senderDeviceID = try c.decode(String.self, forKey: .senderDeviceID)
        exportedAt = try c.decode(Double.self, forKey: .exportedAt)
        observations = try c.decodeIfPresent([SyncedObservationRecord].self, forKey: .observations) ?? []
        workflows = try c.decodeIfPresent([SyncedWorkflowRecord].self, forKey: .workflows) ?? []
        people = try c.decodeIfPresent([SyncedPersonRecord].self, forKey: .people) ?? []
        personNotes = try c.decodeIfPresent([SyncedPersonNoteRecord].self, forKey: .personNotes) ?? []
        noteFolders = try c.decodeIfPresent([SyncedNoteFolderRecord].self, forKey: .noteFolders) ?? []
        personalNotes = try c.decodeIfPresent([SyncedPersonalNoteRecord].self, forKey: .personalNotes) ?? []
        tombstones = try c.decodeIfPresent([SyncTombstoneRecord].self, forKey: .tombstones) ?? []
        hideRules = try c.decodeIfPresent([SyncedHideRuleRecord].self, forKey: .hideRules) ?? []
        customHideRules = try c.decodeIfPresent([CustomHideRule].self, forKey: .customHideRules) ?? []
        extendedHideRules = try c.decodeIfPresent([CustomHideRule].self, forKey: .extendedHideRules) ?? []
        hiddenAlerts = try c.decodeIfPresent([SyncedHiddenAlertRecord].self, forKey: .hiddenAlerts) ?? []
        identities = try c.decodeIfPresent([SyncedIdentityRecord].self, forKey: .identities) ?? []
        personMatchRules = try c.decodeIfPresent([SyncedPersonMatchRuleRecord].self, forKey: .personMatchRules) ?? []
        workspaces = try c.decodeIfPresent([SyncedWorkspaceRecord].self, forKey: .workspaces) ?? []
        personWorkspaces = try c.decodeIfPresent([SyncedPersonWorkspaceRecord].self, forKey: .personWorkspaces) ?? []
        relationshipTemplates = try c.decodeIfPresent([SyncedRelationshipTemplateRecord].self, forKey: .relationshipTemplates) ?? []
        personTemplates = try c.decodeIfPresent([SyncedPersonTemplateRecord].self, forKey: .personTemplates) ?? []
        preferences = try c.decodeIfPresent(SyncedUserPreferences.self, forKey: .preferences)
        autoCleanupPolicy = try c.decodeIfPresent(AutoCleanupPolicy.self, forKey: .autoCleanupPolicy)
    }

    /// Deterministic content digest excluding `exportedAt` so unchanged sync runs skip redundant pushes.
    public func contentDigest() -> String {
        var canonical = self
        canonical.exportedAt = 0
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(canonical) else {
            return UUID().uuidString
        }
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return data.base64EncodedString()
        #endif
    }
}

public struct SyncApplySummary: Equatable, Sendable {
    public let insertedObservations: Int
    public let appliedWorkflows: Int
    public let appliedPeople: Int
    public let appliedNotes: Int
    public let appliedTombstones: Int
    public let appliedHideRules: Int
    public let appliedHiddenAlerts: Int
    public let appliedWorkspaces: Int
    public let appliedPreferences: Bool
    public let appliedAutoCleanupPolicy: Bool

    public init(
        insertedObservations: Int,
        appliedWorkflows: Int,
        appliedPeople: Int,
        appliedNotes: Int,
        appliedTombstones: Int,
        appliedHideRules: Int = 0,
        appliedHiddenAlerts: Int = 0,
        appliedWorkspaces: Int = 0,
        appliedPreferences: Bool = false,
        appliedAutoCleanupPolicy: Bool = false
    ) {
        self.insertedObservations = insertedObservations
        self.appliedWorkflows = appliedWorkflows
        self.appliedPeople = appliedPeople
        self.appliedNotes = appliedNotes
        self.appliedTombstones = appliedTombstones
        self.appliedHideRules = appliedHideRules
        self.appliedHiddenAlerts = appliedHiddenAlerts
        self.appliedWorkspaces = appliedWorkspaces
        self.appliedPreferences = appliedPreferences
        self.appliedAutoCleanupPolicy = appliedAutoCleanupPolicy
    }

    public var hasChanges: Bool {
        insertedObservations > 0
            || appliedWorkflows > 0
            || appliedPeople > 0
            || appliedNotes > 0
            || appliedTombstones > 0
            || appliedHideRules > 0
            || appliedHiddenAlerts > 0
            || appliedWorkspaces > 0
            || appliedPreferences
            || appliedAutoCleanupPolicy
    }
}

public struct SyncRunResult: Equatable, Sendable {
    public let pushedObservations: Int
    public let pushedWorkflows: Int
    public let pushedHideRules: Int
    public let applied: SyncApplySummary
    public let syncedAt: Double

    public init(
        pushedObservations: Int,
        pushedWorkflows: Int,
        pushedHideRules: Int = 0,
        applied: SyncApplySummary,
        syncedAt: Double
    ) {
        self.pushedObservations = pushedObservations
        self.pushedWorkflows = pushedWorkflows
        self.pushedHideRules = pushedHideRules
        self.applied = applied
        self.syncedAt = syncedAt
    }
}

public struct SyncPullResult: Sendable {
    public let batches: [SyncBatch]
    public let nextToken: Data?

    public init(batches: [SyncBatch], nextToken: Data?) {
        self.batches = batches
        self.nextToken = nextToken
    }
}

public protocol SyncTransport: Sendable {
    func push(_ batch: SyncBatch) async throws
    func pull(since token: Data?) async throws -> SyncPullResult
}

/// Deterministic in-memory transport modeling a shared CloudKit private zone for TDD.
public actor InMemorySyncTransport: SyncTransport {
    private var storedBatches: [SyncBatch] = []

    public init() {}

    public func push(_ batch: SyncBatch) async throws {
        storedBatches.append(batch)
    }

    public func pull(since token: Data?) async throws -> SyncPullResult {
        let startIndex: Int
        if let token, let str = String(data: token, encoding: .utf8), let parsed = Int(str) {
            startIndex = max(0, min(parsed, storedBatches.count))
        } else {
            startIndex = 0
        }
        let slice = Array(storedBatches[startIndex...])
        let nextToken = Data(String(storedBatches.count).utf8)
        return SyncPullResult(batches: slice, nextToken: nextToken)
    }

    public func allPushedBatches() -> [SyncBatch] {
        storedBatches
    }
}

/// Serializes `CaptureStore` reads/writes performed by `HybridSyncCoordinator` without
/// holding any queue across asynchronous `SyncTransport` network calls.
public protocol SyncStoreExecutor: Sendable {
    func performStoreWork<T: Sendable>(_ work: @escaping @Sendable (CaptureStore) throws -> T) async throws -> T
}

private struct InlineSyncStoreExecutor: SyncStoreExecutor, @unchecked Sendable {
    let store: CaptureStore

    func performStoreWork<T: Sendable>(_ work: @escaping @Sendable (CaptureStore) throws -> T) async throws -> T {
        try work(store)
    }
}

public struct HybridSyncCoordinator {
    private let storeExecutor: any SyncStoreExecutor
    public let transport: any SyncTransport

    public init(store: CaptureStore, transport: any SyncTransport) {
        self.storeExecutor = InlineSyncStoreExecutor(store: store)
        self.transport = transport
    }

    public init(storeExecutor: any SyncStoreExecutor, transport: any SyncTransport) {
        self.storeExecutor = storeExecutor
        self.transport = transport
    }

    @discardableResult
    public func syncNow(localDeviceID: String, at time: Double = Date().timeIntervalSince1970) async throws -> SyncRunResult {
        // Phase 1 (DB): verify pairing, run one-time sync resync check, and read change token.
        let token: Data? = try await storeExecutor.performStoreWork { store in
            guard try store.canDeviceSync(localDeviceID) else {
                throw StoreError(description: "Sync is not active for this device. Enable and pair sync first.")
            }
            try store.ensureV2SyncResyncIfNeeded()
            return try store.syncChangeToken()
        }

        // Phase 2 (Network): pull remote batches without holding the DB writer queue.
        let pullResult = try await transport.pull(since: token)

        struct ExportSnapshotResult: Sendable {
            let outgoing: SyncBatch
            let previousDigest: String?
        }

        // Phase 3a (DB): apply pulled batches, persist change token, and enforce auto-cleanup
        // in bounded write transactions so the DB writer queue yields before snapshot export.
        let applied: SyncApplySummary = try await storeExecutor.performStoreWork { store in
            var totalInserted = 0
            var totalWorkflows = 0
            var totalPeople = 0
            var totalNotes = 0
            var totalTombstones = 0
            var totalHideRules = 0
            var totalHiddenAlerts = 0
            var totalWorkspaces = 0
            var anyPreferences = false
            var anyAutoCleanupPolicy = false

            for remoteBatch in pullResult.batches where remoteBatch.senderDeviceID != localDeviceID {
                let summary = try store.applySyncBatch(remoteBatch, localDeviceID: localDeviceID, at: time)
                totalInserted += summary.insertedObservations
                totalWorkflows += summary.appliedWorkflows
                totalPeople += summary.appliedPeople
                totalNotes += summary.appliedNotes
                totalTombstones += summary.appliedTombstones
                totalHideRules += summary.appliedHideRules
                totalHiddenAlerts += summary.appliedHiddenAlerts
                totalWorkspaces += summary.appliedWorkspaces
                anyPreferences = anyPreferences || summary.appliedPreferences
                anyAutoCleanupPolicy = anyAutoCleanupPolicy || summary.appliedAutoCleanupPolicy
            }

            if let nextToken = pullResult.nextToken {
                try store.saveSyncChangeToken(nextToken)
            }

            // Enforce active synced AutoCleanupPolicy before exporting our outgoing snapshot so
            // paired devices (macOS, iOS, watchOS) converge and overwrite their CloudKit snapshot
            // without expired unprotected alerts.
            _ = try store.pruneExpiredObservationsForAutoCleanup(now: time)

            return SyncApplySummary(
                insertedObservations: totalInserted,
                appliedWorkflows: totalWorkflows,
                appliedPeople: totalPeople,
                appliedNotes: totalNotes,
                appliedTombstones: totalTombstones,
                appliedHideRules: totalHideRules,
                appliedHiddenAlerts: totalHiddenAlerts,
                appliedWorkspaces: totalWorkspaces,
                appliedPreferences: anyPreferences,
                appliedAutoCleanupPolicy: anyAutoCleanupPolicy
            )
        }

        // Phase 3b (DB read snapshot): export outgoing snapshot without holding a SQLite write lock
        // on the normal path, then compute the SHA-256 content digest off the DB writer queue.
        let snapshot: ExportSnapshotResult = try await storeExecutor.performStoreWork { store in
            let outgoing = try store.exportSyncBatch(deviceID: localDeviceID, at: time)
            let previousDigest = try store.lastPushedDigest()
            return ExportSnapshotResult(outgoing: outgoing, previousDigest: previousDigest)
        }

        let digest = snapshot.outgoing.contentDigest()
        let shouldPush = digest != snapshot.previousDigest

        let pushedObs: Int
        let pushedWF: Int
        let pushedRules: Int

        if shouldPush {
            // Phase 4 (Network): push outgoing batch without holding the DB writer queue.
            try await transport.push(snapshot.outgoing)
            // Phase 5 (DB): record pushed digest and sync timestamp.
            try await storeExecutor.performStoreWork { store in
                try store.saveLastPushedDigest(digest)
                try store.markDeviceSynced(localDeviceID, at: time)
            }
            pushedObs = snapshot.outgoing.observations.count
            pushedWF = snapshot.outgoing.workflows.count
            pushedRules = snapshot.outgoing.hideRules.count
                + snapshot.outgoing.customHideRules.count
                + snapshot.outgoing.extendedHideRules.count
        } else {
            try await storeExecutor.performStoreWork { store in
                try store.markDeviceSynced(localDeviceID, at: time)
            }
            pushedObs = 0
            pushedWF = 0
            pushedRules = 0
        }

        return SyncRunResult(
            pushedObservations: pushedObs,
            pushedWorkflows: pushedWF,
            pushedHideRules: pushedRules,
            applied: applied,
            syncedAt: time
        )
    }
}

// MARK: - Automatic Bidirectional Sync Scheduler (mirrors spec/AutoSync.tla)

public enum AutoSyncPhase: String, Equatable, Sendable {
    case idle
    case debouncing
    case running
    case backoff
}

public enum AutoSyncTrigger: String, Equatable, Sendable {
    case localCapture
    case localEdit
    case foreground
    case remotePush
    case periodic
    case manual
}

public enum AutoSyncScheduleDirective: Equatable, Sendable {
    case none
    case runImmediately
    case scheduleAfter(Double)
    case cancelScheduled
}

/// Pure, deterministic state machine mirroring `spec/AutoSync.tla` verbatim.
/// Guarantees `SingleFlight`, `UnpairedNeverSchedules`, `DisabledAutoNeverArmsTimer`,
/// `BackoffBounded`, and `MidSyncTriggerNotDropped`.
public struct AutoSyncStateMachine: Equatable, Sendable {
    public let debounceSeconds: Double
    public let baseBackoffSeconds: Double
    public let maxBackoffSeconds: Double
    public let maxFailureStreak: Int

    public private(set) var paired: Bool = false
    public private(set) var autoEnabled: Bool = true
    public private(set) var phase: AutoSyncPhase = .idle
    public private(set) var pendingTrigger: Bool = false
    public private(set) var failureStreak: Int = 0

    public init(
        debounceSeconds: Double = 3.0,
        baseBackoffSeconds: Double = 10.0,
        maxBackoffSeconds: Double = 300.0,
        maxFailureStreak: Int = 5
    ) {
        self.debounceSeconds = max(0, debounceSeconds)
        self.baseBackoffSeconds = max(0.01, baseBackoffSeconds)
        self.maxBackoffSeconds = max(self.baseBackoffSeconds, maxBackoffSeconds)
        self.maxFailureStreak = max(1, maxFailureStreak)
    }

    public func nextBackoffDelay() -> Double {
        guard failureStreak > 0 else { return debounceSeconds }
        let multiplier = pow(2.0, Double(failureStreak - 1))
        return min(baseBackoffSeconds * multiplier, maxBackoffSeconds)
    }

    @discardableResult
    public mutating func setPaired(_ isPaired: Bool) -> AutoSyncScheduleDirective {
        guard isPaired != paired else { return .none }
        paired = isPaired
        if isPaired {
            if phase == .running {
                pendingTrigger = autoEnabled
                return .none
            }
            if autoEnabled {
                phase = .debouncing
                return .scheduleAfter(debounceSeconds)
            }
            phase = .idle
            return .none
        } else {
            // Revoke: immediately disarm timers & clear pending follow-ups.
            pendingTrigger = false
            failureStreak = 0
            if phase != .running {
                phase = .idle
                return .cancelScheduled
            }
            return .cancelScheduled
        }
    }

    @discardableResult
    public mutating func setAutoEnabled(_ enabled: Bool) -> AutoSyncScheduleDirective {
        guard enabled != autoEnabled else { return .none }
        autoEnabled = enabled
        if !enabled {
            if phase == .debouncing || phase == .backoff {
                phase = .idle
                pendingTrigger = false
                return .cancelScheduled
            }
            return .none
        } else {
            if paired && phase == .idle {
                phase = .debouncing
                return .scheduleAfter(debounceSeconds)
            }
            return .none
        }
    }

    @discardableResult
    public mutating func handleTrigger(_ trigger: AutoSyncTrigger) -> AutoSyncScheduleDirective {
        if trigger == .manual {
            guard paired else { return .none }
            if phase == .running {
                pendingTrigger = true
                return .none
            }
            phase = .running
            pendingTrigger = false
            return .runImmediately
        }

        guard paired && autoEnabled else { return .none }
        switch phase {
        case .idle:
            phase = .debouncing
            return .scheduleAfter(debounceSeconds)
        case .debouncing:
            return .none
        case .running:
            pendingTrigger = true
            return .none
        case .backoff:
            pendingTrigger = true
            return .none
        }
    }

    public mutating func beginScheduledRun() -> Bool {
        guard paired && autoEnabled && (phase == .debouncing || phase == .backoff) else {
            return false
        }
        phase = .running
        pendingTrigger = false
        return true
    }

    @discardableResult
    public mutating func finishSuccess() -> AutoSyncScheduleDirective {
        guard phase == .running else { return .none }
        failureStreak = 0
        if paired && autoEnabled && pendingTrigger {
            phase = .debouncing
            pendingTrigger = false
            return .scheduleAfter(debounceSeconds)
        }
        phase = .idle
        pendingTrigger = false
        return .none
    }

    @discardableResult
    public mutating func finishFailure() -> AutoSyncScheduleDirective {
        guard phase == .running else { return .none }
        if paired && autoEnabled {
            failureStreak = min(failureStreak + 1, maxFailureStreak)
            phase = .backoff
            pendingTrigger = true
            return .scheduleAfter(nextBackoffDelay())
        }
        failureStreak = 0
        phase = .idle
        pendingTrigger = false
        return .none
    }
}

/// Async single-flight debounced sync runner backed by `AutoSyncStateMachine`.
public actor AutoSyncEngine {
    public typealias SyncAction = @Sendable () async throws -> SyncRunResult
    public typealias CompletionCallback = @Sendable (SyncRunResult) -> Void
    public typealias FailureCallback = @Sendable (Error) -> Void
    public typealias PhaseCallback = @Sendable (AutoSyncPhase) -> Void

    private var machine: AutoSyncStateMachine
    private let periodicIntervalSeconds: Double?
    private let syncAction: SyncAction
    private let onSyncCompleted: CompletionCallback?
    private let onSyncFailed: FailureCallback?
    private let onPhaseChanged: PhaseCallback?

    private var scheduledTask: Task<Void, Never>?
    private var periodicTask: Task<Void, Never>?
    private var stopped = false

    public init(
        debounceSeconds: Double = 3.0,
        baseBackoffSeconds: Double = 10.0,
        maxBackoffSeconds: Double = 300.0,
        maxFailureStreak: Int = 5,
        periodicIntervalSeconds: Double? = nil,
        syncAction: @escaping SyncAction,
        onSyncCompleted: CompletionCallback? = nil,
        onSyncFailed: FailureCallback? = nil,
        onPhaseChanged: PhaseCallback? = nil
    ) {
        self.machine = AutoSyncStateMachine(
            debounceSeconds: debounceSeconds,
            baseBackoffSeconds: baseBackoffSeconds,
            maxBackoffSeconds: maxBackoffSeconds,
            maxFailureStreak: maxFailureStreak
        )
        self.periodicIntervalSeconds = periodicIntervalSeconds
        self.syncAction = syncAction
        self.onSyncCompleted = onSyncCompleted
        self.onSyncFailed = onSyncFailed
        self.onPhaseChanged = onPhaseChanged
    }

    public func currentPhase() -> AutoSyncPhase {
        machine.phase
    }

    public func configure(paired: Bool, autoEnabled: Bool) {
        stopped = false
        let d1 = machine.setAutoEnabled(autoEnabled)
        let d2 = machine.setPaired(paired)
        apply(d1)
        apply(d2)
        updatePeriodicLoop()
        onPhaseChanged?(machine.phase)
    }

    public func trigger(_ reason: AutoSyncTrigger) {
        guard !stopped else { return }
        let directive = machine.handleTrigger(reason)
        apply(directive)
        onPhaseChanged?(machine.phase)
    }

    public func stop() {
        stopped = true
        scheduledTask?.cancel()
        scheduledTask = nil
        periodicTask?.cancel()
        periodicTask = nil
        _ = machine.setPaired(false)
        onPhaseChanged?(machine.phase)
    }

    private func apply(_ directive: AutoSyncScheduleDirective) {
        switch directive {
        case .none:
            break
        case .cancelScheduled:
            scheduledTask?.cancel()
            scheduledTask = nil
        case .scheduleAfter(let seconds):
            scheduledTask?.cancel()
            let nanos = UInt64(max(0, seconds) * 1_000_000_000)
            scheduledTask = Task { [weak self] in
                if nanos > 0 {
                    try? await Task.sleep(nanoseconds: nanos)
                }
                guard !Task.isCancelled else { return }
                await self?.runScheduledIfReady()
            }
        case .runImmediately:
            scheduledTask?.cancel()
            scheduledTask = nil
            Task { [weak self] in
                await self?.executeRun()
            }
        }
    }

    private func runScheduledIfReady() async {
        guard !stopped else { return }
        guard machine.beginScheduledRun() else { return }
        onPhaseChanged?(machine.phase)
        await executeRun()
    }

    private func executeRun() async {
        do {
            let result = try await syncAction()
            let next = machine.finishSuccess()
            onPhaseChanged?(machine.phase)
            onSyncCompleted?(result)
            if !stopped {
                apply(next)
            }
        } catch {
            let next = machine.finishFailure()
            onPhaseChanged?(machine.phase)
            onSyncFailed?(error)
            if !stopped {
                apply(next)
            }
        }
    }

    private func updatePeriodicLoop() {
        periodicTask?.cancel()
        periodicTask = nil
        guard !stopped, machine.paired, machine.autoEnabled,
              let interval = periodicIntervalSeconds, interval > 0 else {
            return
        }
        let nanos = UInt64(interval * 1_000_000_000)
        periodicTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled else { break }
                await self?.trigger(.periodic)
            }
        }
    }
}

