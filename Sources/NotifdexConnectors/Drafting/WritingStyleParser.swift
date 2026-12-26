import Foundation

/// Structured writing-style directives resolved from global default style notes and optional
/// per-person override notes (#351). Per-person directives strictly take precedence over conflicting
/// global defaults.
public struct WritingStyleDirectives: Codable, Equatable, Hashable, Sendable {
    public enum Tone: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case executive
        case formal
        case neutral
        case casual
        case warm
    }

    public enum Verbosity: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case brief
        case concise
        case balanced
        case detailed
    }

    public enum GreetingStyle: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case automatic
        case formal
        case standard
        case casual
        case warm
        case none
    }

    public let tone: Tone
    public let verbosity: Verbosity
    public let bulletPoints: Bool
    public let directActionNextSteps: Bool
    public let greetingStyle: GreetingStyle
    public let signOff: String?
    public let avoidExclamation: Bool
    public let avoidEmoji: Bool
    public let allowEmoji: Bool

    public init(
        tone: Tone = .neutral,
        verbosity: Verbosity = .balanced,
        bulletPoints: Bool = false,
        directActionNextSteps: Bool = false,
        greetingStyle: GreetingStyle = .automatic,
        signOff: String? = nil,
        avoidExclamation: Bool = false,
        avoidEmoji: Bool = false,
        allowEmoji: Bool = false
    ) {
        self.tone = tone
        self.verbosity = verbosity
        self.bulletPoints = bulletPoints
        self.directActionNextSteps = directActionNextSteps
        self.greetingStyle = greetingStyle
        self.signOff = signOff
        self.avoidExclamation = avoidExclamation
        self.avoidEmoji = avoidEmoji
        self.allowEmoji = allowEmoji
    }

    public static let `default` = WritingStyleDirectives()

    /// Concise human-readable summary suitable for trusted on-device prompt envelopes.
    public func promptSummary() -> String {
        var parts: [String] = [
            "tone=\(tone.rawValue)",
            "verbosity=\(verbosity.rawValue)"
        ]
        if bulletPoints {
            parts.append("bullets=yes")
        }
        if directActionNextSteps {
            parts.append("direct_next_steps=yes")
        }
        if greetingStyle != .automatic {
            parts.append("greeting=\(greetingStyle.rawValue)")
        }
        if let signOff, !signOff.isEmpty {
            parts.append("sign_off=\"\(signOff)\"")
        }
        if avoidExclamation {
            parts.append("avoid_exclamation=yes")
        }
        if avoidEmoji {
            parts.append("emoji=avoid")
        } else if allowEmoji {
            parts.append("emoji=allow")
        }
        return parts.joined(separator: ", ")
    }
}

/// Deterministic parser that converts freeform `WritingStyleProfile.styleNotes` into structured
/// `WritingStyleDirectives`, enforcing strict per-person precedence over conflicting global defaults (#351).
public enum WritingStyleParser {
    private enum SignOffOverride: Equatable {
        case set(String)
        case disabled
    }

    private enum EmojiPreference: Equatable {
        case avoid
        case allow
    }

    private struct StylePatch {
        var tone: WritingStyleDirectives.Tone?
        var verbosity: WritingStyleDirectives.Verbosity?
        var bulletPoints: Bool?
        var directActionNextSteps: Bool?
        var greetingStyle: WritingStyleDirectives.GreetingStyle?
        var signOff: SignOffOverride?
        var avoidExclamation: Bool?
        var emojiPreference: EmojiPreference?
    }

    /// Resolves effective `WritingStyleDirectives` by applying `globalStyleNotes` over neutral defaults
    /// and then applying `personStyleNotes` with strict precedence on every specified directive.
    public static func resolve(
        globalStyleNotes: String?,
        personStyleNotes: String?
    ) -> WritingStyleDirectives {
        let globalPatch = parseLayer(globalStyleNotes)
        let personPatch = parseLayer(personStyleNotes)

        let tone = personPatch.tone ?? globalPatch.tone ?? .neutral
        let verbosity = personPatch.verbosity ?? globalPatch.verbosity ?? .balanced
        let bulletPoints = personPatch.bulletPoints ?? globalPatch.bulletPoints ?? false
        let directActionNextSteps = personPatch.directActionNextSteps ?? globalPatch.directActionNextSteps ?? false
        let greetingStyle = personPatch.greetingStyle ?? globalPatch.greetingStyle ?? .automatic

        let effectiveSignOffOverride = personPatch.signOff ?? globalPatch.signOff
        let signOff: String?
        switch effectiveSignOffOverride {
        case .set(let value):
            signOff = value
        case .disabled, .none:
            signOff = nil
        }

        let avoidExclamation = personPatch.avoidExclamation ?? globalPatch.avoidExclamation ?? false

        let effectiveEmoji = personPatch.emojiPreference ?? globalPatch.emojiPreference
        let avoidEmoji: Bool
        let allowEmoji: Bool
        switch effectiveEmoji {
        case .avoid:
            avoidEmoji = true
            allowEmoji = false
        case .allow:
            avoidEmoji = false
            allowEmoji = true
        case .none:
            avoidEmoji = false
            allowEmoji = false
        }

        return WritingStyleDirectives(
            tone: tone,
            verbosity: verbosity,
            bulletPoints: bulletPoints,
            directActionNextSteps: directActionNextSteps,
            greetingStyle: greetingStyle,
            signOff: signOff,
            avoidExclamation: avoidExclamation,
            avoidEmoji: avoidEmoji,
            allowEmoji: allowEmoji
        )
    }

    // MARK: - Layer Parsing

    private static func parseLayer(_ rawNotes: String?) -> StylePatch {
        guard let rawNotes else { return StylePatch() }
        let sanitized = PromptInjectionIsolation.sanitizeUntrustedText(rawNotes, maxChars: 1_500)
        guard !sanitized.isEmpty else { return StylePatch() }

        let lower = sanitized.lowercased()
        var patch = StylePatch()

        patch.tone = parseTone(lower)
        patch.verbosity = parseVerbosity(lower)
        patch.bulletPoints = parseBulletPoints(lower)
        patch.directActionNextSteps = parseDirectActionNextSteps(lower)
        patch.greetingStyle = parseGreetingStyle(lower)
        patch.signOff = parseSignOff(original: sanitized, lower: lower)
        patch.avoidExclamation = parseAvoidExclamation(lower)
        patch.emojiPreference = parseEmojiPreference(lower)

        return patch
    }

    private static func parseTone(_ lower: String) -> WritingStyleDirectives.Tone? {
        let wantsWarm = matchesAny(lower, patterns: [
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bwarm(?:ly)?\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bfriendly\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bfriend\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bempathetic\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bpersonable\b"#
        ])
        let wantsCasual = matchesAny(lower, patterns: [
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bcasual(?:ly)?\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\binformal\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\brelaxed\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bconversational\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\blaid[\s-]back\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bchill\b"#
        ])
        let wantsExecutive = matchesAny(lower, patterns: [
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bexecutive\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bboardroom\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bbluf\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bbottom[\s-]line\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bcrisp\b"#
        ])
        let wantsFormal = matchesAny(lower, patterns: [
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bformal(?:ly)?\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bprofessional(?:ly)?\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bpolished\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bcourteous\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bbusinesslike\b"#
        ])
        let wantsNeutral = matchesAny(lower, patterns: [
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bneutral\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bmatter[\s-]of[\s-]fact\b"#,
            #"(?<!not\s)(?<!avoid\s)(?<!no\s)\bobjective\b"#
        ])

        if wantsExecutive {
            return .executive
        }
        if wantsFormal {
            return .formal
        }
        if wantsWarm {
            return .warm
        }
        if wantsCasual {
            return .casual
        }
        if wantsNeutral {
            return .neutral
        }
        return nil
    }

    private static func parseVerbosity(_ lower: String) -> WritingStyleDirectives.Verbosity? {
        if matchesAny(lower, patterns: [
            #"\bbrief(?:ly)?\b"#,
            #"\bvery\s+short\b"#,
            #"\bultra[\s-]short\b"#,
            #"\bone[\s-]liner\b"#,
            #"\bterse\b"#,
            #"\bshort\b"#
        ]) {
            return .brief
        }
        if matchesAny(lower, patterns: [
            #"\bconcise(?:ly)?\b"#,
            #"\bsuccinct(?:ly)?\b"#,
            #"\bcompact\b"#,
            #"\bto\s+the\s+point\b"#,
            #"\bpunchy\b"#
        ]) {
            return .concise
        }
        if matchesAny(lower, patterns: [
            #"\bdetailed\b"#,
            #"\bthorough(?:ly)?\b"#,
            #"\bcomprehensive\b"#,
            #"\bin[\s-]depth\b"#,
            #"\belaborate\b"#,
            #"\bfull\s+context\b"#
        ]) {
            return .detailed
        }
        if matchesAny(lower, patterns: [
            #"\bbalanced\b"#,
            #"\bmoderate\s+length\b"#,
            #"\bmedium\s+length\b"#
        ]) {
            return .balanced
        }
        return nil
    }

    private static func parseBulletPoints(_ lower: String) -> Bool? {
        if matchesAny(lower, patterns: [
            #"\b(?:no|avoid|without|skip|never\s+use)\s+bullets?\b"#,
            #"\b(?:no|avoid|without|skip)\s+bullet\s+points?\b"#,
            #"\bprose\s+only\b"#,
            #"\bno\s+lists?\b"#
        ]) {
            return false
        }
        if matchesAny(lower, patterns: [
            #"\bbullet\s+points?\b"#,
            #"\bbulleted\b"#,
            #"\buse\s+bullets?\b"#,
            #"\bbullets\b"#
        ]) {
            return true
        }
        return nil
    }

    private static func parseDirectActionNextSteps(_ lower: String) -> Bool? {
        if matchesAny(lower, patterns: [
            #"\b(?:no|avoid|without|skip)\s+(?:next\s+steps?|action\s+items?)\b"#
        ]) {
            return false
        }
        if matchesAny(lower, patterns: [
            #"\bnext\s+steps?\b"#,
            #"\baction\s+items?\b"#,
            #"\baction[\s-]oriented\b"#,
            #"\bdirect\s+action\b"#,
            #"\bclear\s+(?:next\s+step|ask|owner)\b"#,
            #"\bcall\s+to\s+action\b"#
        ]) {
            return true
        }
        return nil
    }

    private static func parseGreetingStyle(_ lower: String) -> WritingStyleDirectives.GreetingStyle? {
        if matchesAny(lower, patterns: [
            #"\b(?:no|skip|without|omit|avoid)\s+(?:greeting|salutation)\b"#
        ]) {
            return WritingStyleDirectives.GreetingStyle.none
        }
        if matchesAny(lower, patterns: [
            #"\bformal\s+greeting\b"#,
            #"\b(?:use|start\s+with)\s+hello\b"#
        ]) {
            return .formal
        }
        if matchesAny(lower, patterns: [
            #"\bwarm\s+greeting\b"#,
            #"\bfriendly\s+greeting\b"#
        ]) {
            return .warm
        }
        if matchesAny(lower, patterns: [
            #"\bcasual\s+greeting\b"#,
            #"\b(?:use|start\s+with)\s+hey\b"#
        ]) {
            return .casual
        }
        if matchesAny(lower, patterns: [
            #"\b(?:use|start\s+with)\s+hi\b"#
        ]) {
            return .standard
        }
        return nil
    }

    private static func parseSignOff(original: String, lower: String) -> SignOffOverride? {
        if matchesAny(lower, patterns: [
            #"\b(?:no|without|skip|omit|avoid)\s+sign[\s-]?off\b"#,
            #"\b(?:no|without|skip|omit|avoid)\s+closing\b"#
        ]) {
            return .disabled
        }

        let patterns = [
            #"(?i)\bsign[\s-]?off\s*(?::|=|\bwith\b|\bas\b)\s*([^\n;]+)"#,
            #"(?i)\bclosing\s*(?::|=|\bwith\b)\s*([^\n;]+)"#,
            #"(?i)\bend\s+with\s*:?\s*([^\n;]+)"#
        ]

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let nsRange = NSRange(original.startIndex..<original.endIndex, in: original)
            guard let match = regex.firstMatch(in: original, range: nsRange),
                  match.numberOfRanges >= 2,
                  let valueRange = Range(match.range(at: 1), in: original) else {
                continue
            }
            let rawCandidate = String(original[valueRange])
            let cleaned = cleanSignOffCandidate(rawCandidate)
            if !cleaned.isEmpty {
                return .set(cleaned)
            }
        }
        return nil
    }

    private static func cleanSignOffCandidate(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Trim at a comma if another style directive begins after the comma (e.g. "Best, no emojis").
        let trailingDirectivePattern = #",\s*(?:no|avoid|use|allow|keep|skip|without|casual|formal|executive|warm|friendly|brief|concise|detailed|balanced|bullet|bullets|direct|action|next\s+step|emoji|emojis|exclamation|greeting)\b.*$"#
        if let regex = try? NSRegularExpression(pattern: trailingDirectivePattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(value.startIndex..<value.endIndex, in: value)
            value = regex.stringByReplacingMatches(in: value, range: nsRange, withTemplate: "")
        }

        // Trim trailing sentence period only when followed by another directive sentence.
        if let sentenceBoundary = value.range(of: ". ") {
            value = String(value[..<sentenceBoundary.lowerBound])
        }

        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2) ||
            (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2) {
            value = String(value.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Remove trailing period if it was just the end of the style notes sentence.
        if value.hasSuffix(".") && !value.hasSuffix("...") {
            value.removeLast()
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return PromptInjectionIsolation.sanitizeUntrustedText(value, maxChars: 60)
    }

    private static func parseAvoidExclamation(_ lower: String) -> Bool? {
        if matchesAny(lower, patterns: [
            #"\b(?:no|avoid|without|skip|never\s+use)\s+exclamations?\b"#,
            #"\b(?:no|avoid|without)\s+exclamation\s+(?:marks?|points?)\b"#,
            #"\b(?:no|avoid)\s+!\b"#
        ]) {
            return true
        }
        if matchesAny(lower, patterns: [
            #"\b(?:allow|use|include)\s+exclamations?\b"#,
            #"\bexclamations?\s+(?:ok|okay|fine|allowed)\b"#
        ]) {
            return false
        }
        return nil
    }

    private static func parseEmojiPreference(_ lower: String) -> EmojiPreference? {
        if matchesAny(lower, patterns: [
            #"\b(?:no|avoid|without|skip|zero|never\s+use)\s+emojis?\b"#
        ]) {
            return .avoid
        }
        if matchesAny(lower, patterns: [
            #"\b(?:allow|use|include|add|light)\s+emojis?\b"#,
            #"\bemojis?\s+(?:ok|okay|fine|allowed|welcome)\b"#
        ]) {
            return .allow
        }
        return nil
    }

    private static func matchesAny(_ text: String, patterns: [String]) -> Bool {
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
