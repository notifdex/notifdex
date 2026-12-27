import Foundation
import CryptoKit
import CSQLite

/// Orchestrates safe extraction, format detection, parsing, and idempotent persistence
/// of official user data-portability exports (LinkedIn, Instagram, WhatsApp, Discord).
public struct ArchiveExportImporter: Sendable {
    public let zipReader: SafeZIPArchiveReader
    public let parsers: [any OfficialExportParser]

    public init(
        zipReader: SafeZIPArchiveReader = SafeZIPArchiveReader(),
        parsers: [any OfficialExportParser] = [
            LinkedInExportParser(),
            InstagramExportParser(),
            WhatsAppExportParser(),
            DiscordExportParser()
        ]
    ) {
        self.zipReader = zipReader
        self.parsers = parsers
    }

    /// Reads an official export archive (`.zip`) or standalone export file (`.csv`, `.json`, `.txt`)
    /// from disk and imports it idempotently into `store`.
    @discardableResult
    public func importFile(
        at url: URL,
        into store: ArchiveStore,
        sourceKindHint: OfficialExportSourceKind? = nil,
        ownerHandleHint: String? = nil
    ) throws -> OfficialExportImportSummary {
        let ext = url.pathExtension.lowercased()
        let entries: [OfficialExportFileEntry]

        if ext == "zip" {
            entries = try zipReader.readEntries(from: url)
        } else if ext == "csv" || ext == "json" || ext == "txt" {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let fileSize = values.fileSize {
                if fileSize > zipReader.maxEntryUncompressedBytes {
                    throw OfficialExportImportError.entryTooLarge
                }
                if fileSize > zipReader.maxTotalUncompressedBytes {
                    throw OfficialExportImportError.archiveTooLarge
                }
            }

            let data: Data
            do {
                data = try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                throw OfficialExportImportError.fileReadFailed
            }

            if data.count > zipReader.maxEntryUncompressedBytes {
                throw OfficialExportImportError.entryTooLarge
            }
            if data.count > zipReader.maxTotalUncompressedBytes {
                throw OfficialExportImportError.archiveTooLarge
            }

            let validatedName = try SafeZIPArchiveReader.validateRelativePath(url.lastPathComponent)
            entries = [OfficialExportFileEntry(relativePath: validatedName, data: data)]
        } else {
            throw OfficialExportImportError.unsupportedFormat
        }

        return try importEntries(
            entries,
            into: store,
            sourceKindHint: sourceKindHint,
            ownerHandleHint: ownerHandleHint
        )
    }

    /// Parses and imports validated in-memory export file entries idempotently into `store`.
    /// Never mutates or deletes `observation_archive_links`.
    @discardableResult
    public func importEntries(
        _ entries: [OfficialExportFileEntry],
        into store: ArchiveStore,
        sourceKindHint: OfficialExportSourceKind? = nil,
        ownerHandleHint: String? = nil
    ) throws -> OfficialExportImportSummary {
        guard !entries.isEmpty else {
            throw OfficialExportImportError.emptyExport
        }

        var validatedEntries: [OfficialExportFileEntry] = []
        validatedEntries.reserveCapacity(entries.count)
        for entry in entries {
            let safePath = try SafeZIPArchiveReader.validateRelativePath(entry.relativePath)
            validatedEntries.append(OfficialExportFileEntry(relativePath: safePath, data: entry.data))
        }

        let selectedParser: any OfficialExportParser
        if let sourceKindHint {
            guard let matched = parsers.first(where: { $0.sourceKind == sourceKindHint }) else {
                throw OfficialExportImportError.unsupportedFormat
            }
            guard matched.canParse(files: validatedEntries) else {
                throw OfficialExportImportError.unsupportedFormat
            }
            selectedParser = matched
        } else {
            guard let detected = parsers.first(where: { $0.canParse(files: validatedEntries) }) else {
                throw OfficialExportImportError.unsupportedFormat
            }
            selectedParser = detected
        }

        let batch = try selectedParser.parse(files: validatedEntries, ownerHandleHint: ownerHandleHint)
        guard !batch.messages.isEmpty else {
            throw OfficialExportImportError.emptyExport
        }

        let account = ConnectorAccount(
            accountID: batch.accountID,
            providerID: batch.sourceKind.providerID,
            accountHandle: batch.accountHandle,
            enabledCapabilities: [.historyRead],
            lastSyncAt: Date(),
            lastErrorCode: nil
        )
        try store.upsertAccount(account)

        let conversationIDs = Array(Set(batch.conversations.map(\.conversationID)))
        let existingConversationIDs = try Self.loadExistingConversationIDs(
            in: store,
            conversationIDs: conversationIDs
        )
        var knownProviderMessageIDsByConv = try Self.loadExistingProviderMessageIDs(
            in: store,
            conversationIDs: conversationIDs
        )

        var newMessages: [ArchiveMessage] = []
        newMessages.reserveCapacity(batch.messages.count)
        var duplicatesSkipped = 0
        var conversationsWithNewMessages = Set<String>()

        for message in batch.messages {
            let enforcedMessage = ArchiveMessage(
                messageID: message.messageID,
                conversationID: message.conversationID,
                providerMessageID: message.providerMessageID,
                sourceTier: .userExport,
                direction: message.direction,
                senderHandle: message.senderHandle,
                bodyPlain: message.bodyPlain,
                bodyHTMLRef: message.bodyHTMLRef,
                sentAt: message.sentAt,
                sendState: .synced
            )
            var existingIDs = knownProviderMessageIDsByConv[enforcedMessage.conversationID] ?? []
            if existingIDs.contains(enforcedMessage.providerMessageID) {
                duplicatesSkipped += 1
            } else {
                existingIDs.insert(enforcedMessage.providerMessageID)
                knownProviderMessageIDsByConv[enforcedMessage.conversationID] = existingIDs
                newMessages.append(enforcedMessage)
                conversationsWithNewMessages.insert(enforcedMessage.conversationID)
            }
        }

        try store.applySyncBatch(
            accountID: account.accountID,
            conversations: batch.conversations,
            messages: newMessages,
            participants: batch.participants,
            cursor: nil,
            syncedAt: Date()
        )

        let conversationsImported = batch.conversations.reduce(into: 0) { count, conv in
            if !existingConversationIDs.contains(conv.conversationID)
                || conversationsWithNewMessages.contains(conv.conversationID) {
                count += 1
            }
        }

        return OfficialExportImportSummary(
            sourceKind: batch.sourceKind,
            conversationsImported: conversationsImported,
            messagesImported: newMessages.count,
            duplicatesSkipped: duplicatesSkipped
        )
    }

    // MARK: - Pre-Upsert Deduplication Queries

    private static func loadExistingConversationIDs(
        in store: ArchiveStore,
        conversationIDs: [String]
    ) throws -> Set<String> {
        let unique = Array(Set(conversationIDs)).sorted()
        guard !unique.isEmpty else { return [] }

        return try store.database.read { db in
            let sql = "SELECT 1 FROM archive_conversations WHERE conversation_id = ? LIMIT 1"
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "export_check_existing_conversation")
            defer { sqlite3_finalize(stmt) }

            var existing = Set<String>()
            for convID in unique {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                ArchiveDatabase.bindText(stmt, index: 1, value: convID)
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    existing.insert(convID)
                } else if rc != SQLITE_DONE {
                    throw ArchiveDatabaseError.stepFailed(
                        operation: "export_check_existing_conversation",
                        sqliteCode: sqlite3_errcode(db),
                        extendedCode: sqlite3_extended_errcode(db)
                    )
                }
            }
            return existing
        }
    }

    private static func loadExistingProviderMessageIDs(
        in store: ArchiveStore,
        conversationIDs: [String]
    ) throws -> [String: Set<String>] {
        let unique = Array(Set(conversationIDs)).sorted()
        guard !unique.isEmpty else { return [:] }

        return try store.database.read { db in
            let sql = "SELECT provider_message_id FROM archive_messages WHERE conversation_id = ?"
            let stmt = try ArchiveDatabase.prepare(db, sql: sql, operation: "export_load_existing_provider_msg_ids")
            defer { sqlite3_finalize(stmt) }

            var result: [String: Set<String>] = [:]
            for convID in unique {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                ArchiveDatabase.bindText(stmt, index: 1, value: convID)

                var ids = Set<String>()
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        ids.insert(ArchiveDatabase.columnText(stmt, index: 0))
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw ArchiveDatabaseError.stepFailed(
                            operation: "export_load_existing_provider_msg_ids",
                            sqliteCode: sqlite3_errcode(db),
                            extendedCode: sqlite3_extended_errcode(db)
                        )
                    }
                }
                if !ids.isEmpty {
                    result[convID] = ids
                }
            }
            return result
        }
    }
}

// MARK: - Internal Shared Export Parsing Utilities

internal enum ExportParserUtilities {
    private static let hexChars: [UInt8] = Array("0123456789abcdef".utf8)

    /// Deterministic lowercase SHA-256 hex digest using `CryptoKit`.
    static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        var out = [UInt8]()
        out.reserveCapacity(64)
        for byte in digest {
            out.append(hexChars[Int(byte >> 4)])
            out.append(hexChars[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func sha256Prefix(_ input: String, length: Int = 32) -> String {
        String(sha256Hex(input).prefix(max(1, min(length, 64))))
    }

    static func resolveAccountIdentity(
        sourceKind: OfficialExportSourceKind,
        ownerHandleHint: String?
    ) -> (accountID: String, accountHandle: String) {
        let providerKey = sourceKind.rawValue
        let trimmedHint = ownerHandleHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let handle: String
        if trimmedHint.isEmpty {
            handle = "\(providerKey):export"
        } else {
            handle = ArchiveHandleNormalizer.normalize(provider: providerKey, handle: trimmedHint)
        }
        let accountID = "export::\(sourceKind.providerID)::\(sha256Prefix(handle, length: 24))"
        return (accountID, handle)
    }

    static func makeConversationID(
        sourceKind: OfficialExportSourceKind,
        accountID: String,
        providerThreadID: String
    ) -> String {
        let hash = sha256Prefix("\(sourceKind.rawValue)|\(accountID)|\(providerThreadID)", length: 32)
        return "export::\(sourceKind.rawValue)::conv::\(hash)"
    }

    static func makeMessageID(
        sourceKind: OfficialExportSourceKind,
        conversationID: String,
        providerMessageID: String
    ) -> String {
        let hash = sha256Prefix("\(sourceKind.rawValue)|\(conversationID)|\(providerMessageID)", length: 32)
        return "export::\(sourceKind.rawValue)::msg::\(hash)"
    }

    /// Checks whether a candidate sender matches the optional `ownerHandleHint` case-insensitively,
    /// comparing both raw normalized values and provider-prefixed handles.
    static func matchesOwnerHint(
        sender: String,
        ownerHandleHint: String?,
        provider: String
    ) -> Bool {
        guard let rawHint = ownerHandleHint?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHint.isEmpty else {
            return false
        }
        let senderTrimmed = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !senderTrimmed.isEmpty else { return false }

        if senderTrimmed.caseInsensitiveCompare(rawHint) == .orderedSame {
            return true
        }
        let normalizedSender = ArchiveHandleNormalizer.normalize(provider: provider, handle: senderTrimmed)
        let normalizedHint = ArchiveHandleNormalizer.normalize(provider: provider, handle: rawHint)
        return normalizedSender == normalizedHint
    }

    /// Decodes UTF-8 (with fallback to ISO-Latin-1) and strips a leading UTF-8 BOM if present.
    static func decodeText(_ data: Data) -> String? {
        guard var text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        if text.unicodeScalars.first == "\u{FEFF}" {
            text.removeFirst()
        }
        return text
    }

    /// RFC-4180 compliant CSV parser iterating Unicode scalars to cleanly handle
    /// CRLF/LF/CR newlines, quoted fields containing commas, embedded newlines, and escaped `""` quotes.
    static func parseRFC4180CSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = String.UnicodeScalarView()

        let scalars = Array(text.unicodeScalars)
        var index = 0
        let count = scalars.count

        if index < count && scalars[index].value == 0xFEFF {
            index += 1
        }

        var inQuotes = false
        var fieldStarted = false

        while index < count {
            let scalar = scalars[index]
            if inQuotes {
                if scalar == "\"" {
                    if index + 1 < count && scalars[index + 1] == "\"" {
                        currentField.append("\"")
                        index += 2
                    } else {
                        inQuotes = false
                        index += 1
                    }
                } else if scalar == "\r" {
                    if index + 1 < count && scalars[index + 1] == "\n" {
                        currentField.append("\n")
                        index += 2
                    } else {
                        currentField.append("\n")
                        index += 1
                    }
                } else {
                    currentField.append(scalar)
                    index += 1
                }
            } else {
                if !fieldStarted && currentField.isEmpty && scalar == "\"" {
                    inQuotes = true
                    fieldStarted = true
                    index += 1
                } else if scalar == "," {
                    currentRow.append(String(currentField))
                    currentField.removeAll(keepingCapacity: true)
                    fieldStarted = false
                    index += 1
                } else if scalar == "\r" || scalar == "\n" {
                    if scalar == "\r" && index + 1 < count && scalars[index + 1] == "\n" {
                        index += 2
                    } else {
                        index += 1
                    }
                    if !currentRow.isEmpty || !currentField.isEmpty || fieldStarted {
                        currentRow.append(String(currentField))
                        rows.append(currentRow)
                        currentRow = []
                        currentField.removeAll(keepingCapacity: true)
                        fieldStarted = false
                    }
                } else {
                    currentField.append(scalar)
                    fieldStarted = true
                    index += 1
                }
            }
        }

        if !currentRow.isEmpty || !currentField.isEmpty || fieldStarted {
            currentRow.append(String(currentField))
            rows.append(currentRow)
        }

        return rows
    }

    /// Parses common UTC / ISO-8601 timestamps found in LinkedIn & Discord CSV/JSON exports.
    static func parseStandardTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let posixLocale = Locale(identifier: "en_US_POSIX")
        let utc = TimeZone(secondsFromGMT: 0)

        let formats = [
            "yyyy-MM-dd HH:mm:ss 'UTC'",
            "yyyy-MM-dd HH:mm:ss.SSS 'UTC'",
            "yyyy-MM-dd HH:mm:ss.SSSSSSXXXXX",
            "yyyy-MM-dd HH:mm:ss.SSSXXXXX",
            "yyyy-MM-dd HH:mm:ssXXXXX",
            "yyyy-MM-dd HH:mm:ss.SSSSSS",
            "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm 'UTC'",
            "yyyy-MM-dd HH:mm"
        ]

        let formatter = DateFormatter()
        formatter.locale = posixLocale
        formatter.timeZone = utc
        for format in formats {
            formatter.dateFormat = format
            if let parsed = formatter.date(from: trimmed) {
                return parsed
            }
        }

        let isoWithFractional = ISO8601DateFormatter()
        isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = isoWithFractional.date(from: trimmed) {
            return parsed
        }

        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        if let parsed = isoBasic.date(from: trimmed) {
            return parsed
        }

        return nil
    }
}
