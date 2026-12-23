import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Provenance of a person record in Notifdex.
public enum PersonSource: String, Codable, Equatable, Hashable, Sendable {
    case manual = "manual"
    case appleContacts = "apple_contacts"
}

/// An Apple Contacts list/group (`CNGroup`) projected into a platform-independent value type.
public struct AppleContactGroup: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let memberContactIDs: Set<String>

    public init(id: String, name: String, memberContactIDs: Set<String> = []) {
        self.id = id
        self.name = name
        self.memberContactIDs = memberContactIDs
    }
}

/// A social or messaging profile exported from Apple Contacts.
public struct AppleContactSocialProfile: Codable, Equatable, Hashable, Sendable {
    public let platform: String
    public let handle: String

    public init(platform: String, handle: String) {
        self.platform = platform
        self.handle = handle
    }
}

/// Platform-independent snapshot of an Apple Contact (`CNContact`).
/// `id` is device-local (`CNContact.identifier`) and must never be synced to CloudKit.
public struct AppleContactRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let organizationName: String
    public let phoneNumbers: [String]
    public let emailAddresses: [String]
    public let socialProfiles: [AppleContactSocialProfile]
    public let thumbnailImageData: Data?
    public let groupIDs: Set<String>

    public init(
        id: String,
        displayName: String,
        organizationName: String = "",
        phoneNumbers: [String] = [],
        emailAddresses: [String] = [],
        socialProfiles: [AppleContactSocialProfile] = [],
        thumbnailImageData: Data? = nil,
        groupIDs: Set<String> = []
    ) {
        self.id = id
        self.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.organizationName = organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.phoneNumbers = phoneNumbers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.emailAddresses = emailAddresses
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.socialProfiles = socialProfiles
            .map {
                AppleContactSocialProfile(
                    platform: $0.platform.trimmingCharacters(in: .whitespacesAndNewlines),
                    handle: $0.handle.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            .filter { !$0.platform.isEmpty && !$0.handle.isEmpty }
        self.thumbnailImageData = thumbnailImageData
        self.groupIDs = groupIDs
    }

    /// Best non-empty display label for this contact (name, organization, first phone, or first email).
    public var resolvedDisplayName: String {
        if !displayName.isEmpty { return displayName }
        if !organizationName.isEmpty { return organizationName }
        if let firstEmail = emailAddresses.first { return firstEmail }
        if let firstPhone = phoneNumbers.first { return firstPhone }
        return ""
    }

    public var isImportable: Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !resolvedDisplayName.isEmpty
    }

    /// Normalized phone keys suitable for deduplication and matching.
    public var normalizedPhoneKeys: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in phoneNumbers {
            let key = AppleContactsNormalization.normalizePhoneKey(raw)
            if !key.isEmpty, seen.insert(key).inserted {
                result.append(key)
            }
        }
        return result
    }

    /// Normalized lowercased email keys suitable for deduplication and matching.
    public var normalizedEmailKeys: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in emailAddresses {
            let key = AppleContactsNormalization.normalizeEmailKey(raw)
            if !key.isEmpty, seen.insert(key).inserted {
                result.append(key)
            }
        }
        return result
    }

    /// Canonical `(platform, identifier)` handles derived from this contact.
    public var canonicalIdentities: [(platform: String, identifier: String)] {
        var seen = Set<String>()
        var result: [(String, String)] = []

        func append(_ platform: String, _ identifier: String) {
            let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let dedupKey = "\(platform.lowercased())\u{001F}\(trimmed.lowercased())"
            if seen.insert(dedupKey).inserted {
                result.append((platform, trimmed))
            }
        }

        for phone in phoneNumbers {
            append("Phone", phone)
        }
        for email in emailAddresses {
            append("Email", email.lowercased())
        }
        for profile in socialProfiles {
            let platform = AppleContactsNormalization.canonicalSocialPlatform(profile.platform)
            append(platform, profile.handle)
        }
        return result
    }

    /// Deterministic hash over synced contact fields for incremental change detection.
    public var contentHash: String {
        var parts: [String] = [resolvedDisplayName, organizationName]
        parts.append(contentsOf: phoneNumbers)
        parts.append(contentsOf: emailAddresses.map { $0.lowercased() })
        parts.append(contentsOf: socialProfiles.map { "\($0.platform):\($0.handle)" })
        parts.append(String(thumbnailImageData?.count ?? 0))
        let joined = parts.joined(separator: "\u{001F}")
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return String(joined.hashValue, radix: 16)
        #endif
    }
}

/// Device-local link between a `CNContact.identifier` and a Notifdex `people.id`.
public struct AppleContactLinkRecord: Equatable, Sendable {
    public let deviceContactID: String
    public let personID: String
    public let contentHash: String
    public let lastSyncedAt: Double
    public let hasAvatar: Bool

    public init(
        deviceContactID: String,
        personID: String,
        contentHash: String,
        lastSyncedAt: Double,
        hasAvatar: Bool
    ) {
        self.deviceContactID = deviceContactID
        self.personID = personID
        self.contentHash = contentHash
        self.lastSyncedAt = lastSyncedAt
        self.hasAvatar = hasAvatar
    }
}

/// Scope selection for importing/syncing Apple Contacts.
public enum AppleContactsSyncScope: Equatable, Sendable {
    /// Contacts matching existing Notifdex People or frequent unlinked notification senders.
    case matchedAndSenders
    /// Contacts belonging to any of the selected Apple Contacts lists/groups.
    case groups(Set<String>)
    /// Explicitly chosen device contact IDs (e.g. iOS Limited Access or manual checklist).
    case selectedIDs(Set<String>)
    /// All accessible Apple Contacts.
    case all
}

/// Why a contact was placed in the high-confidence auto-link bucket.
public enum AppleContactAutoLinkReason: Equatable, Sendable {
    case alreadyLinked
    case matchedPhone(String)
    case matchedEmail(String)

    public var label: String {
        switch self {
        case .alreadyLinked: "Already synced"
        case .matchedPhone(let phone): "Matches phone \(phone)"
        case .matchedEmail(let email): "Matches email \(email)"
        }
    }
}

/// High-confidence automatic link candidate (already linked or unambiguous phone/email match).
public struct AppleContactAutoLinkItem: Identifiable, Equatable, Sendable {
    public var id: String { contact.id }
    public let contact: AppleContactRecord
    public let existingPerson: PersonRecord
    public let reason: AppleContactAutoLinkReason

    public init(
        contact: AppleContactRecord,
        existingPerson: PersonRecord,
        reason: AppleContactAutoLinkReason
    ) {
        self.contact = contact
        self.existingPerson = existingPerson
        self.reason = reason
    }
}

/// Name-only (or ambiguous) match requiring explicit user confirmation before merging.
public struct AppleContactNameMatchItem: Identifiable, Equatable, Sendable {
    public var id: String { contact.id }
    public let contact: AppleContactRecord
    public let candidatePeople: [PersonRecord]

    public init(contact: AppleContactRecord, candidatePeople: [PersonRecord]) {
        self.contact = contact
        self.candidatePeople = candidatePeople
    }
}

/// 3-tier dry-run preview produced before mutating SQLite.
public struct AppleContactsSyncPlan: Equatable, Sendable {
    public let autoLinked: [AppleContactAutoLinkItem]
    public let nameMatches: [AppleContactNameMatchItem]
    public let newContacts: [AppleContactRecord]
    public let totalAccessibleCount: Int

    public var totalScopedCount: Int {
        autoLinked.count + nameMatches.count + newContacts.count
    }

    public init(
        autoLinked: [AppleContactAutoLinkItem],
        nameMatches: [AppleContactNameMatchItem],
        newContacts: [AppleContactRecord],
        totalAccessibleCount: Int
    ) {
        self.autoLinked = autoLinked
        self.nameMatches = nameMatches
        self.newContacts = newContacts
        self.totalAccessibleCount = totalAccessibleCount
    }
}

/// Explicit user decision for a name-only / ambiguous match item.
public enum AppleContactMergeDecision: Hashable, Equatable, Sendable {
    case merge(intoPersonID: String)
    case keepSeparate
    case skip
}

/// Summary returned after applying an Apple Contacts sync plan.
public struct AppleContactsSyncResult: Equatable, Sendable {
    public let createdCount: Int
    public let updatedCount: Int
    public let mergedCount: Int
    public let skippedCount: Int

    public init(createdCount: Int, updatedCount: Int, mergedCount: Int, skippedCount: Int) {
        self.createdCount = createdCount
        self.updatedCount = updatedCount
        self.mergedCount = mergedCount
        self.skippedCount = skippedCount
    }
}

/// Summary returned after disconnecting Apple Contacts sync.
public struct AppleContactsDisconnectResult: Equatable, Sendable {
    public let unlinkedCount: Int
    public let removedUntouchedCount: Int

    public init(unlinkedCount: Int, removedUntouchedCount: Int) {
        self.unlinkedCount = unlinkedCount
        self.removedUntouchedCount = removedUntouchedCount
    }
}

/// Current local status of Apple Contacts sync in `CaptureStore`.
public struct AppleContactsSyncStatus: Equatable, Sendable {
    public let linkedCount: Int
    public let appleSourcedPeopleCount: Int
    public let lastSyncedAt: Double?
    public let lastOrigin: String?

    public var isConnected: Bool { linkedCount > 0 || lastSyncedAt != nil }

    public init(
        linkedCount: Int = 0,
        appleSourcedPeopleCount: Int = 0,
        lastSyncedAt: Double? = nil,
        lastOrigin: String? = nil
    ) {
        self.linkedCount = linkedCount
        self.appleSourcedPeopleCount = appleSourcedPeopleCount
        self.lastSyncedAt = lastSyncedAt
        self.lastOrigin = lastOrigin
    }
}

/// Pure normalization helpers shared across Contacts sync and handle matching.
public enum AppleContactsNormalization {
    public static func normalizePhoneKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let digits = trimmed.filter(\.isNumber)
        guard (7...15).contains(digits.count) else { return "" }
        if digits.count == 11, digits.hasPrefix("1") {
            return String(digits.dropFirst())
        }
        return digits
    }

    public static func normalizeEmailKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.contains("@"), !trimmed.contains(where: { $0.isWhitespace }) else { return "" }
        return trimmed
    }

    public static func canonicalSocialPlatform(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "twitter", "x": return "X"
        case "linkedin": return "LinkedIn"
        case "whatsapp": return "WhatsApp"
        case "slack": return "Slack"
        case "discord": return "Discord"
        case "messages", "imessage", "sms": return "Messages"
        case "gmail": return "Gmail"
        case "email", "mail": return "Email"
        case "phone": return "Phone"
        default: return trimmed.isEmpty ? "Other" : trimmed
        }
    }
}

/// Pure, deterministic 3-tier planner for Apple Contacts sync.
/// Respects Notifdex's core invariant: never auto-merges solely by display name.
public enum AppleContactsSyncPlanner {
    public static func plan(
        contacts: [AppleContactRecord],
        existingPeople: [PersonRecord],
        identitiesByPerson: [String: [PersonIdentity]],
        existingLinks: [String: AppleContactLinkRecord],
        frequentSenders: [FrequentUnlinkedSender] = [],
        scope: AppleContactsSyncScope
    ) -> AppleContactsSyncPlan {
        let importable = contacts.filter(\.isImportable)
        let peopleByID = Dictionary(uniqueKeysWithValues: existingPeople.map { ($0.id, $0) })

        // Build lookup maps from normalized phone/email -> set of matching person IDs.
        var personIDsByPhone: [String: [String]] = [:]
        var personIDsByEmail: [String: [String]] = [:]
        for person in existingPeople {
            let identities = identitiesByPerson[person.id] ?? []
            var seenPhones = Set<String>()
            var seenEmails = Set<String>()
            for identity in identities {
                let phoneKey = AppleContactsNormalization.normalizePhoneKey(identity.identifier)
                if !phoneKey.isEmpty, seenPhones.insert(phoneKey).inserted {
                    personIDsByPhone[phoneKey, default: []].append(person.id)
                }
                let emailKey = AppleContactsNormalization.normalizeEmailKey(identity.identifier)
                if !emailKey.isEmpty, seenEmails.insert(emailKey).inserted {
                    personIDsByEmail[emailKey, default: []].append(person.id)
                }
            }
        }

        // Build lookup map from lowercased trimmed display name -> existing people.
        var peopleByLowerName: [String: [PersonRecord]] = [:]
        for person in existingPeople {
            let key = person.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty {
                peopleByLowerName[key, default: []].append(person)
            }
        }

        // Build frequent sender lookup for `.matchedAndSenders` scope.
        let senderLowerNames = Set(
            frequentSenders.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let senderPhoneKeys = Set(
            frequentSenders.map { AppleContactsNormalization.normalizePhoneKey($0.title) }
                .filter { !$0.isEmpty }
        )
        let senderEmailKeys = Set(
            frequentSenders.map { AppleContactsNormalization.normalizeEmailKey($0.title) }
                .filter { !$0.isEmpty }
        )

        func isIncludedInScope(_ contact: AppleContactRecord) -> Bool {
            switch scope {
            case .all:
                return true
            case .selectedIDs(let ids):
                return ids.contains(contact.id)
            case .groups(let groupIDs):
                return !contact.groupIDs.isDisjoint(with: groupIDs)
            case .matchedAndSenders:
                if let link = existingLinks[contact.id], peopleByID[link.personID] != nil {
                    return true
                }
                if contact.normalizedPhoneKeys.contains(where: { personIDsByPhone[$0] != nil || senderPhoneKeys.contains($0) }) {
                    return true
                }
                if contact.normalizedEmailKeys.contains(where: { personIDsByEmail[$0] != nil || senderEmailKeys.contains($0) }) {
                    return true
                }
                let lowerName = contact.resolvedDisplayName.lowercased()
                if peopleByLowerName[lowerName] != nil || senderLowerNames.contains(lowerName) {
                    return true
                }
                return false
            }
        }

        var autoLinked: [AppleContactAutoLinkItem] = []
        var nameMatches: [AppleContactNameMatchItem] = []
        var newContacts: [AppleContactRecord] = []

        for contact in importable where isIncludedInScope(contact) {
            // Tier 1a: Already linked on this device.
            if let link = existingLinks[contact.id], let existing = peopleByID[link.personID] {
                autoLinked.append(AppleContactAutoLinkItem(
                    contact: contact,
                    existingPerson: existing,
                    reason: .alreadyLinked
                ))
                continue
            }

            // Tier 1b: Unambiguous normalized phone or email match against existing People.
            var matchedPersonIDs = Set<String>()
            var matchedReason: AppleContactAutoLinkReason?

            for rawPhone in contact.phoneNumbers {
                let key = AppleContactsNormalization.normalizePhoneKey(rawPhone)
                guard !key.isEmpty, let ids = personIDsByPhone[key] else { continue }
                for id in ids { matchedPersonIDs.insert(id) }
                if matchedReason == nil {
                    matchedReason = .matchedPhone(rawPhone)
                }
            }
            for rawEmail in contact.emailAddresses {
                let key = AppleContactsNormalization.normalizeEmailKey(rawEmail)
                guard !key.isEmpty, let ids = personIDsByEmail[key] else { continue }
                for id in ids { matchedPersonIDs.insert(id) }
                if matchedReason == nil {
                    matchedReason = .matchedEmail(rawEmail)
                }
            }

            if matchedPersonIDs.count == 1,
               let targetID = matchedPersonIDs.first,
               let targetPerson = peopleByID[targetID],
               let reason = matchedReason {
                autoLinked.append(AppleContactAutoLinkItem(
                    contact: contact,
                    existingPerson: targetPerson,
                    reason: reason
                ))
                continue
            } else if matchedPersonIDs.count > 1 {
                let candidates = matchedPersonIDs.compactMap { peopleByID[$0] }
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                nameMatches.append(AppleContactNameMatchItem(contact: contact, candidatePeople: candidates))
                continue
            }

            // Tier 2: Display-name-only match — NEVER auto-merge; require explicit confirmation.
            let lowerName = contact.resolvedDisplayName.lowercased()
            if let candidates = peopleByLowerName[lowerName], !candidates.isEmpty {
                let sorted = candidates.sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                nameMatches.append(AppleContactNameMatchItem(contact: contact, candidatePeople: sorted))
                continue
            }

            // Tier 3: Net-new contact.
            newContacts.append(contact)
        }

        autoLinked.sort {
            $0.contact.resolvedDisplayName.localizedCaseInsensitiveCompare($1.contact.resolvedDisplayName) == .orderedAscending
        }
        nameMatches.sort {
            $0.contact.resolvedDisplayName.localizedCaseInsensitiveCompare($1.contact.resolvedDisplayName) == .orderedAscending
        }
        newContacts.sort {
            $0.resolvedDisplayName.localizedCaseInsensitiveCompare($1.resolvedDisplayName) == .orderedAscending
        }

        return AppleContactsSyncPlan(
            autoLinked: autoLinked,
            nameMatches: nameMatches,
            newContacts: newContacts,
            totalAccessibleCount: importable.count
        )
    }

    /// Suggests a single merge candidate for a manual person when a synced Apple Contact shares
    /// the exact display name or a normalized phone/email. Returns `nil` if ambiguous or none found.
    public static func suggestedMergeCandidate(
        for person: PersonRecord,
        allPeople: [PersonRecord],
        identitiesByPerson: [String: [PersonIdentity]]
    ) -> PersonRecord? {
        guard person.source == .manual else { return nil }
        let others = allPeople.filter { $0.id != person.id && $0.source == .appleContacts }
        guard !others.isEmpty else { return nil }

        let myIdentities = identitiesByPerson[person.id] ?? []
        let myPhones = Set(myIdentities.map { AppleContactsNormalization.normalizePhoneKey($0.identifier) }.filter { !$0.isEmpty })
        let myEmails = Set(myIdentities.map { AppleContactsNormalization.normalizeEmailKey($0.identifier) }.filter { !$0.isEmpty })

        if !myPhones.isEmpty || !myEmails.isEmpty {
            let handleMatches = others.filter { candidate in
                let ids = identitiesByPerson[candidate.id] ?? []
                return ids.contains { id in
                    let p = AppleContactsNormalization.normalizePhoneKey(id.identifier)
                    let e = AppleContactsNormalization.normalizeEmailKey(id.identifier)
                    return (!p.isEmpty && myPhones.contains(p)) || (!e.isEmpty && myEmails.contains(e))
                }
            }
            if handleMatches.count == 1 { return handleMatches[0] }
            if handleMatches.count > 1 { return nil }
        }

        let trimmedName = person.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmedName.isEmpty else { return nil }
        let nameMatches = others.filter {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == trimmedName
        }
        return nameMatches.count == 1 ? nameMatches[0] : nil
    }
}
