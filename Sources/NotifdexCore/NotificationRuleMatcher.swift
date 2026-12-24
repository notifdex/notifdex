import Foundation

/// Notification fields targeted by a user-defined custom hide rule (legacy flat format).
public enum CustomHideRuleField: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case any = "any"
    case titleAndBody = "title_and_body"
    case title = "title"
    case body = "body"
    case subtitle = "subtitle"
    case app = "app"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .any: return "Any text"
        case .titleAndBody: return "Title & body"
        case .title: return "Title"
        case .body: return "Body"
        case .subtitle: return "Subtitle"
        case .app: return "All from app"
        }
    }
}

/// Text matching strategy for a custom hide rule (legacy flat format).
public enum CustomHideRuleMatchMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case allWords = "all_words"
    case anyWord = "any_word"
    case exactPhrase = "exact_phrase"
    case regex = "regex"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .allWords: return "All words (AND)"
        case .anyWord: return "Any word (OR)"
        case .exactPhrase: return "Exact phrase"
        case .regex: return "Regex"
        }
    }

    public var shortLabel: String {
        switch self {
        case .allWords: return "All words"
        case .anyWord: return "Any word"
        case .exactPhrase: return "Exact phrase"
        case .regex: return "Regex"
        }
    }

    public var placeholder: String {
        switch self {
        case .allWords: return "e.g. weekly digest"
        case .anyWord: return "e.g. promo, newsletter, sale"
        case .exactPhrase: return "e.g. limited time offer"
        case .regex: return #"e.g. \b(promo|deal)\s+\d+%"#
        }
    }

    public var helperText: String {
        switch self {
        case .allWords:
            return "Hides alerts containing every word in any order. Wrap in \"quotes\" for an exact phrase."
        case .anyWord:
            return "Hides alerts matching any term. Separate multi-word phrases with commas, or words with spaces."
        case .exactPhrase:
            return "Hides alerts containing this exact text (case-insensitive)."
        case .regex:
            return "Hides alerts matching this regular expression (case-insensitive, up to \(NotificationRuleMatcher.maxRegexLength) chars)."
        }
    }
}

/// Boolean combinator applied across a custom hide rule's structured condition rows.
public enum CustomHideRuleCombinator: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case all = "all"
    case any = "any"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .all: return "All (AND)"
        case .any: return "Any (OR)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .all: return "All conditions"
        case .any: return "Any condition"
        }
    }

    public var joiner: String {
        switch self {
        case .all: return " AND "
        case .any: return " OR "
        }
    }
}

/// Notification text field targeted by a single structured condition row.
public enum CustomHideRuleConditionField: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case any = "any"
    case title = "title"
    case subtitle = "subtitle"
    case body = "body"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .any: return "Any text"
        case .title: return "Title"
        case .subtitle: return "Subtitle"
        case .body: return "Body"
        }
    }
}

/// Matching operator for a single structured condition row.
public enum CustomHideRuleConditionOperator: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case contains = "contains"
    case equals = "equals"
    case regex = "regex"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .contains: return "contains"
        case .equals: return "equals"
        case .regex: return "matches regex"
        }
    }

    public var placeholder: String {
        switch self {
        case .contains: return "e.g. Weekly Digest"
        case .equals: return "e.g. Marketing"
        case .regex: return #"e.g. \b(promo|deal)\s+\d+%"#
        }
    }
}

/// A single structured `[Field] [Operator] [Value]` row in a custom hide rule.
public struct CustomHideRuleCondition: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var field: CustomHideRuleConditionField
    public var op: CustomHideRuleConditionOperator
    public var value: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        field: CustomHideRuleConditionField = .any,
        op: CustomHideRuleConditionOperator = .contains,
        value: String = ""
    ) {
        self.id = id
        self.field = field
        self.op = op
        self.value = value
    }

    public var trimmedValue: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var summary: String {
        "\(field.displayLabel) \(op.displayLabel) \"\(trimmedValue)\""
    }
}

/// A sample matching alert returned by `CaptureStore.previewCustomHideRuleDetails(_:)`.
public struct CustomHideRulePreviewSample: Equatable, Hashable, Sendable {
    public let app: String
    public let title: String
    public let subtitle: String
    public let body: String

    public init(app: String, title: String, subtitle: String, body: String) {
        self.app = app
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }
}

/// Live preview result for a draft custom hide rule: total match count plus sample alerts.
public struct CustomHideRulePreview: Equatable, Hashable, Sendable {
    public let count: Int
    public let sampleAlerts: [CustomHideRulePreviewSample]

    public init(count: Int, sampleAlerts: [CustomHideRulePreviewSample] = []) {
        self.count = count
        self.sampleAlerts = sampleAlerts
    }
}

/// A user-configurable, UUID-keyed custom hide rule supporting top-level multi-app scoping,
/// structured condition rows with an All (AND) / Any (OR) combinator, backwards-compatible
/// legacy PR #358 fields, and CloudKit sync.
public struct CustomHideRule: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    /// Empty means all apps; non-empty restricts the rule to the listed app names (outer AND scope).
    public var apps: [String]
    public var field: CustomHideRuleField
    public var matchMode: CustomHideRuleMatchMode
    public var pattern: String
    public var combinator: CustomHideRuleCombinator
    public var conditions: [CustomHideRuleCondition]
    public var enabled: Bool
    public var updatedAt: Double

    private enum CodingKeys: String, CodingKey {
        case id, apps, field, matchMode, pattern, combinator, conditions, enabled, updatedAt
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        apps: [String] = [],
        field: CustomHideRuleField = .any,
        matchMode: CustomHideRuleMatchMode = .allWords,
        pattern: String = "",
        combinator: CustomHideRuleCombinator = .all,
        conditions: [CustomHideRuleCondition] = [],
        enabled: Bool = true,
        updatedAt: Double = 0
    ) {
        self.id = id
        self.apps = Self.normalizeApps(apps)
        self.field = field
        self.matchMode = matchMode
        self.pattern = (field == .app && conditions.isEmpty) ? "" : pattern
        self.combinator = combinator
        self.conditions = conditions
        self.enabled = enabled
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.apps = Self.normalizeApps(try c.decodeIfPresent([String].self, forKey: .apps) ?? [])
        self.field = try c.decodeIfPresent(CustomHideRuleField.self, forKey: .field) ?? .any
        self.matchMode = try c.decodeIfPresent(CustomHideRuleMatchMode.self, forKey: .matchMode) ?? .allWords
        let rawPattern = try c.decodeIfPresent(String.self, forKey: .pattern) ?? ""
        self.combinator = try c.decodeIfPresent(CustomHideRuleCombinator.self, forKey: .combinator) ?? .all
        self.conditions = try c.decodeIfPresent([CustomHideRuleCondition].self, forKey: .conditions) ?? []
        self.pattern = (self.field == .app && self.conditions.isEmpty) ? "" : rawPattern
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
    }

    public var isStructured: Bool {
        !conditions.isEmpty
    }

    public var appliesToAllApps: Bool {
        apps.isEmpty
    }

    public var canonicalApps: Set<String> {
        Set(apps.map { SyncLogicalKey.canonicalAppName($0) })
    }

    public var appSummary: String {
        if apps.isEmpty { return "All apps" }
        if apps.count <= 2 { return apps.joined(separator: ", ") }
        return "\(apps[0]), \(apps[1]) +\(apps.count - 2)"
    }

    public var ruleSummary: String {
        if !conditions.isEmpty {
            return conditions.map(\.summary).joined(separator: combinator.joiner)
        }
        if field == .app {
            return "All alerts from \(appSummary)"
        }
        return "\(field.displayLabel) · \(matchMode.shortLabel): \(pattern)"
    }

    /// Returns whether the rule matches a case-insensitive search query in the Hide Rules Manager.
    public func matchesSearchQuery(_ query: String) -> Bool {
        if appSummary.localizedCaseInsensitiveContains(query)
            || apps.contains(where: { $0.localizedCaseInsensitiveContains(query) })
            || ruleSummary.localizedCaseInsensitiveContains(query) {
            return true
        }
        if !conditions.isEmpty {
            return combinator.displayLabel.localizedCaseInsensitiveContains(query)
                || conditions.contains {
                    $0.field.displayLabel.localizedCaseInsensitiveContains(query)
                        || $0.op.displayLabel.localizedCaseInsensitiveContains(query)
                        || $0.value.localizedCaseInsensitiveContains(query)
                }
        }
        return pattern.localizedCaseInsensitiveContains(query)
            || field.displayLabel.localizedCaseInsensitiveContains(query)
            || matchMode.displayLabel.localizedCaseInsensitiveContains(query)
    }

    /// Projects a stored rule (structured or legacy PR #358) into editable Option B
    /// condition rows and combinator for the macOS/iOS rule editor.
    public func editableConditionsAndCombinator() -> (combinator: CustomHideRuleCombinator, conditions: [CustomHideRuleCondition]) {
        if !conditions.isEmpty {
            return (combinator, conditions)
        }
        if field == .app {
            return (.all, [])
        }
        let mappedField: CustomHideRuleConditionField
        switch field {
        case .title: mappedField = .title
        case .subtitle: mappedField = .subtitle
        case .body: mappedField = .body
        case .titleAndBody, .any, .app: mappedField = .any
        }
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (.all, [CustomHideRuleCondition(field: mappedField, op: .contains, value: "")])
        }
        switch matchMode {
        case .exactPhrase:
            return (.all, [CustomHideRuleCondition(field: mappedField, op: .contains, value: trimmed)])
        case .regex:
            return (.all, [CustomHideRuleCondition(field: mappedField, op: .regex, value: trimmed)])
        case .anyWord:
            let terms = NotificationRuleMatcher.anyWordTerms(from: trimmed)
            let rows = terms.map { CustomHideRuleCondition(field: mappedField, op: .contains, value: $0) }
            return (.any, rows)
        case .allWords:
            if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
                let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                return (.all, [CustomHideRuleCondition(field: mappedField, op: .contains, value: inner)])
            }
            let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            let rows = words.map { CustomHideRuleCondition(field: mappedField, op: .contains, value: $0) }
            return (.all, rows)
        }
    }

    /// Deterministic payload signature used to break ties on equal `updatedAt` during sync
    /// so concurrent edits converge commutatively across devices (FilterSync.tla).
    public var canonicalPayloadSignature: String {
        let joinedApps = apps.sorted().joined(separator: "\u{001E}")
        let joinedConditions = conditions
            .map { "\($0.field.rawValue)\u{001D}\($0.op.rawValue)\u{001D}\($0.trimmedValue)" }
            .joined(separator: "\u{001E}")
        return "\(joinedApps)\u{001F}\(field.rawValue)\u{001F}\(matchMode.rawValue)\u{001F}\(pattern)\u{001F}\(combinator.rawValue)\u{001F}\(joinedConditions)"
    }

    public static func normalizeApps(_ apps: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in apps {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "Unknown app" else { continue }
            let key = SyncLogicalKey.canonicalAppName(trimmed)
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

public enum CustomHideRuleValidationError: Error, LocalizedError, Equatable, Sendable {
    case emptyPattern
    case appFieldRequiresApps
    case regexTooLong(max: Int)
    case invalidRegex(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPattern:
            return "Enter a value for every condition."
        case .appFieldRequiresApps:
            return "Select at least one app when hiding all alerts from an app."
        case .regexTooLong(let max):
            return "Regex pattern must be \(max) characters or fewer."
        case .invalidRegex(let message):
            return "Invalid regular expression: \(message)"
        }
    }
}

/// Shared, deterministic notification text-matching primitives used by both
/// user-defined custom hide rules and `AgentEgressEvaluator`.
public enum NotificationRuleMatcher {
    public static let maxRegexLength = 256

    /// Validates and compiles a case-insensitive regex pattern for rule evaluation.
    public static func compileRegex(_ pattern: String) throws -> NSRegularExpression {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CustomHideRuleValidationError.emptyPattern
        }
        guard trimmed.count <= maxRegexLength else {
            throw CustomHideRuleValidationError.regexTooLong(max: maxRegexLength)
        }
        do {
            return try NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])
        } catch {
            throw CustomHideRuleValidationError.invalidRegex(error.localizedDescription)
        }
    }

    /// Validates a custom hide rule before saving or previewing.
    public static func validate(_ rule: CustomHideRule) throws {
        if !rule.conditions.isEmpty {
            for condition in rule.conditions {
                let trimmed = condition.trimmedValue
                guard !trimmed.isEmpty else {
                    throw CustomHideRuleValidationError.emptyPattern
                }
                if condition.op == .regex {
                    _ = try compileRegex(trimmed)
                }
            }
            return
        }
        if rule.field == .app {
            guard !rule.apps.isEmpty else {
                throw CustomHideRuleValidationError.appFieldRequiresApps
            }
            return
        }
        let trimmed = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CustomHideRuleValidationError.emptyPattern
        }
        if rule.matchMode == .regex {
            _ = try compileRegex(trimmed)
        }
    }

    /// Splits a pattern into individual terms for `anyWord` (OR) mode:
    /// - If commas are present, splits on commas (allowing multi-word phrases per branch).
    /// - Otherwise, splits on whitespace (matching any single word).
    public static func anyWordTerms(from pattern: String) -> [String] {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.contains(",") {
            return trimmed
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return trimmed
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// Evaluates the shared blocked-word / `allWords` rule syntax against already-lowercased text:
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

    /// Evaluates `pattern` against `text` using `mode`.
    public static func matchesText(
        _ text: String,
        pattern: String,
        mode: CustomHideRuleMatchMode,
        compiledRegex: NSRegularExpression? = nil
    ) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !text.isEmpty else { return false }

        switch mode {
        case .allWords:
            return matchesBlockedWord(text.lowercased(), rule: trimmed)

        case .anyWord:
            let lower = text.lowercased()
            let terms = anyWordTerms(from: trimmed)
            guard !terms.isEmpty else { return false }
            return terms.contains { lower.contains($0.lowercased()) }

        case .exactPhrase:
            return text.lowercased().contains(trimmed.lowercased())

        case .regex:
            let regex: NSRegularExpression?
            if let compiledRegex {
                regex = compiledRegex
            } else {
                regex = try? compileRegex(trimmed)
            }
            guard let regex else { return false }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.firstMatch(in: text, range: range) != nil
        }
    }

    /// Evaluates a single structured `CustomHideRuleCondition` against notification text fields.
    public static func matchesCondition(
        _ condition: CustomHideRuleCondition,
        title: String,
        subtitle: String,
        body: String,
        compiledRegex: NSRegularExpression? = nil
    ) -> Bool {
        let trimmedValue = condition.trimmedValue
        guard !trimmedValue.isEmpty else { return false }

        let target: String
        switch condition.field {
        case .title: target = title
        case .subtitle: target = subtitle
        case .body: target = body
        case .any: target = "\(title) \(subtitle) \(body)"
        }
        guard !target.isEmpty else { return false }

        switch condition.op {
        case .contains:
            return target.lowercased().contains(trimmedValue.lowercased())
        case .equals:
            return target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == trimmedValue.lowercased()
        case .regex:
            let regex = compiledRegex ?? (try? compileRegex(trimmedValue))
            guard let regex else { return false }
            let range = NSRange(target.startIndex..<target.endIndex, in: target)
            return regex.firstMatch(in: target, range: range) != nil
        }
    }

    /// Evaluates whether a `CustomHideRule` matches a notification's app and text fields.
    public static func matchesRule(
        _ rule: CustomHideRule,
        app: String,
        title: String,
        subtitle: String,
        body: String,
        compiledRegex: NSRegularExpression? = nil
    ) -> Bool {
        if !rule.apps.isEmpty {
            let canonicalApp = SyncLogicalKey.canonicalAppName(app)
            guard rule.canonicalApps.contains(canonicalApp) else { return false }
        }
        if !rule.conditions.isEmpty {
            switch rule.combinator {
            case .all:
                return rule.conditions.allSatisfy {
                    matchesCondition($0, title: title, subtitle: subtitle, body: body)
                }
            case .any:
                return rule.conditions.contains {
                    matchesCondition($0, title: title, subtitle: subtitle, body: body)
                }
            }
        }
        switch rule.field {
        case .app:
            return !rule.apps.isEmpty
        case .title:
            return matchesText(title, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        case .body:
            return matchesText(body, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        case .subtitle:
            return matchesText(subtitle, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        case .titleAndBody:
            let combined = "\(title) \(body)"
            return matchesText(combined, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        case .any:
            let combined = "\(title) \(subtitle) \(body)"
            return matchesText(combined, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        }
    }

    /// Returns all case-insensitive match ranges in `text` for a blocked-word (`allWords`) rule.
    public static func blockedWordMatchRanges(in text: String, rule: String) -> [Range<String.Index>] {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !text.isEmpty else { return [] }
        let needles: [String]
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            needles = inner.isEmpty ? [] : [inner]
        } else {
            needles = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        return substringMatchRanges(in: text, needles: needles)
    }

    /// Returns all match ranges in `text` for a custom hide rule pattern and mode.
    public static func matchRanges(
        in text: String,
        pattern: String,
        mode: CustomHideRuleMatchMode,
        compiledRegex: NSRegularExpression? = nil
    ) -> [Range<String.Index>] {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !text.isEmpty else { return [] }

        switch mode {
        case .allWords:
            return blockedWordMatchRanges(in: text, rule: trimmed)
        case .anyWord:
            return substringMatchRanges(in: text, needles: anyWordTerms(from: trimmed))
        case .exactPhrase:
            return substringMatchRanges(in: text, needles: [trimmed])
        case .regex:
            let regex = compiledRegex ?? (try? compileRegex(trimmed))
            guard let regex else { return [] }
            let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.matches(in: text, range: nsRange).compactMap { Range($0.range, in: text) }
        }
    }

    private static func substringMatchRanges(in text: String, needles: [String]) -> [Range<String.Index>] {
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
}

/// Pre-compiled representation of a single structured condition row.
public struct CompiledCustomHideCondition: Sendable {
    public let condition: CustomHideRuleCondition
    public let compiledRegex: NSRegularExpression?

    public init(_ condition: CustomHideRuleCondition) {
        self.condition = condition
        if condition.op == .regex {
            self.compiledRegex = try? NotificationRuleMatcher.compileRegex(condition.value)
        } else {
            self.compiledRegex = nil
        }
    }

    public func matches(title: String, subtitle: String, body: String) -> Bool {
        NotificationRuleMatcher.matchesCondition(
            condition,
            title: title,
            subtitle: subtitle,
            body: body,
            compiledRegex: compiledRegex
        )
    }
}

/// Pre-compiled representation of an enabled `CustomHideRule` for fast repeated evaluation
/// inside SQLite custom functions and batch previews.
public struct CompiledCustomHideRule: Sendable {
    public let rule: CustomHideRule
    public let canonicalApps: Set<String>
    public let compiledRegex: NSRegularExpression?
    public let compiledConditions: [CompiledCustomHideCondition]

    public init(_ rule: CustomHideRule) {
        self.rule = rule
        self.canonicalApps = rule.canonicalApps
        if !rule.conditions.isEmpty {
            self.compiledRegex = nil
            self.compiledConditions = rule.conditions.map(CompiledCustomHideCondition.init)
        } else {
            self.compiledConditions = []
            if rule.field != .app, rule.matchMode == .regex {
                self.compiledRegex = try? NotificationRuleMatcher.compileRegex(rule.pattern)
            } else {
                self.compiledRegex = nil
            }
        }
    }

    public func matches(app: String, title: String, subtitle: String, body: String) -> Bool {
        if !canonicalApps.isEmpty {
            guard canonicalApps.contains(SyncLogicalKey.canonicalAppName(app)) else { return false }
        }
        if !compiledConditions.isEmpty {
            switch rule.combinator {
            case .all:
                return compiledConditions.allSatisfy { $0.matches(title: title, subtitle: subtitle, body: body) }
            case .any:
                return compiledConditions.contains { $0.matches(title: title, subtitle: subtitle, body: body) }
            }
        }
        switch rule.field {
        case .app:
            return !canonicalApps.isEmpty
        case .title:
            return NotificationRuleMatcher.matchesText(title, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        case .body:
            return NotificationRuleMatcher.matchesText(body, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        case .subtitle:
            return NotificationRuleMatcher.matchesText(subtitle, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        case .titleAndBody:
            let combined = "\(title) \(body)"
            return NotificationRuleMatcher.matchesText(combined, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        case .any:
            let combined = "\(title) \(subtitle) \(body)"
            return NotificationRuleMatcher.matchesText(combined, pattern: rule.pattern, mode: rule.matchMode, compiledRegex: compiledRegex)
        }
    }
}
