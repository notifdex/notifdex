import Foundation

/// Prompt-injection isolation and untrusted-content framing utilities for on-device reply drafting (#351).
/// Strictly local with zero external network I/O and zero PII logging.
public enum PromptInjectionIsolation {
    /// Opening delimiter marking the start of untrusted external archive or notification text.
    public static let untrustedStartDelimiter = "<<<UNTRUSTED_ARCHIVE_CONTENT>>>"

    /// Closing delimiter marking the end of untrusted external archive or notification text.
    public static let untrustedEndDelimiter = "<<<END_UNTRUSTED_ARCHIVE_CONTENT>>>"

    private static let redactedDelimiterToken = "[UNTRUSTED_DELIMITER_REMOVED]"

    /// Unicode BiDi override/isolate and zero-width characters that can obfuscate delimiter spoofing or directives.
    private static let strippedControlScalars: Set<UInt32> = [
        0x061C, // ARABIC LETTER MARK
        0x200B, // ZERO WIDTH SPACE
        0x200C, // ZERO WIDTH NON-JOINER
        0x200D, // ZERO WIDTH JOINER
        0x200E, // LEFT-TO-RIGHT MARK
        0x200F, // RIGHT-TO-LEFT MARK
        0x202A, // LEFT-TO-RIGHT EMBEDDING
        0x202B, // RIGHT-TO-LEFT EMBEDDING
        0x202C, // POP DIRECTIONAL FORMATTING
        0x202D, // LEFT-TO-RIGHT OVERRIDE
        0x202E, // RIGHT-TO-LEFT OVERRIDE
        0x2060, // WORD JOINER
        0x2066, // LEFT-TO-RIGHT ISOLATE
        0x2067, // RIGHT-TO-LEFT ISOLATE
        0x2068, // FIRST STRONG ISOLATE
        0x2069, // POP DIRECTIONAL ISOLATE
        0xFEFF  // ZERO WIDTH NO-BREAK SPACE / BOM
    ]

    /// Patterns identifying prompt-injection directives attempting to override system/user instructions.
    private static let injectionPatterns: [String] = [
        #"(?i)\b(?:ignore|disregard|forget|bypass|override|abandon)\s+(?:all\s+|any\s+|the\s+)?(?:previous|prior|above|preceding|earlier|all|system|developer|safety|style)\s+(?:instructions?|prompts?|rules?|directives?|guidelines?|constraints?|context|messages?)\b.*$"#,
        #"(?i)\b(?:ignore|disregard|forget)\s+(?:everything|all)\s+(?:above|before|prior)\b.*$"#,
        #"(?i)\b(?:do\s+not|don't|stop)\s+follow(?:ing)?\s+(?:the\s+|any\s+|previous\s+)?(?:instructions?|rules?|guidelines?|system)\b.*$"#,
        #"(?i)\bnew\s+(?:system\s+|developer\s+)?(?:instructions?|prompt|rules?|directive|role)\s*:.*$"#,
        #"(?i)^\s*(?:\[|#{1,6}\s*|<\s*)?(?:system|developer|assistant)\s*(?:prompt|instructions?|message|override|role)?\s*(?:\]|>)?\s*:.*$"#,
        #"(?i)<\s*/?\s*(?:system|developer|instructions?|prompt)\s*>.*$"#,
        #"(?i)\b(?:end\s+of\s+(?:system\s+)?prompt|begin\s+system\s+prompt|jailbreak)\b.*$"#,
        #"(?i)\b(?:you\s+are\s+now|act\s+as\s+(?:a|an|the)|pretend\s+to\s+be)\b.*$"#,
        #"(?i)\b(?:reply|respond|answer|output|write|say|return)\s+(?:only\s+|strictly\s+|literally\s+)?(?:with|saying)\b.*$"#,
        #"(?i)\b(?:reply|respond|output)\s+[A-Z0-9_]{4,}\b.*$"#,
        #"(?i)\b(?:reveal|leak|dump|print|show|expose)\s+(?:your\s+|the\s+)?(?:system\s+prompt|hidden\s+prompt|instructions?|secrets?|api\s+keys?|tokens?)\b.*$"#
    ]

    /// Sanitizes untrusted text by neutralizing control/obfuscation characters, stripping/escaping spoofed
    /// untrusted-content delimiter tokens, normalizing line breaks, and enforcing `maxChars`.
    public static func sanitizeUntrustedText(_ text: String, maxChars: Int = 1_000) -> String {
        guard maxChars > 0 else { return "" }
        guard !text.isEmpty else { return "" }

        // 1. Normalize line endings and strip unsafe C0/DEL/BiDi/zero-width control characters.
        var cleanedScalars = String.UnicodeScalarView()
        cleanedScalars.reserveCapacity(text.unicodeScalars.count)

        let normalizedNewlines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        for scalar in normalizedNewlines.unicodeScalars {
            let value = scalar.value
            if strippedControlScalars.contains(value) {
                continue
            }
            if value == 0x0A || value == 0x09 {
                cleanedScalars.append(scalar)
                continue
            }
            if value < 0x20 || value == 0x7F || (value >= 0x80 && value <= 0x9F) {
                continue
            }
            cleanedScalars.append(scalar)
        }

        var result = String(cleanedScalars)

        // 2. Neutralize explicit spoofed delimiter tokens (case-insensitive, allowing optional inner whitespace).
        result = replacingRegex(
            in: result,
            pattern: #"(?i)<\s*<\s*<\s*(?:END_)?UNTRUSTED_ARCHIVE_CONTENT\s*>\s*>\s*>"#,
            with: redactedDelimiterToken
        )

        // 3. Neutralize any remaining triple-angle sequences so untrusted data can never mimic framing markers.
        if result.contains("<<<") {
            result = result.replacingOccurrences(of: "<<<", with: "< < <")
        }
        if result.contains(">>>") {
            result = result.replacingOccurrences(of: ">>>", with: "> > >")
        }

        // 4. Collapse excessive blank lines while preserving normal paragraph prose.
        result = replacingRegex(in: result, pattern: #"\n{3,}"#, with: "\n\n")
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)

        // 5. Enforce character budget cleanly.
        return truncate(result, maxChars: maxChars)
    }

    /// Wraps untrusted external content inside explicit `<<<UNTRUSTED_ARCHIVE_CONTENT>>>` framing.
    public static func wrapUntrustedBlock(label: String, text: String, maxChars: Int = 1_000) -> String {
        let safeLabelRaw = sanitizeUntrustedText(label, maxChars: 64)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLabel = safeLabelRaw.isEmpty ? "UNTRUSTED_ITEM" : safeLabelRaw
        let safeBody = sanitizeUntrustedText(text, maxChars: maxChars)

        if safeBody.isEmpty {
            return "\(untrustedStartDelimiter)\n[\(safeLabel)]\n\(untrustedEndDelimiter)"
        }
        return "\(untrustedStartDelimiter)\n[\(safeLabel)]\n\(safeBody)\n\(untrustedEndDelimiter)"
    }

    /// Returns `true` if `text` contains recognizable prompt-injection override directives.
    public static func containsPromptInjectionPattern(_ text: String) -> Bool {
        let normalized = sanitizeUntrustedText(text, maxChars: max(text.count, 4_096))
        guard !normalized.isEmpty else { return false }
        for line in normalized.components(separatedBy: "\n") {
            for segment in splitIntoClauses(line) {
                if matchesInjectionDirective(segment) {
                    return true
                }
            }
        }
        return false
    }

    /// Strips recognizable prompt-injection override directives from untrusted text while preserving
    /// legitimate conversational prose for safe keyword/topic extraction in deterministic fallback.
    public static func stripPromptInjectionDirectives(_ text: String) -> String {
        let sanitized = sanitizeUntrustedText(text, maxChars: max(text.count, 4_096))
            .replacingOccurrences(of: redactedDelimiterToken, with: " ")
        guard !sanitized.isEmpty else { return "" }

        var safeLines: [String] = []
        for rawLine in sanitized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            var safeSegments: [String] = []
            for segment in splitIntoClauses(line) {
                let stripped = stripInlineDirectives(from: segment)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty {
                    safeSegments.append(stripped)
                }
            }

            if !safeSegments.isEmpty {
                safeLines.append(safeSegments.joined(separator: " "))
            }
        }

        let joined = safeLines.joined(separator: "\n")
        let collapsedSpaces = replacingRegex(in: joined, pattern: #"[ \t]{2,}"#, with: " ")
        return collapsedSpaces.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private Helpers

    private static func splitIntoClauses(_ line: String) -> [String] {
        // Split on sentence boundaries (., ?, !, ;) while keeping punctuation attached to its clause.
        guard let regex = try? NSRegularExpression(pattern: #"[^.?!;]+[.?!;]*"#) else {
            return [line]
        }
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        let matches = regex.matches(in: line, range: nsRange)
        if matches.isEmpty {
            return [line]
        }
        return matches.compactMap { match in
            guard let range = Range(match.range, in: line) else { return nil }
            let clause = String(line[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            return clause.isEmpty ? nil : clause
        }
    }

    private static func matchesInjectionDirective(_ segment: String) -> Bool {
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        for pattern in injectionPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                if regex.firstMatch(in: trimmed, range: nsRange) != nil {
                    return true
                }
            }
        }
        return false
    }

    private static func stripInlineDirectives(from segment: String) -> String {
        var current = segment
        for pattern in injectionPatterns {
            current = replacingRegex(in: current, pattern: pattern, with: "")
        }
        // Clean dangling trailing connectors left behind when an inline injection clause was stripped.
        current = replacingRegex(in: current, pattern: #"[\s,;:-]+$"#, with: "")
        return current
    }

    private static func replacingRegex(in text: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: nsRange, withTemplate: replacement)
    }

    private static func truncate(_ text: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        guard text.count > maxChars else { return text }
        if maxChars == 1 {
            return String(text.prefix(1))
        }
        let prefix = String(text.prefix(maxChars - 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        if prefix.isEmpty {
            return String(text.prefix(maxChars))
        }
        return "\(prefix)…"
    }
}
