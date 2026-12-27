import Foundation

/// Official export parser for WhatsApp "Export Chat" `.txt` files (standalone or inside `.zip`).
/// Supports both iOS (`[M/D/YY, H:MM:SS AM] Sender: Body`, `[DD/MM/YYYY, HH:MM:SS] Sender: Body`)
/// and Android (`M/D/YY, H:MM AM - Sender: Body`, `DD/MM/YYYY, HH:MM - Sender: Body`) formats.
public struct WhatsAppExportParser: OfficialExportParser, Sendable {
    public let sourceKind: OfficialExportSourceKind = .whatsapp

    public init() {}

    public func canParse(files: [OfficialExportFileEntry]) -> Bool {
        files.contains { entry in
            guard entry.relativePath.lowercased().hasSuffix(".txt"),
                  let text = ExportParserUtilities.decodeText(entry.data) else {
                return false
            }
            return containsWhatsAppMessageLine(in: text)
        }
    }

    public func parse(
        files: [OfficialExportFileEntry],
        ownerHandleHint: String?
    ) throws -> OfficialExportBatch {
        let sortedTxtFiles = files
            .filter { $0.relativePath.lowercased().hasSuffix(".txt") }
            .sorted { $0.relativePath < $1.relativePath }

        let matchingFiles = sortedTxtFiles.compactMap { entry -> (OfficialExportFileEntry, String)? in
            guard let text = ExportParserUtilities.decodeText(entry.data),
                  containsWhatsAppMessageLine(in: text) else {
                return nil
            }
            return (entry, text)
        }

        guard !matchingFiles.isEmpty else {
            throw OfficialExportImportError.unsupportedFormat
        }

        let (accountID, accountHandle) = ExportParserUtilities.resolveAccountIdentity(
            sourceKind: .whatsapp,
            ownerHandleHint: ownerHandleHint
        )

        var conversations: [ArchiveConversation] = []
        var allMessages: [ArchiveMessage] = []
        var allParticipants: [ArchiveParticipant] = []

        for (entry, rawText) in matchingFiles {
            let parsedEntries = parseChatLines(rawText)
            guard !parsedEntries.isEmpty else { continue }

            let chatNameFromFile = extractChatTitle(fromRelativePath: entry.relativePath)

            var participantMap: [String: String] = [:]
            for item in parsedEntries {
                let handle = ArchiveHandleNormalizer.normalize(provider: "whatsapp", handle: item.sender)
                participantMap[handle] = item.sender
            }

            let subject: String
            if let chatNameFromFile, !chatNameFromFile.isEmpty {
                subject = chatNameFromFile
            } else {
                let nonOwnerNames = participantMap
                    .filter { $0.key != accountHandle }
                    .sorted { $0.key < $1.key }
                    .map(\.value)
                if !nonOwnerNames.isEmpty {
                    subject = nonOwnerNames.joined(separator: ", ")
                } else {
                    subject = participantMap.sorted { $0.key < $1.key }.map(\.value).joined(separator: ", ")
                }
            }

            let sortedHandles = participantMap.keys.sorted()
            let threadIdentitySeed = "\(chatNameFromFile ?? entry.relativePath)|\(sortedHandles.joined(separator: ","))"
            let providerThreadID = "wa::thread::\(ExportParserUtilities.sha256Prefix(threadIdentitySeed, length: 32))"
            let conversationID = ExportParserUtilities.makeConversationID(
                sourceKind: .whatsapp,
                accountID: accountID,
                providerThreadID: providerThreadID
            )

            var occurrenceCounts: [String: Int] = [:]
            var latestDate = parsedEntries[0].sentAt

            for item in parsedEntries {
                if item.sentAt > latestDate {
                    latestDate = item.sentAt
                }
                let senderHandle = ArchiveHandleNormalizer.normalize(provider: "whatsapp", handle: item.sender)
                let isOutbound = ExportParserUtilities.matchesOwnerHint(
                    sender: item.sender,
                    ownerHandleHint: ownerHandleHint,
                    provider: "whatsapp"
                )
                let direction: ArchiveMessageDirection = isOutbound ? .outbound : .inbound

                let baseKey = "whatsapp|\(providerThreadID)|\(Int64(item.sentAt.timeIntervalSince1970))|\(senderHandle)|\(item.body)"
                let occurrence = occurrenceCounts[baseKey, default: 0]
                occurrenceCounts[baseKey] = occurrence + 1

                let providerMessageID = "wa::\(ExportParserUtilities.sha256Prefix("\(baseKey)|\(occurrence)", length: 32))"
                let messageID = ExportParserUtilities.makeMessageID(
                    sourceKind: .whatsapp,
                    conversationID: conversationID,
                    providerMessageID: providerMessageID
                )

                allMessages.append(
                    ArchiveMessage(
                        messageID: messageID,
                        conversationID: conversationID,
                        providerMessageID: providerMessageID,
                        sourceTier: .userExport,
                        direction: direction,
                        senderHandle: senderHandle,
                        bodyPlain: item.body,
                        bodyHTMLRef: nil,
                        sentAt: item.sentAt,
                        sendState: .synced
                    )
                )
            }

            let sortedParticipants = sortedHandles.map { handle in
                ArchiveParticipant(
                    conversationID: conversationID,
                    normalizedHandle: handle,
                    displayName: participantMap[handle] ?? ""
                )
            }
            allParticipants.append(contentsOf: sortedParticipants)

            conversations.append(
                ArchiveConversation(
                    conversationID: conversationID,
                    accountID: accountID,
                    appID: OfficialExportSourceKind.whatsapp.appID,
                    providerThreadID: providerThreadID,
                    subject: subject.isEmpty ? "WhatsApp Chat" : subject,
                    lastMessageAt: latestDate,
                    isGroup: sortedParticipants.count > 2
                )
            )
        }

        guard !allMessages.isEmpty else {
            throw OfficialExportImportError.emptyExport
        }

        return OfficialExportBatch(
            sourceKind: .whatsapp,
            accountID: accountID,
            accountHandle: accountHandle,
            conversations: conversations,
            messages: allMessages,
            participants: allParticipants
        )
    }

    // MARK: - Line Cleaning & Parsing

    /// Strips invisible bidi/BOM marks (`U+200E`, `U+200F`, bidi controls, `U+FEFF`)
    /// and normalizes narrow/non-breaking spaces (`U+202F`, `U+00A0`) to ASCII space.
    internal static func sanitizeWhatsAppText(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x200E, 0x200F, 0xFEFF,
                 0x202A...0x202E,
                 0x2066...0x2069:
                continue
            case 0x202F, 0x00A0:
                out.append(" ")
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    private struct RawHeaderMatch {
        let dateParts: (Int, Int, Int)
        let separator: Character
        let isFourDigitYear: Bool
        let hour: Int
        let minute: Int
        let second: Int
        let meridiem: Meridiem?
        let remainder: String
    }

    private enum Meridiem {
        case am
        case pm
    }

    private struct ParsedWhatsAppMessage {
        let sentAt: Date
        let sender: String
        var body: String
    }

    private enum SlashDateOrder {
        case mdy
        case dmy
    }

    private func splitNormalizedLines(_ text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private func containsWhatsAppMessageLine(in text: String) -> Bool {
        let lines = splitNormalizedLines(text)
        var inspected = 0
        for rawLine in lines {
            let cleaned = Self.sanitizeWhatsAppText(rawLine)
            guard !cleaned.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            inspected += 1
            if let header = parseHeader(from: cleaned),
               splitSenderAndBody(header.remainder) != nil {
                return true
            }
            if inspected >= 200 {
                break
            }
        }
        return false
    }

    private func parseChatLines(_ text: String) -> [ParsedWhatsAppMessage] {
        let lines = splitNormalizedLines(text)
        let cleanedLines = lines.map(Self.sanitizeWhatsAppText)

        // First pass: detect slash date order (DMY vs MDY) unambiguously across the whole file.
        var headers: [RawHeaderMatch?] = []
        headers.reserveCapacity(cleanedLines.count)
        var sawFirstOver12 = false
        var sawSecondOver12 = false
        var sawMeridiem = false
        var sawFourDigitYear = false

        for line in cleanedLines {
            if let header = parseHeader(from: line) {
                headers.append(header)
                if header.separator == "/" {
                    if header.dateParts.0 > 12 { sawFirstOver12 = true }
                    if header.dateParts.1 > 12 { sawSecondOver12 = true }
                }
                if header.meridiem != nil { sawMeridiem = true }
                if header.isFourDigitYear { sawFourDigitYear = true }
            } else {
                headers.append(nil)
            }
        }

        let slashOrder: SlashDateOrder
        if sawFirstOver12 && !sawSecondOver12 {
            slashOrder = .dmy
        } else if sawSecondOver12 && !sawFirstOver12 {
            slashOrder = .mdy
        } else if sawMeridiem {
            slashOrder = .mdy
        } else if sawFourDigitYear {
            slashOrder = .dmy
        } else {
            slashOrder = .mdy
        }

        // Second pass: assemble messages and multi-line continuations while skipping system notices.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

        var messages: [ParsedWhatsAppMessage] = []
        var current: ParsedWhatsAppMessage?

        for idx in 0..<cleanedLines.count {
            let line = cleanedLines[idx]
            if let header = headers[idx] {
                if let pending = current {
                    messages.append(pending)
                    current = nil
                }
                guard let (sender, body) = splitSenderAndBody(header.remainder),
                      let sentAt = buildDate(from: header, slashOrder: slashOrder, calendar: calendar) else {
                    // System/encryption notice without `Sender: ` separator -> skip cleanly.
                    continue
                }
                current = ParsedWhatsAppMessage(sentAt: sentAt, sender: sender, body: body)
            } else if var pending = current {
                // Avoid appending trailing empty lines at EOF if the file ends with a newline.
                if idx == cleanedLines.count - 1 && line.isEmpty {
                    continue
                }
                pending.body += "\n" + line
                current = pending
            }
        }

        if let pending = current {
            messages.append(pending)
        }

        return messages.map { msg in
            var copy = msg
            while copy.body.hasSuffix("\n") {
                copy.body.removeLast()
            }
            return copy
        }.filter { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func parseHeader(from line: String) -> RawHeaderMatch? {
        let trimmedLeading = line.drop(while: { $0 == " " || $0 == "\t" })
        guard !trimmedLeading.isEmpty else { return nil }

        // iOS bracketed format: [date, time] remainder
        if trimmedLeading.first == "[" {
            let afterOpen = trimmedLeading.dropFirst()
            guard let closeIdx = afterOpen.firstIndex(of: "]") else { return nil }
            let timestampSegment = String(afterOpen[..<closeIdx]).trimmingCharacters(in: .whitespaces)
            let afterClose = afterOpen[afterOpen.index(after: closeIdx)...]
            guard afterClose.first == " " else { return nil }
            let remainder = String(afterClose.dropFirst())
            return parseDateTimePrefix(timestampSegment, remainder: remainder)
        }

        // Android dash-separated format: date, time - remainder
        for delimiter in [" - ", " – ", " — "] {
            if let range = trimmedLeading.range(of: delimiter) {
                let timestampSegment = String(trimmedLeading[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                // Quick length guard so regular text containing " - " doesn't trigger expensive parsing.
                guard timestampSegment.count >= 10 && timestampSegment.count <= 32 else { continue }
                let remainder = String(trimmedLeading[range.upperBound...])
                if let match = parseDateTimePrefix(timestampSegment, remainder: remainder) {
                    return match
                }
            }
        }
        return nil
    }

    private func parseDateTimePrefix(_ segment: String, remainder: String) -> RawHeaderMatch? {
        // Split date and time by ", " or "," or first whitespace.
        let datePart: String
        let timePart: String
        if let commaIdx = segment.firstIndex(of: ",") {
            datePart = String(segment[..<commaIdx]).trimmingCharacters(in: .whitespaces)
            timePart = String(segment[segment.index(after: commaIdx)...]).trimmingCharacters(in: .whitespaces)
        } else if let spaceIdx = segment.firstIndex(of: " ") {
            datePart = String(segment[..<spaceIdx]).trimmingCharacters(in: .whitespaces)
            timePart = String(segment[segment.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespaces)
        } else {
            return nil
        }

        guard let (d1, d2, d3, sep, isFourDigitYear) = parseDateComponents(datePart),
              let (hour, minute, second, meridiem) = parseTimeComponents(timePart) else {
            return nil
        }

        return RawHeaderMatch(
            dateParts: (d1, d2, d3),
            separator: sep,
            isFourDigitYear: isFourDigitYear,
            hour: hour,
            minute: minute,
            second: second,
            meridiem: meridiem,
            remainder: remainder
        )
    }

    private func parseDateComponents(_ raw: String) -> (Int, Int, Int, Character, Bool)? {
        let separator: Character
        if raw.contains("/") {
            separator = "/"
        } else if raw.contains(".") {
            separator = "."
        } else if raw.contains("-") {
            separator = "-"
        } else {
            return nil
        }

        let parts = raw.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 3,
              let p0 = Int(parts[0]),
              let p1 = Int(parts[1]),
              let p2 = Int(parts[2]) else {
            return nil
        }

        let isFourDigitYear = parts[2].count == 4 || parts[0].count == 4
        return (p0, p1, p2, separator, isFourDigitYear)
    }

    private func parseTimeComponents(_ raw: String) -> (Int, Int, Int, Meridiem?)? {
        var working = raw.trimmingCharacters(in: .whitespaces)
        let lower = working.lowercased()
        var meridiem: Meridiem?

        let amSuffixes = [" am", "am", " a.m.", "a.m."]
        let pmSuffixes = [" pm", "pm", " p.m.", "p.m."]

        if let match = amSuffixes.first(where: { lower.hasSuffix($0) }) {
            meridiem = .am
            working = String(working.dropLast(match.count)).trimmingCharacters(in: .whitespaces)
        } else if let match = pmSuffixes.first(where: { lower.hasSuffix($0) }) {
            meridiem = .pm
            working = String(working.dropLast(match.count)).trimmingCharacters(in: .whitespaces)
        }

        let parts = working.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]) else {
            return nil
        }
        let second: Int
        if parts.count == 3 {
            guard let s = Int(parts[2]) else { return nil }
            second = s
        } else {
            second = 0
        }

        guard hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59 && second >= 0 && second <= 59 else {
            return nil
        }
        if meridiem != nil && (hour < 1 || hour > 12) {
            return nil
        }

        return (hour, minute, second, meridiem)
    }

    private func buildDate(
        from header: RawHeaderMatch,
        slashOrder: SlashDateOrder,
        calendar: Calendar
    ) -> Date? {
        let year: Int
        let month: Int
        let day: Int

        if header.separator == "-" && header.dateParts.0 >= 1000 {
            year = header.dateParts.0
            month = header.dateParts.1
            day = header.dateParts.2
        } else if header.separator == "." {
            day = header.dateParts.0
            month = header.dateParts.1
            year = normalizeYear(header.dateParts.2)
        } else {
            // Slash or hyphen with day/month first
            year = normalizeYear(header.dateParts.2)
            if header.dateParts.0 > 12 {
                day = header.dateParts.0
                month = header.dateParts.1
            } else if header.dateParts.1 > 12 {
                month = header.dateParts.0
                day = header.dateParts.1
            } else if slashOrder == .dmy {
                day = header.dateParts.0
                month = header.dateParts.1
            } else {
                month = header.dateParts.0
                day = header.dateParts.1
            }
        }

        guard month >= 1 && month <= 12 && day >= 1 && day <= 31 else { return nil }

        var hour24 = header.hour
        if let meridiem = header.meridiem {
            switch meridiem {
            case .am:
                hour24 = (header.hour == 12) ? 0 : header.hour
            case .pm:
                hour24 = (header.hour == 12) ? 12 : header.hour + 12
            }
        }

        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour24
        comps.minute = header.minute
        comps.second = header.second
        return calendar.date(from: comps)
    }

    private func normalizeYear(_ rawYear: Int) -> Int {
        rawYear < 100 ? (2000 + rawYear) : rawYear
    }

    private func splitSenderAndBody(_ remainder: String) -> (String, String)? {
        guard let separatorRange = remainder.range(of: ": ") else {
            return nil
        }
        let sender = String(remainder[..<separatorRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let body = String(remainder[separatorRange.upperBound...])
        guard !sender.isEmpty else { return nil }
        if sender.lowercased().hasPrefix("http://") || sender.lowercased().hasPrefix("https://") {
            return nil
        }
        return (sender, body)
    }

    private func extractChatTitle(fromRelativePath relativePath: String) -> String? {
        let filename = (relativePath as NSString).lastPathComponent
        let stem = (filename as NSString).deletingPathExtension
        let lowerStem = stem.lowercased()

        let prefixes = ["whatsapp chat with ", "whatsapp chat - "]
        for prefix in prefixes where lowerStem.hasPrefix(prefix) {
            let name = String(stem.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                return name
            }
        }

        if lowerStem == "_chat" {
            let parent = ((relativePath as NSString).deletingLastPathComponent as NSString).lastPathComponent
            let lowerParent = parent.lowercased()
            for prefix in prefixes where lowerParent.hasPrefix(prefix) {
                let name = String(parent.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    return name
                }
            }
            if !parent.isEmpty && parent != "." && parent != "/" {
                return parent
            }
        }

        return nil
    }
}
