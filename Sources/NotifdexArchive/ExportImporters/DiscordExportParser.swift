import Foundation

/// Official export parser for Discord GDPR data packages (`messages/index.json` + per-channel `messages.csv` / `messages.json`).
public struct DiscordExportParser: OfficialExportParser, Sendable {
    public let sourceKind: OfficialExportSourceKind = .discord

    public init() {}

    public func canParse(files: [OfficialExportFileEntry]) -> Bool {
        let hasIndex = findIndexJSON(in: files) != nil
        let hasMessageFiles = !findDiscordMessageEntries(in: files).isEmpty
        return hasMessageFiles || (hasIndex && files.contains { entry in
            let name = (entry.relativePath as NSString).lastPathComponent.lowercased()
            return name == "messages.csv" || name == "messages.json"
        })
    }

    public func parse(
        files: [OfficialExportFileEntry],
        ownerHandleHint: String?
    ) throws -> OfficialExportBatch {
        let channelNamesByID = parseIndexJSON(in: files)
        let channelMetaByID = parseChannelMetadata(in: files)
        let messageEntries = findDiscordMessageEntries(in: files)

        guard !messageEntries.isEmpty else {
            throw channelNamesByID.isEmpty ? OfficialExportImportError.unsupportedFormat : OfficialExportImportError.emptyExport
        }

        let (accountID, accountHandle) = ExportParserUtilities.resolveAccountIdentity(
            sourceKind: .discord,
            ownerHandleHint: ownerHandleHint
        )
        let ownerDisplayName: String = {
            let trimmed = ownerHandleHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "Self" : trimmed
        }()

        var conversationsByChannel: [String: ChannelAccumulator] = [:]
        var messages: [ArchiveMessage] = []
        var seenMessageKeys = Set<String>()
        var sawAnyRow = false

        for entry in messageEntries {
            let channelID = resolveChannelID(for: entry, metadataByID: channelMetaByID, indexByID: channelNamesByID)
            let parsedRows: [DiscordRawMessage]
            if entry.relativePath.lowercased().hasSuffix(".csv") {
                parsedRows = parseCSVChannel(entry.data)
            } else {
                parsedRows = parseJSONChannel(entry.data)
            }

            if !parsedRows.isEmpty {
                sawAnyRow = true
            }

            let conversationID = ExportParserUtilities.makeConversationID(
                sourceKind: .discord,
                accountID: accountID,
                providerThreadID: channelID
            )

            for raw in parsedRows {
                guard !raw.id.isEmpty,
                      let sentAt = ExportParserUtilities.parseStandardTimestamp(raw.timestamp) else {
                    continue
                }

                let bodyPlain: String
                let trimmedContents = raw.contents.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedAttachments = raw.attachments.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedContents.isEmpty && !trimmedAttachments.isEmpty {
                    bodyPlain = "\(raw.contents)\n\(trimmedAttachments)"
                } else if !trimmedContents.isEmpty {
                    bodyPlain = raw.contents
                } else if !trimmedAttachments.isEmpty {
                    bodyPlain = trimmedAttachments
                } else {
                    continue
                }

                let dedupKey = "\(conversationID)|\(raw.id)"
                guard seenMessageKeys.insert(dedupKey).inserted else { continue }

                let messageID = ExportParserUtilities.makeMessageID(
                    sourceKind: .discord,
                    conversationID: conversationID,
                    providerMessageID: raw.id
                )

                // Discord GDPR package exports the user's own sent messages.
                messages.append(
                    ArchiveMessage(
                        messageID: messageID,
                        conversationID: conversationID,
                        providerMessageID: raw.id,
                        sourceTier: .userExport,
                        direction: .outbound,
                        senderHandle: accountHandle,
                        bodyPlain: bodyPlain,
                        bodyHTMLRef: nil,
                        sentAt: sentAt,
                        sendState: .synced
                    )
                )

                var acc = conversationsByChannel[channelID] ?? ChannelAccumulator(
                    conversationID: conversationID,
                    channelID: channelID,
                    lastMessageAt: sentAt
                )
                if sentAt > acc.lastMessageAt {
                    acc.lastMessageAt = sentAt
                }
                conversationsByChannel[channelID] = acc
            }
        }

        if messages.isEmpty {
            throw sawAnyRow ? OfficialExportImportError.malformedContent : OfficialExportImportError.emptyExport
        }

        var conversations: [ArchiveConversation] = []
        var participants: [ArchiveParticipant] = []

        for channelID in conversationsByChannel.keys.sorted() {
            guard let acc = conversationsByChannel[channelID] else { continue }

            let indexName = channelNamesByID[channelID] ?? channelNamesByID["c\(channelID)"]
            let meta = channelMetaByID[channelID]
            let subject: String
            if let indexName, !indexName.isEmpty {
                subject = indexName
            } else if let metaName = meta?.name, !metaName.isEmpty {
                subject = metaName
            } else {
                subject = "Discord Channel \(channelID)"
            }

            let isDMByName = subject.lowercased().hasPrefix("direct message with ")
            let isGroup: Bool
            if let channelType = meta?.type {
                isGroup = (channelType != 1)
            } else {
                isGroup = !isDMByName
            }

            var convParticipants: [String: String] = [accountHandle: ownerDisplayName]
            if isDMByName {
                let peerName = String(subject.dropFirst("Direct Message with ".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !peerName.isEmpty {
                    let peerHandle = ArchiveHandleNormalizer.normalize(provider: "discord", handle: peerName)
                    convParticipants[peerHandle] = peerName
                }
            }

            for handle in convParticipants.keys.sorted() {
                participants.append(
                    ArchiveParticipant(
                        conversationID: acc.conversationID,
                        normalizedHandle: handle,
                        displayName: convParticipants[handle] ?? ""
                    )
                )
            }

            conversations.append(
                ArchiveConversation(
                    conversationID: acc.conversationID,
                    accountID: accountID,
                    appID: OfficialExportSourceKind.discord.appID,
                    providerThreadID: channelID,
                    subject: subject,
                    lastMessageAt: acc.lastMessageAt,
                    isGroup: isGroup
                )
            )
        }

        return OfficialExportBatch(
            sourceKind: .discord,
            accountID: accountID,
            accountHandle: accountHandle,
            conversations: conversations,
            messages: messages,
            participants: participants
        )
    }

    // MARK: - Private Models & Helpers

    private struct ChannelAccumulator {
        let conversationID: String
        let channelID: String
        var lastMessageAt: Date
    }

    private struct DiscordChannelMetadata {
        let id: String
        let name: String?
        let type: Int?
    }

    private struct DiscordRawMessage {
        let id: String
        let timestamp: String
        let contents: String
        let attachments: String
    }

    private func findIndexJSON(in files: [OfficialExportFileEntry]) -> OfficialExportFileEntry? {
        let sorted = files.sorted { $0.relativePath < $1.relativePath }
        return sorted.first { entry in
            let lower = entry.relativePath.lowercased()
            let last = (lower as NSString).lastPathComponent
            guard last == "index.json" else { return false }
            guard let dict = try? JSONSerialization.jsonObject(with: entry.data) as? [String: Any] else {
                return false
            }
            return dict.values.allSatisfy { $0 is String || $0 is NSNull }
        }
    }

    private func parseIndexJSON(in files: [OfficialExportFileEntry]) -> [String: String] {
        guard let entry = findIndexJSON(in: files),
              let dict = try? JSONSerialization.jsonObject(with: entry.data) as? [String: Any] else {
            return [:]
        }
        var map: [String: String] = [:]
        for (key, value) in dict {
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            if let str = value as? String {
                let trimmedVal = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedVal.isEmpty {
                    map[trimmedKey] = trimmedVal
                }
            }
        }
        return map
    }

    private func parseChannelMetadata(in files: [OfficialExportFileEntry]) -> [String: DiscordChannelMetadata] {
        var result: [String: DiscordChannelMetadata] = [:]
        for entry in files {
            let last = (entry.relativePath as NSString).lastPathComponent.lowercased()
            guard last == "channel.json",
                  let dict = try? JSONSerialization.jsonObject(with: entry.data) as? [String: Any] else {
                continue
            }
            let id: String?
            if let strID = dict["id"] as? String {
                id = strID
            } else if let numID = dict["id"] as? NSNumber {
                id = numID.stringValue
            } else {
                id = nil
            }
            guard let id, !id.isEmpty else { continue }
            let name = dict["name"] as? String
            let type = dict["type"] as? Int
            result[id] = DiscordChannelMetadata(id: id, name: name, type: type)
        }
        return result
    }

    private func findDiscordMessageEntries(in files: [OfficialExportFileEntry]) -> [OfficialExportFileEntry] {
        files
            .sorted { $0.relativePath < $1.relativePath }
            .filter { entry in
                let lower = entry.relativePath.lowercased()
                if lower.hasSuffix(".csv") {
                    return isDiscordMessagesCSV(entry.data)
                }
                if lower.hasSuffix(".json") {
                    let last = (lower as NSString).lastPathComponent
                    if last == "index.json" || last == "channel.json" {
                        return false
                    }
                    return isDiscordMessagesJSON(entry.data)
                }
                return false
            }
    }

    private func isDiscordMessagesCSV(_ data: Data) -> Bool {
        guard let text = ExportParserUtilities.decodeText(data) else { return false }
        let rows = ExportParserUtilities.parseRFC4180CSV(text)
        guard let header = rows.first else { return false }
        let names = Set(header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return names.contains("id") && names.contains("timestamp") && names.contains("contents")
    }

    private func isDiscordMessagesJSON(_ data: Data) -> Bool {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return false
        }
        guard let first = array.first else { return false }
        let keys = Set(first.keys.map { $0.lowercased() })
        return keys.contains("id") && keys.contains("timestamp") && keys.contains("contents")
    }

    private func resolveChannelID(
        for entry: OfficialExportFileEntry,
        metadataByID: [String: DiscordChannelMetadata],
        indexByID: [String: String]
    ) -> String {
        let parentDir = (entry.relativePath as NSString).deletingLastPathComponent
        let parentName = (parentDir as NSString).lastPathComponent
        if !parentName.isEmpty && parentName != "." && parentName != "/" {
            if indexByID[parentName] != nil || metadataByID[parentName] != nil {
                return parentName
            }
            if parentName.hasPrefix("c") || parentName.hasPrefix("C") {
                let stripped = String(parentName.dropFirst())
                if !stripped.isEmpty && stripped.allSatisfy(\.isNumber) {
                    return stripped
                }
            }
            return parentName
        }

        let stem = ((entry.relativePath as NSString).lastPathComponent as NSString).deletingPathExtension
        return stem.isEmpty ? "discord-channel" : stem
    }

    private func parseCSVChannel(_ data: Data) -> [DiscordRawMessage] {
        guard let text = ExportParserUtilities.decodeText(data) else { return [] }
        let rows = ExportParserUtilities.parseRFC4180CSV(text)
        guard rows.count >= 2 else { return [] }

        var headerMap: [String: Int] = [:]
        for (idx, col) in rows[0].enumerated() {
            headerMap[col.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = idx
        }
        guard let idCol = headerMap["id"],
              let tsCol = headerMap["timestamp"],
              let contentsCol = headerMap["contents"] else {
            return []
        }
        let attachmentsCol = headerMap["attachments"]

        var results: [DiscordRawMessage] = []
        results.reserveCapacity(rows.count - 1)
        for idx in 1..<rows.count {
            let row = rows[idx]
            let id = cell(row, at: idCol).trimmingCharacters(in: .whitespacesAndNewlines)
            let ts = cell(row, at: tsCol).trimmingCharacters(in: .whitespacesAndNewlines)
            let contents = cell(row, at: contentsCol)
            let attachments = attachmentsCol.map { cell(row, at: $0) } ?? ""
            guard !id.isEmpty else { continue }
            results.append(DiscordRawMessage(id: id, timestamp: ts, contents: contents, attachments: attachments))
        }
        return results
    }

    private func parseJSONChannel(_ data: Data) -> [DiscordRawMessage] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var results: [DiscordRawMessage] = []
        results.reserveCapacity(array.count)
        for item in array {
            var lowered: [String: Any] = [:]
            for (k, v) in item {
                lowered[k.lowercased()] = v
            }
            let id: String
            if let strID = lowered["id"] as? String {
                id = strID.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let intID = lowered["id"] as? Int64 {
                id = String(intID)
            } else if let uintID = lowered["id"] as? UInt64 {
                id = String(uintID)
            } else if let numID = lowered["id"] as? NSNumber {
                id = numID.stringValue
            } else {
                continue
            }

            guard !id.isEmpty,
                  let timestamp = lowered["timestamp"] as? String else {
                continue
            }
            let contents = (lowered["contents"] as? String) ?? ""
            let attachments = (lowered["attachments"] as? String) ?? ""
            results.append(DiscordRawMessage(id: id, timestamp: timestamp, contents: contents, attachments: attachments))
        }
        return results
    }

    private func cell(_ row: [String], at index: Int) -> String {
        guard index >= 0 && index < row.count else { return "" }
        return row[index]
    }
}
