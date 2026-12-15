import Foundation

/// Pairs a saved person handle (`identities`) with any corresponding auto-link rule (`person_match_rules`)
/// on the same normalized channel, while preserving their distinct storage provenance.
public struct PersonChannelHandle: Identifiable, Equatable, Sendable {
    public let identity: PersonIdentity
    public let matchedRule: PersonMatchRule?
    public let hasExactRule: Bool

    public var id: String { identity.id }
    public var isAutoLinking: Bool { matchedRule != nil && matchedRule?.hasConflict == false }
    public var hasRuleConflict: Bool { matchedRule?.hasConflict == true }

    public init(identity: PersonIdentity, matchedRule: PersonMatchRule?, hasExactRule: Bool) {
        self.identity = identity
        self.matchedRule = matchedRule
        self.hasExactRule = hasExactRule
    }
}

/// An observed-title matching rule that is not paired onto a handle row on the same channel.
public struct PersonChannelRule: Identifiable, Equatable, Sendable {
    public let rule: PersonMatchRule
    public let canSaveAsHandle: Bool
    public let suggestedPlatform: String
    public let looksLikeIdentifier: Bool

    public var id: String { rule.id }

    public init(
        rule: PersonMatchRule,
        canSaveAsHandle: Bool,
        suggestedPlatform: String,
        looksLikeIdentifier: Bool
    ) {
        self.rule = rule
        self.canSaveAsHandle = canSaveAsHandle
        self.suggestedPlatform = suggestedPlatform
        self.looksLikeIdentifier = looksLikeIdentifier
    }
}

/// Per-app grouping of a person's saved handles and observed-title matching rules.
public struct PersonChannelGroup: Identifiable, Equatable, Sendable {
    public let platform: String
    public let handles: [PersonChannelHandle]
    public let unpairedRules: [PersonChannelRule]

    public var id: String { platform.lowercased() }

    public init(platform: String, handles: [PersonChannelHandle], unpairedRules: [PersonChannelRule]) {
        self.platform = platform
        self.handles = handles
        self.unpairedRules = unpairedRules
    }
}

/// Pure, read-only projection combining a person's saved handles and matching rules into per-app channel groups.
public enum PersonChannels {
    public static func groups(
        identities: [PersonIdentity],
        matchRules: [PersonMatchRule]
    ) -> [PersonChannelGroup] {
        guard !identities.isEmpty || !matchRules.isEmpty else { return [] }

        var identitiesByKey: [String: (label: String, items: [PersonIdentity])] = [:]
        for identity in identities {
            let platform = ContactSuggestions.defaultPlatform(for: identity.platform)
            let key = platform.lowercased()
            if var bucket = identitiesByKey[key] {
                bucket.items.append(identity)
                identitiesByKey[key] = bucket
            } else {
                identitiesByKey[key] = (platform, [identity])
            }
        }

        var rulesByKey: [String: (label: String, items: [PersonMatchRule])] = [:]
        for rule in matchRules {
            let platform = ContactSuggestions.defaultPlatform(for: rule.app)
            let key = platform.lowercased()
            if var bucket = rulesByKey[key] {
                bucket.items.append(rule)
                rulesByKey[key] = bucket
            } else {
                rulesByKey[key] = (platform, [rule])
            }
        }

        let allKeys = Set(identitiesByKey.keys).union(rulesByKey.keys)
        var built: [PersonChannelGroup] = []
        built.reserveCapacity(allKeys.count)

        for key in allKeys {
            let platform = identitiesByKey[key]?.label ?? rulesByKey[key]?.label ?? key
            let channelIdentities = identitiesByKey[key]?.items ?? []
            let channelRules = rulesByKey[key]?.items ?? []
            var pairedRuleIDs = Set<String>()

            let pairedHandles: [PersonChannelHandle] = channelIdentities.map { identity in
                let trimmedIdentifier = identity.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
                if let exact = channelRules.first(where: {
                    $0.matchMode == .exact
                        && $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedIdentifier
                }) {
                    pairedRuleIDs.insert(exact.id)
                    return PersonChannelHandle(identity: identity, matchedRule: exact, hasExactRule: true)
                }
                if let normalized = channelRules.first(where: { rule in
                    rule.matchMode == .exact && ContactSuggestions.matchesHandle(
                        title: rule.title.trimmingCharacters(in: .whitespacesAndNewlines),
                        alertPlatform: platform,
                        identity: identity
                    )
                }) {
                    pairedRuleIDs.insert(normalized.id)
                    return PersonChannelHandle(identity: identity, matchedRule: normalized, hasExactRule: false)
                }
                return PersonChannelHandle(identity: identity, matchedRule: nil, hasExactRule: false)
            }

            let unpairedRules: [PersonChannelRule] = channelRules
                .filter { !pairedRuleIDs.contains($0.id) }
                .map { rule in
                    let trimmedTitle = rule.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let canSave = rule.matchMode == .exact
                        && !trimmedTitle.isEmpty
                        && !ContactSuggestions.hasMatchingHandle(trimmedTitle, app: rule.app, in: identities)
                    return PersonChannelRule(
                        rule: rule,
                        canSaveAsHandle: canSave,
                        suggestedPlatform: ContactSuggestions.defaultPlatform(for: rule.app),
                        looksLikeIdentifier: rule.matchMode == .exact && ContactSuggestions.looksLikeIdentifier(trimmedTitle)
                    )
                }

            built.append(PersonChannelGroup(
                platform: platform,
                handles: pairedHandles,
                unpairedRules: unpairedRules
            ))
        }

        let supportedOrder = Dictionary(
            uniqueKeysWithValues: ContactSuggestions.supportedPlatforms.enumerated().map {
                ($0.element.lowercased(), $0.offset)
            }
        )

        return built.sorted { lhs, rhs in
            let lRank = supportedOrder[lhs.id] ?? Int.max
            let rRank = supportedOrder[rhs.id] ?? Int.max
            if lRank != rRank { return lRank < rRank }
            return lhs.platform.localizedCaseInsensitiveCompare(rhs.platform) == .orderedAscending
        }
    }

    /// Returns whether `matchRules` already contains a rule for `(app, title)` (exact title, normalized app).
    public static func hasExactRule(
        app: String,
        title: String,
        in matchRules: [PersonMatchRule]
    ) -> Bool {
        let normalizedApp = ContactSuggestions.defaultPlatform(for: app)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return false }
        return matchRules.contains { rule in
            rule.matchMode == .exact
                && ContactSuggestions.defaultPlatform(for: rule.app).caseInsensitiveCompare(normalizedApp) == .orderedSame
                && rule.title.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedTitle
        }
    }
}
