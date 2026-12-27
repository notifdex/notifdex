import Foundation

/// Official export parser for LinkedIn data portability archives (`messages.csv`).
public struct LinkedInExportParser: OfficialExportParser, Sendable {
    public let sourceKind: OfficialExportSourceKind = .linkedin

    public init() {}

    public func canParse(files: [OfficialExportFileEntry]) -> Bool {
        !matchingCSVEntries(in: files).isEmpty
    }

    public func parse(
        files: [OfficialExportFileEntry],
        ownerHandleHint: String?
    ) throws -> OfficialExportBatch {
        let matchedEntries = matchingCSVEntries(in: files)
        guard !matchedEntries.isEmpty else {
            throw OfficialExportImportError.unsupportedFormat
        }

        let (accountID, accountHandle) = ExportParserUtilities.resolveAccountIdentity(
            sourceKind: .linkedin,
            ownerHandleHint: ownerHandleHint
        )

        var conversationsByThread: [String: ConversationAccumulator] = [:]
        var messages: [ArchiveMessage] = []
        var occurrenceCounts: [String: Int] = [:]
        var sawDataRows = false

        for (entry, headerIndex, headerMap, rows) in matchedEntries {
            _ = entry
            guard let convCol = headerMap["conversation id"],
                  let fromCol = headerMap["from"],
                  let dateCol = headerMap["date"],
                  let contentCol = headerMap["content"] else {
                continue
            }
            let toCol = headerMap["to"]
            let subjectCol = headerMap["subject"]
            let titleCol = headerMap["conversation title"]

            for rowIndex in (headerIndex + 1)..<rows.count {
                let row = rows[rowIndex]
                guard !row.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    continue
                }
                sawDataRows = true

                let rawConvID = cell(row, at: convCol).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawFrom = cell(row, at: fromCol).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawTo = toCol.map { cell(row, at: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                let rawDate = cell(row, at: dateCol).trimmingCharacters(in: .whitespacesAndNewlines)
                let rawSubject = subjectCol.map { cell(row, at: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                let rawTitle = titleCol.map { cell(row, at: $0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                let rawContent = cell(row, at: contentCol)

                guard !rawConvID.isEmpty,
                      let sentAt = ExportParserUtilities.parseStandardTimestamp(rawDate) else {
                    continue
                }

                let bodyPlain = rawContent.isEmpty ? rawSubject : rawContent
                guard !bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }

                let senderDisplay = rawFrom.isEmpty ? "Unknown" : rawFrom
                let senderHandle = ArchiveHandleNormalizer.normalize(provider: "linkedin", handle: senderDisplay)
                let isOutbound = ExportParserUtilities.matchesOwnerHint(
                    sender: senderDisplay,
                    ownerHandleHint: ownerHandleHint,
                    provider: "linkedin"
                )
                let direction: ArchiveMessageDirection = isOutbound ? .outbound : .inbound

                let conversationID = ExportParserUtilities.makeConversationID(
                    sourceKind: .linkedin,
                    accountID: accountID,
                    providerThreadID: rawConvID
                )

                let baseKey = "linkedin|\(rawConvID)|\(Int64(sentAt.timeIntervalSince1970))|\(senderHandle)|\(bodyPlain)"
                let occurrence = occurrenceCounts[baseKey, default: 0]
                occurrenceCounts[baseKey] = occurrence + 1

                let providerMessageID = "li::\(ExportParserUtilities.sha256Prefix("\(baseKey)|\(occurrence)", length: 32))"
                let messageID = ExportParserUtilities.makeMessageID(
                    sourceKind: .linkedin,
                    conversationID: conversationID,
                    providerMessageID: providerMessageID
                )

                messages.append(
                    ArchiveMessage(
                        messageID: messageID,
                        conversationID: conversationID,
                        providerMessageID: providerMessageID,
                        sourceTier: .userExport,
                        direction: direction,
                        senderHandle: senderHandle,
                        bodyPlain: bodyPlain,
                        bodyHTMLRef: nil,
                        sentAt: sentAt,
                        sendState: .synced
                    )
                )

                var acc = conversationsByThread[rawConvID] ?? ConversationAccumulator(
                    conversationID: conversationID,
                    providerThreadID: rawConvID,
                    subject: "",
                    lastMessageAt: sentAt,
                    participants: [:]
                )
                if sentAt > acc.lastMessageAt {
                    acc.lastMessageAt = sentAt
                }
                if acc.subject.isEmpty {
                    if !rawTitle.isEmpty {
                        acc.subject = rawTitle
                    } else if !rawSubject.isEmpty {
                        acc.subject = rawSubject
                    }
                }
                acc.participants[senderHandle] = senderDisplay

                if !rawTo.isEmpty {
                    let recipients = rawTo
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    for recipient in recipients {
                        let normalizedRecipient = ArchiveHandleNormalizer.normalize(provider: "linkedin", handle: recipient)
                        if acc.participants[normalizedRecipient] == nil {
                            acc.participants[normalizedRecipient] = recipient
                        }
                    }
                }
                conversationsByThread[rawConvID] = acc
            }
        }

        if messages.isEmpty {
            throw sawDataRows ? OfficialExportImportError.malformedContent : OfficialExportImportError.emptyExport
        }

        var conversations: [ArchiveConversation] = []
        var participants: [ArchiveParticipant] = []
        conversations.reserveCapacity(conversationsByThread.count)

        for key in conversationsByThread.keys.sorted() {
            guard let acc = conversationsByThread[key] else { continue }
            let sortedParticipants = acc.participants.keys.sorted().map { handle in
                ArchiveParticipant(
                    conversationID: acc.conversationID,
                    normalizedHandle: handle,
                    displayName: acc.participants[handle] ?? ""
                )
            }
            participants.append(contentsOf: sortedParticipants)

            let subject: String
            if !acc.subject.isEmpty {
                subject = acc.subject
            } else {
                let nonOwnerNames = sortedParticipants
                    .filter { $0.normalizedHandle != accountHandle }
                    .map(\.displayName)
                    .filter { !$0.isEmpty }
                if !nonOwnerNames.isEmpty {
                    subject = nonOwnerNames.joined(separator: ", ")
                } else {
                    subject = sortedParticipants.map(\.displayName).filter { !$0.isEmpty }.joined(separator: ", ")
                }
            }

            conversations.append(
                ArchiveConversation(
                    conversationID: acc.conversationID,
                    accountID: accountID,
                    appID: OfficialExportSourceKind.linkedin.appID,
                    providerThreadID: acc.providerThreadID,
                    subject: subject.isEmpty ? "LinkedIn Conversation" : subject,
                    lastMessageAt: acc.lastMessageAt,
                    isGroup: sortedParticipants.count > 2
                )
            )
        }

        return OfficialExportBatch(
            sourceKind: .linkedin,
            accountID: accountID,
            accountHandle: accountHandle,
            conversations: conversations,
            messages: messages,
            participants: participants
        )
    }

    // MARK: - Private Helpers

    private struct ConversationAccumulator {
        let conversationID: String
        let providerThreadID: String
        var subject: String
        var lastMessageAt: Date
        var participants: [String: String]
    }

    private func matchingCSVEntries(
        in files: [OfficialExportFileEntry]
    ) -> [(entry: OfficialExportFileEntry, headerIndex: Int, headerMap: [String: Int], rows: [[String]])] {
        let sortedFiles = files.sorted { $0.relativePath < $1.relativePath }
        var matched: [(OfficialExportFileEntry, Int, [String: Int], [[String]])] = []

        for entry in sortedFiles {
            guard entry.relativePath.lowercased().hasSuffix(".csv"),
                  let text = ExportParserUtilities.decodeText(entry.data) else {
                continue
            }
            let rows = ExportParserUtilities.parseRFC4180CSV(text)
            guard !rows.isEmpty else { continue }

            let scanLimit = min(rows.count, 5)
            for idx in 0..<scanLimit {
                var map: [String: Int] = [:]
                for (colIdx, rawName) in rows[idx].enumerated() {
                    let normalized = rawName
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    if !normalized.isEmpty && map[normalized] == nil {
                        map[normalized] = colIdx
                    }
                }
                if map["conversation id"] != nil
                    && map["from"] != nil
                    && map["date"] != nil
                    && map["content"] != nil {
                    matched.append((entry, idx, map, rows))
                    break
                }
            }
        }
        return matched
    }

    private func cell(_ row: [String], at index: Int) -> String {
        guard index >= 0 && index < row.count else { return "" }
        return row[index]
    }
}
