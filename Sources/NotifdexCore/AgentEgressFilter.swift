import Foundation

/// Per-app visible notification fields for AI agent reads.
/// App name and timestamp are always shared when an app is allowed.
public struct AgentAppFieldVisibility: Codable, Equatable, Sendable {
    public var title: Bool
    public var subtitle: Bool
    public var body: Bool

    public static let all = AgentAppFieldVisibility(title: true, subtitle: true, body: true)
    public static let titleOnly = AgentAppFieldVisibility(title: true, subtitle: false, body: false)
    public static let appAndTimeOnly = AgentAppFieldVisibility(title: false, subtitle: false, body: false)

    public init(title: Bool = true, subtitle: Bool = true, body: Bool = true) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }

    public var hiddenFieldNames: [String] {
        var hidden: [String] = []
        if !title { hidden.append("title") }
        if !subtitle { hidden.append("subtitle") }
        if !body { hidden.append("body") }
        return hidden
    }

    public var summaryLabel: String {
        var shown: [String] = []
        if title { shown.append("Title") }
        if subtitle { shown.append("Subtitle") }
        if body { shown.append("Body") }
        switch shown.count {
        case 3: return "All fields"
        case 0: return "App & time only"
        case 1: return "\(shown[0]) only"
        default: return shown.joined(separator: ", ")
        }
    }
}

public enum AgentProtectionMode: String, Codable, Equatable, CaseIterable, Sendable {
    case global
    case custom

    public var displayLabel: String {
        switch self {
        case .global: "Use global rules"
        case .custom: "Custom"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = raw == "custom" || raw == "none" ? .custom : .global
    }
}

/// Deterministic local-only egress protections applied before any MCP payload leaves Notifdex.
public struct AgentProtectionFlags: Codable, Equatable, Sendable {
    public var blockOTPCodes: Bool
    public var blockFinancialAlerts: Bool
    public var redactSensitiveDetails: Bool
    public var redactContacts: Bool

    public init(
        blockOTPCodes: Bool = true,
        blockFinancialAlerts: Bool = true,
        redactSensitiveDetails: Bool = true,
        redactContacts: Bool = true
    ) {
        self.blockOTPCodes = blockOTPCodes
        self.blockFinancialAlerts = blockFinancialAlerts
        self.redactSensitiveDetails = redactSensitiveDetails
        self.redactContacts = redactContacts
    }

    public static let allOff = AgentProtectionFlags(
        blockOTPCodes: false,
        blockFinancialAlerts: false,
        redactSensitiveDetails: false,
        redactContacts: false
    )
}

/// Per-app field visibility and optional redaction/blocked-word overrides.
public struct AgentAppPolicyOverride: Codable, Equatable, Sendable {
    public var fields: AgentAppFieldVisibility
    public var protectionMode: AgentProtectionMode
    public var customProtections: AgentProtectionFlags?
    public var includeGlobalBlockedWords: Bool
    public var ignoredGlobalBlockedWords: [String]
    public var blockedWords: [String]

    public init(
        fields: AgentAppFieldVisibility = .all,
        protectionMode: AgentProtectionMode = .global,
        customProtections: AgentProtectionFlags? = nil,
        includeGlobalBlockedWords: Bool = true,
        ignoredGlobalBlockedWords: [String] = [],
        blockedWords: [String] = []
    ) {
        self.fields = fields
        self.protectionMode = protectionMode
        self.customProtections = customProtections
        self.includeGlobalBlockedWords = includeGlobalBlockedWords
        self.ignoredGlobalBlockedWords = ignoredGlobalBlockedWords
        self.blockedWords = blockedWords
    }

    public var summaryLabel: String {
        let f = fields.summaryLabel
        switch protectionMode {
        case .global: return f
        case .custom: return "\(f) · Custom rules"
        }
    }
}

public struct AgentBlockReason: Equatable, Sendable {
    public let ruleID: String
    public let label: String
    public let matchedRule: String?

    public init(ruleID: String, label: String, matchedRule: String? = nil) {
        self.ruleID = ruleID
        self.label = label
        self.matchedRule = matchedRule
    }

    /// Stable key used to group and filter blocked notifications by reason.
    public var filterKey: String {
        if ruleID == "filter:keyword" || ruleID == "filter:app_keyword" {
            return "\(ruleID):\(label.lowercased())"
        }
        return ruleID
    }
}

public struct AgentBlockReasonSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let ruleID: String
    public let label: String
    public let count: Int

    public init(id: String, ruleID: String, label: String, count: Int) {
        self.id = id
        self.ruleID = ruleID
        self.label = label
        self.count = count
    }
}

public enum AgentBlockHighlightField: String, Equatable, Hashable, Sendable {
    case app
    case title
    case subtitle
    case body
    case timestamp
}

public struct AgentBlockHighlightSpan: Equatable, Sendable {
    public let field: AgentBlockHighlightField
    public let range: Range<String.Index>?
    public let ruleID: String
    public let label: String
    public let matchedText: String

    public init(
        field: AgentBlockHighlightField,
        range: Range<String.Index>?,
        ruleID: String,
        label: String,
        matchedText: String
    ) {
        self.field = field
        self.range = range
        self.ruleID = ruleID
        self.label = label
        self.matchedText = matchedText
    }
}

public struct AgentRedactedPayload: Equatable, Sendable {
    public let title: String?
    public let subtitle: String?
    public let body: String?
    public let hiddenFields: [String]
    public let redactions: [String]

    public init(
        title: String?,
        subtitle: String?,
        body: String?,
        hiddenFields: [String],
        redactions: [String]
    ) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.hiddenFields = hiddenFields
        self.redactions = redactions
    }
}

public enum AgentEgressDecision: Equatable, Sendable {
    case allowed(AgentRedactedPayload)
    case blocked([AgentBlockReason])

    public var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

public struct AgentEvaluatedItem: Identifiable, Equatable {
    public var id: Int64 { item.id }
    public let item: HybridInboxItem
    public let decision: AgentEgressDecision

    public init(item: HybridInboxItem, decision: AgentEgressDecision) {
        self.item = item
        self.decision = decision
    }
}

/// Shared, deterministic, fail-closed local evaluator used identically by runtime
/// `notifdex-mcp`, `notifdex-cli`, and the macOS Agents live preview ("What AI can see" / "Blocked").
public enum AgentEgressEvaluator {
    private static let authenticatorApps: Set<String> = [
        "1password", "authy", "authenticator", "google authenticator",
        "microsoft authenticator", "duo", "duo mobile", "okta verify",
        "bitwarden", "dashlane", "lastpass", "proton pass"
    ]

    private static let financialApps: Set<String> = [
        "chase", "bank of america", "wells fargo", "amex", "american express",
        "citi", "citibank", "capital one", "mercury", "venmo", "robinhood",
        "paypal", "cash app", "coinbase", "fidelity", "charles schwab", "schwab",
        "sofi", "chime", "ally", "discover", "barclays", "monzo", "revolut",
        "wise", "wealthfront", "betterment", "brex", "ramp", "stripe"
    ]

    private static let otpCueRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(verification\s+code|security\s+code|login\s+code|sign-?in\s+code|one-?time\s+(?:password|passcode|code)|passcode|2fa|otp|two-?factor|auth(?:entication)?\s+code|c[óo]digo|验证码|認証コード)\b"#
    )
    private static let otpDigitsRegex = try? NSRegularExpression(
        pattern: #"\b(?:\d{4,8}|\d{3}[\s-]\d{3})\b"#
    )
    private static let financialCueRegex = try? NSRegularExpression(
        pattern: #"(?i)(charge\s+of\s+\$|payment\s+of\s+\$|withdrawal\s+of\s+\$|card\s+ending\s+in\s+\d{4}|balance\s*:|wire\s+transfer|direct\s+deposit|statement\s+ready|transaction\s+alert|declined\s+at\s+)"#
    )
    private static let authLinkRegex = try? NSRegularExpression(
        pattern: #"(?i)https?://\S*(?:magic|token=|reset[-_]?password|verify[-_]?email|auth[-_]?code|signin\?|login\?)\S*"#
    )
    private static let cardEndingRegex = try? NSRegularExpression(
        pattern: #"(?i)\bcard\s+ending\s+in\s+\d{4}\b"#
    )
    private static let cardNumberCandidateRegex = try? NSRegularExpression(
        pattern: #"\b(?:\d[ -]*?){13,19}\b"#
    )
    private static let ssnRegex = try? NSRegularExpression(
        pattern: #"\b\d{3}-\d{2}-\d{4}\b"#
    )
    private static let emailRegex = try? NSRegularExpression(
        pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#
    )
    private static let phoneRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)(?:\+?\d{1,2}[\s.-]?)?\(?\d{3}\)?[\s.-]\d{3}[\s.-]\d{4}(?!\d)"#
    )

    /// Matches a blocked-word rule against lowercased notification text:
    /// - Quoted `"exact phrase"` -> contiguous substring match
    /// - Unquoted `chase card` -> every word must appear anywhere (supports gaps)
    /// - Single word `salary` -> case-insensitive substring match
    public static func matchesBlockedWord(_ fullTextLower: String, rule: String) -> Bool {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = String(trimmed.dropFirst().dropLast())
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return !inner.isEmpty && fullTextLower.contains(inner)
        }
        let words = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return false }
        return words.allSatisfy { fullTextLower.contains($0) }
    }

    public static func isOTP(_ entry: InboxEntry) -> Bool {
        let canonicalApp = SyncLogicalKey.canonicalAppName(entry.app)
        if authenticatorApps.contains(canonicalApp) {
            return true
        }
        let combined = "\(entry.title) \(entry.subtitle) \(entry.body)"
        guard let cueRegex = otpCueRegex, let digitsRegex = otpDigitsRegex else {
            // Fail-closed: if a regex failed to compile, treat as sensitive.
            return true
        }
        let range = NSRange(combined.startIndex..<combined.endIndex, in: combined)
        return cueRegex.firstMatch(in: combined, range: range) != nil
            && digitsRegex.firstMatch(in: combined, range: range) != nil
    }

    public static func isFinancial(_ entry: InboxEntry) -> Bool {
        let canonicalApp = SyncLogicalKey.canonicalAppName(entry.app)
        if financialApps.contains(canonicalApp) {
            return true
        }
        let combined = "\(entry.title) \(entry.subtitle) \(entry.body)"
        guard let finRegex = financialCueRegex else { return true }
        let range = NSRange(combined.startIndex..<combined.endIndex, in: combined)
        return finRegex.firstMatch(in: combined, range: range) != nil
    }

    public static func redact(_ text: String, flags: AgentProtectionFlags) -> (text: String, labels: [String]) {
        guard !text.isEmpty else { return (text, []) }
        var out = text
        var labels: [String] = []

        if flags.redactSensitiveDetails {
            if let authLinkRegex {
                let (next, changed) = replaceMatches(in: out, regex: authLinkRegex, replacement: "[link redacted]")
                if changed { out = next; labels.append("Link redacted") }
            }
            if let cardEndingRegex {
                let (next, changed) = replaceMatches(in: out, regex: cardEndingRegex, replacement: "[card redacted]")
                if changed { out = next; labels.append("Card redacted") }
            }
            if let cardNumberCandidateRegex {
                let (next, changed) = replaceLuhnCards(in: out, regex: cardNumberCandidateRegex)
                if changed { out = next; labels.append("Card redacted") }
            }
            if let ssnRegex {
                let (next, changed) = replaceMatches(in: out, regex: ssnRegex, replacement: "[number redacted]")
                if changed { out = next; labels.append("SSN redacted") }
            }
        }

        if flags.redactContacts {
            if let emailRegex {
                let (next, changed) = replaceMatches(in: out, regex: emailRegex, replacement: "[email redacted]")
                if changed { out = next; labels.append("Email redacted") }
            }
            if let phoneRegex {
                let (next, changed) = replaceMatches(in: out, regex: phoneRegex, replacement: "[phone redacted]")
                if changed { out = next; labels.append("Phone redacted") }
            }
        }

        return (out, Array(NSOrderedSet(array: labels)) as? [String] ?? labels)
    }

    public static func evaluate(
        _ item: HybridInboxItem,
        policy: AgentReadPolicy,
        now: Double,
        enforceEnabledGate: Bool = true
    ) -> AgentEgressDecision {
        let entry = item.primary
        let canonicalApp = SyncLogicalKey.canonicalAppName(entry.app)
        var reasons: [AgentBlockReason] = []

        if enforceEnabledGate && !policy.enabled {
            reasons.append(AgentBlockReason(ruleID: "policy:disabled", label: "Read-only access is off"))
        }
        if entry.individuallyHidden {
            reasons.append(AgentBlockReason(ruleID: "policy:individually_hidden", label: "Hidden in Notifdex"))
        }
        if entry.appFiltered {
            reasons.append(AgentBlockReason(ruleID: "policy:hide_rule_app", label: "Hidden in Notifdex (App hide rule)"))
        }
        if entry.titleFiltered {
            reasons.append(AgentBlockReason(ruleID: "policy:hide_rule_title", label: "Hidden in Notifdex (Title hide rule)"))
        }
        if entry.bodyFiltered {
            reasons.append(AgentBlockReason(ruleID: "policy:hide_rule_body", label: "Hidden in Notifdex (Body hide rule)"))
        }
        if let allowedApps = policy.canonicalAllowedApps {
            if !allowedApps.contains(canonicalApp) {
                reasons.append(AgentBlockReason(ruleID: "policy:not_allowlisted", label: "App is off"))
            }
        }
        if let maxHours = policy.maxLookbackHours, maxHours > 0 {
            let cutoff = now - Double(maxHours) * 3600.0
            if entry.capturedAt < cutoff {
                let label = maxHours == 24 ? "Older than 24 hours" : "Older than \(maxHours / 24) days"
                reasons.append(AgentBlockReason(ruleID: "policy:lookback_exceeded", label: label))
            }
        }

        let effectiveProtections = policy.effectiveProtections(forApp: entry.app)
        if effectiveProtections.blockOTPCodes && isOTP(entry) {
            reasons.append(AgentBlockReason(ruleID: "filter:otp_2fa", label: "2FA / login code"))
        }
        if effectiveProtections.blockFinancialAlerts && isFinancial(entry) {
            reasons.append(AgentBlockReason(ruleID: "filter:financial", label: "Banking alert"))
        }

        let combinedLower = "\(entry.title) \(entry.subtitle) \(entry.body)".lowercased()
        let appOnlyWords = Set(policy.appOverride(forApp: entry.app)?.blockedWords ?? [])
        for word in policy.effectiveBlockedWords(forApp: entry.app) {
            if matchesBlockedWord(combinedLower, rule: word) {
                let isAppSpecific = appOnlyWords.contains(word) && !policy.blockedWords.contains(word)
                let label = isAppSpecific ? "\(entry.app) blocked word: \(word)" : "Blocked word: \(word)"
                reasons.append(AgentBlockReason(
                    ruleID: isAppSpecific ? "filter:app_keyword" : "filter:keyword",
                    label: label,
                    matchedRule: word
                ))
            }
        }

        if !reasons.isEmpty {
            return .blocked(reasons)
        }

        let fields = policy.effectiveFields(forApp: entry.app)
        let redactedTitle = fields.title ? redact(entry.title, flags: effectiveProtections) : (text: "", labels: [])
        let redactedSubtitle = fields.subtitle ? redact(entry.subtitle, flags: effectiveProtections) : (text: "", labels: [])
        let redactedBody = fields.body ? redact(entry.body, flags: effectiveProtections) : (text: "", labels: [])

        var allLabels: [String] = []
        for label in redactedTitle.labels + redactedSubtitle.labels + redactedBody.labels {
            if !allLabels.contains(label) { allLabels.append(label) }
        }

        return .allowed(AgentRedactedPayload(
            title: fields.title ? redactedTitle.text : nil,
            subtitle: fields.subtitle ? redactedSubtitle.text : nil,
            body: fields.body ? redactedBody.text : nil,
            hiddenFields: fields.hiddenFieldNames,
            redactions: allLabels
        ))
    }

    /// Aggregates distinct block reasons and item counts across evaluated items.
    public static func blockReasonSummaries(for items: [AgentEvaluatedItem]) -> [AgentBlockReasonSummary] {
        var counts: [String: (ruleID: String, label: String, count: Int)] = [:]
        for item in items {
            guard case .blocked(let reasons) = item.decision else { continue }
            var seenKeys = Set<String>()
            for reason in reasons {
                let key = reason.filterKey
                guard seenKeys.insert(key).inserted else { continue }
                if var existing = counts[key] {
                    existing.count += 1
                    counts[key] = existing
                } else {
                    counts[key] = (ruleID: reason.ruleID, label: reason.label, count: 1)
                }
            }
        }
        return counts.map { key, info in
            AgentBlockReasonSummary(id: key, ruleID: info.ruleID, label: info.label, count: info.count)
        }.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            let cmp = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
            return cmp == .orderedSame ? lhs.id < rhs.id : cmp == .orderedAscending
        }
    }

    /// Filters blocked evaluated items to those matching any selected reason filter key.
    /// An empty selection returns all blocked items.
    public static func filterBlockedItems(
        _ items: [AgentEvaluatedItem],
        selectedReasonKeys: Set<String>
    ) -> [AgentEvaluatedItem] {
        items.filter { item in
            guard case .blocked(let reasons) = item.decision else { return false }
            if selectedReasonKeys.isEmpty { return true }
            return reasons.contains { selectedReasonKeys.contains($0.filterKey) }
        }
    }

    /// Computes exact per-field highlight spans showing which part of a blocked notification
    /// triggered each block reason. Runs on-demand for UI display only (not on the MCP hot path).
    public static func blockHighlights(
        for entry: InboxEntry,
        reasons: [AgentBlockReason]
    ) -> [AgentBlockHighlightSpan] {
        guard !reasons.isEmpty else { return [] }
        let canonicalApp = SyncLogicalKey.canonicalAppName(entry.app)
        let textFields: [(AgentBlockHighlightField, String)] = [
            (.title, entry.title),
            (.subtitle, entry.subtitle),
            (.body, entry.body)
        ]
        var spans: [AgentBlockHighlightSpan] = []

        for reason in reasons {
            switch reason.ruleID {
            case "policy:not_allowlisted", "policy:hide_rule_app":
                if !entry.app.isEmpty {
                    spans.append(AgentBlockHighlightSpan(
                        field: .app,
                        range: entry.app.startIndex..<entry.app.endIndex,
                        ruleID: reason.ruleID,
                        label: reason.label,
                        matchedText: entry.app
                    ))
                }

            case "policy:hide_rule_title":
                if !entry.title.isEmpty {
                    spans.append(AgentBlockHighlightSpan(
                        field: .title,
                        range: entry.title.startIndex..<entry.title.endIndex,
                        ruleID: reason.ruleID,
                        label: reason.label,
                        matchedText: entry.title
                    ))
                }

            case "policy:hide_rule_body":
                if !entry.body.isEmpty {
                    spans.append(AgentBlockHighlightSpan(
                        field: .body,
                        range: entry.body.startIndex..<entry.body.endIndex,
                        ruleID: reason.ruleID,
                        label: reason.label,
                        matchedText: entry.body
                    ))
                }

            case "policy:lookback_exceeded":
                spans.append(AgentBlockHighlightSpan(
                    field: .timestamp,
                    range: nil,
                    ruleID: reason.ruleID,
                    label: reason.label,
                    matchedText: reason.label
                ))

            case "filter:otp_2fa":
                if authenticatorApps.contains(canonicalApp), !entry.app.isEmpty {
                    spans.append(AgentBlockHighlightSpan(
                        field: .app,
                        range: entry.app.startIndex..<entry.app.endIndex,
                        ruleID: reason.ruleID,
                        label: reason.label,
                        matchedText: entry.app
                    ))
                }
                if let cueRegex = otpCueRegex, let digitsRegex = otpDigitsRegex {
                    let combined = "\(entry.title) \(entry.subtitle) \(entry.body)"
                    let fullRange = NSRange(combined.startIndex..<combined.endIndex, in: combined)
                    if cueRegex.firstMatch(in: combined, range: fullRange) != nil,
                       digitsRegex.firstMatch(in: combined, range: fullRange) != nil {
                        for (field, text) in textFields where !text.isEmpty {
                            for range in regexMatchRanges(in: text, regex: cueRegex) {
                                spans.append(AgentBlockHighlightSpan(
                                    field: field,
                                    range: range,
                                    ruleID: reason.ruleID,
                                    label: reason.label,
                                    matchedText: String(text[range])
                                ))
                            }
                            for range in regexMatchRanges(in: text, regex: digitsRegex) {
                                spans.append(AgentBlockHighlightSpan(
                                    field: field,
                                    range: range,
                                    ruleID: reason.ruleID,
                                    label: reason.label,
                                    matchedText: String(text[range])
                                ))
                            }
                        }
                    }
                }

            case "filter:financial":
                if financialApps.contains(canonicalApp), !entry.app.isEmpty {
                    spans.append(AgentBlockHighlightSpan(
                        field: .app,
                        range: entry.app.startIndex..<entry.app.endIndex,
                        ruleID: reason.ruleID,
                        label: reason.label,
                        matchedText: entry.app
                    ))
                }
                if let finRegex = financialCueRegex {
                    for (field, text) in textFields where !text.isEmpty {
                        for range in regexMatchRanges(in: text, regex: finRegex) {
                            spans.append(AgentBlockHighlightSpan(
                                field: field,
                                range: range,
                                ruleID: reason.ruleID,
                                label: reason.label,
                                matchedText: String(text[range])
                            ))
                        }
                    }
                }

            case "filter:keyword", "filter:app_keyword":
                let rule = reason.matchedRule ?? extractKeywordRule(from: reason.label)
                if !rule.isEmpty {
                    for (field, text) in textFields where !text.isEmpty {
                        for range in blockedWordMatchRanges(in: text, rule: rule) {
                            spans.append(AgentBlockHighlightSpan(
                                field: field,
                                range: range,
                                ruleID: reason.ruleID,
                                label: reason.label,
                                matchedText: String(text[range])
                            ))
                        }
                    }
                }

            default:
                break
            }
        }

        return spans
    }

    private static func regexMatchRanges(in text: String, regex: NSRegularExpression) -> [Range<String.Index>] {
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: nsRange).compactMap { Range($0.range, in: text) }
    }

    private static func blockedWordMatchRanges(in text: String, rule: String) -> [Range<String.Index>] {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let needles: [String]
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            needles = inner.isEmpty ? [] : [inner]
        } else {
            needles = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        var results: [Range<String.Index>] = []
        for needle in needles where !needle.isEmpty {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let found = text.range(of: needle, options: [.caseInsensitive], range: searchStart..<text.endIndex) {
                results.append(found)
                searchStart = found.upperBound
            }
        }
        return results
    }

    private static func extractKeywordRule(from label: String) -> String {
        if let idx = label.range(of: "blocked word: ", options: [.caseInsensitive]) {
            return String(label[idx.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private static func replaceMatches(
        in input: String,
        regex: NSRegularExpression,
        replacement: String
    ) -> (String, Bool) {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard regex.firstMatch(in: input, range: range) != nil else {
            return (input, false)
        }
        let replaced = regex.stringByReplacingMatches(in: input, range: range, withTemplate: replacement)
        return (replaced, replaced != input)
    }

    private static func replaceLuhnCards(in input: String, regex: NSRegularExpression) -> (String, Bool) {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        let matches = regex.matches(in: input, range: range)
        guard !matches.isEmpty else { return (input, false) }

        var mutable = input
        var changed = false
        for match in matches.reversed() {
            guard let swiftRange = Range(match.range, in: mutable) else { continue }
            let digits = mutable[swiftRange].filter(\.isNumber)
            guard digits.count >= 13, digits.count <= 19, passesLuhn(digits) else { continue }
            mutable.replaceSubrange(swiftRange, with: "[card redacted]")
            changed = true
        }
        return (mutable, changed)
    }

    private static func passesLuhn(_ digits: String) -> Bool {
        var sum = 0
        var shouldDouble = false
        for ch in digits.reversed() {
            guard let d = ch.wholeNumberValue else { return false }
            if shouldDouble {
                let doubled = d * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += d
            }
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }
}
