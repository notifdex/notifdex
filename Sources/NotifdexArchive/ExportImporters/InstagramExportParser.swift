import Foundation

/// Official export parser for Instagram Download Your Information (DYI) `message_*.json` threads.
public struct InstagramExportParser: OfficialExportParser, Sendable {
    public let sourceKind: OfficialExportSourceKind = .instagram

    public init() {}

    /// Repairs Meta's Latin-1-encoded UTF-8 JSON mojibake (e.g., `"\u{00f0}\u{009f}\u{0098}\u{0080}"` -> `"😀"`,
    /// `"Caf\u{00c3}\u{00a9}"` -> `"Café"`), while preserving already-valid non-mojibake Unicode intact.
    public static func fixMetaMojibake(_ text: String) -> String {
        guard !text.isEmpty else { return text }

        var hasNonASCII = false
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.unicodeScalars.count)

        for scalar in text.unicodeScalars {
            // Valid non-Latin-1 Unicode (e.g., real emoji, CJK, typographic punctuation) cannot be
            // Meta's byte-per-codepoint Latin-1 mojibake, so leave the string intact.
            if scalar.value > 0xFF {
                return text
            }
            if scalar.value > 0x7F {
                hasNonASCII = true
            }
            bytes.append(UInt8(scalar.value))
        }

        guard hasNonASCII else {
            return text
        }

        guard let repaired = String(data: Data(bytes), encoding: .utf8) else {
            return text
        }
        return repaired
    }

    public func canParse(files: [OfficialExportFileEntry]) -> Bool {
        files.contains { isInstagramMessageJSON($0) }
    }

    public func parse(
        files: [OfficialExportFileEntry],
        ownerHandleHint: String?
    ) throws -> OfficialExportBatch {
        let sortedFiles = files.sorted { $0.relativePath < $1.relativePath }
        let matchedFiles = sortedFiles.filter { isInstagramMessageJSON($0) }
        guard !matchedFiles.isEmpty else {
            throw OfficialExportImportError.unsupportedFormat
        }

        let (accountID, accountHandle) = ExportParserUtilities.resolveAccountIdentity(
            sourceKind: .instagram,
            ownerHandleHint: ownerHandleHint
        )

        var threadsByKey: [String: ThreadAccumulator] = [:]
        var messages: [ArchiveMessage] = []
        var occurrenceCounts: [String: Int] = [:]
        var sawThreadJSON = false

        let decoder = JSONDecoder()

        for entry in matchedFiles {
            guard let payload = try? decoder.decode(InstagramThreadPayload.self, from: entry.data) else {
                throw OfficialExportImportError.malformedContent
            }
            sawThreadJSON = true

            let repairedTitle = payload.title.map(Self.fixMetaMojibake)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawThreadPath = payload.threadPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let threadKey: String
            if !rawThreadPath.isEmpty {
                threadKey = rawThreadPath
            } else {
                let parentFolder = (entry.relativePath as NSString).deletingLastPathComponent
                if !parentFolder.isEmpty {
                    threadKey = parentFolder
                } else if !repairedTitle.isEmpty {
                    threadKey = repairedTitle
                } else {
                    threadKey = entry.relativePath
                }
            }

            let conversationID = ExportParserUtilities.makeConversationID(
                sourceKind: .instagram,
                accountID: accountID,
                providerThreadID: threadKey
            )

            var acc = threadsByKey[threadKey] ?? ThreadAccumulator(
                conversationID: conversationID,
                providerThreadID: threadKey,
                title: repairedTitle,
                lastMessageAt: nil,
                participants: [:]
            )
            if acc.title.isEmpty && !repairedTitle.isEmpty {
                acc.title = repairedTitle
            }

            for participant in payload.participants {
                let fixedName = Self.fixMetaMojibake(participant.name)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !fixedName.isEmpty else { continue }
                let handle = ArchiveHandleNormalizer.normalize(provider: "instagram", handle: fixedName)
                acc.participants[handle] = fixedName
            }

            for rawMsg in payload.messages {
                guard let timestampMs = rawMsg.timestampMs else { continue }
                let rawBody = rawMsg.content ?? rawMsg.share?.shareText
                guard let rawBody else { continue }
                let bodyPlain = Self.fixMetaMojibake(rawBody)
                guard !bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }

                let fixedSender = Self.fixMetaMojibake(rawMsg.senderName ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let senderDisplay = fixedSender.isEmpty ? "Unknown" : fixedSender
                let senderHandle = ArchiveHandleNormalizer.normalize(provider: "instagram", handle: senderDisplay)

                let sentAt = Date(timeIntervalSince1970: Double(timestampMs) / 1000.0)
                let isOutbound = ExportParserUtilities.matchesOwnerHint(
                    sender: senderDisplay,
                    ownerHandleHint: ownerHandleHint,
                    provider: "instagram"
                )
                let direction: ArchiveMessageDirection = isOutbound ? .outbound : .inbound

                let baseKey = "instagram|\(threadKey)|\(timestampMs)|\(senderHandle)|\(bodyPlain)"
                let occurrence = occurrenceCounts[baseKey, default: 0]
                occurrenceCounts[baseKey] = occurrence + 1

                let providerMessageID = "ig::\(ExportParserUtilities.sha256Prefix("\(baseKey)|\(occurrence)", length: 32))"
                let messageID = ExportParserUtilities.makeMessageID(
                    sourceKind: .instagram,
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

                acc.participants[senderHandle] = senderDisplay
                if let currentMax = acc.lastMessageAt {
                    if sentAt > currentMax {
                        acc.lastMessageAt = sentAt
                    }
                } else {
                    acc.lastMessageAt = sentAt
                }
            }

            threadsByKey[threadKey] = acc
        }

        guard !messages.isEmpty else {
            throw sawThreadJSON ? OfficialExportImportError.emptyExport : OfficialExportImportError.unsupportedFormat
        }

        var conversations: [ArchiveConversation] = []
        var participants: [ArchiveParticipant] = []

        for key in threadsByKey.keys.sorted() {
            guard let acc = threadsByKey[key],
                  let lastMessageAt = acc.lastMessageAt else {
                continue
            }

            let sortedParticipants = acc.participants.keys.sorted().map { handle in
                ArchiveParticipant(
                    conversationID: acc.conversationID,
                    normalizedHandle: handle,
                    displayName: acc.participants[handle] ?? ""
                )
            }
            participants.append(contentsOf: sortedParticipants)

            let subject: String
            if !acc.title.isEmpty {
                subject = acc.title
            } else {
                let names = sortedParticipants.map(\.displayName).filter { !$0.isEmpty }
                subject = names.isEmpty ? "Instagram Thread" : names.joined(separator: ", ")
            }

            conversations.append(
                ArchiveConversation(
                    conversationID: acc.conversationID,
                    accountID: accountID,
                    appID: OfficialExportSourceKind.instagram.appID,
                    providerThreadID: acc.providerThreadID,
                    subject: subject,
                    lastMessageAt: lastMessageAt,
                    isGroup: sortedParticipants.count > 2
                )
            )
        }

        return OfficialExportBatch(
            sourceKind: .instagram,
            accountID: accountID,
            accountHandle: accountHandle,
            conversations: conversations,
            messages: messages,
            participants: participants
        )
    }

    // MARK: - Private Models & Detection

    private struct ThreadAccumulator {
        let conversationID: String
        let providerThreadID: String
        var title: String
        var lastMessageAt: Date?
        var participants: [String: String]
    }

    private struct InstagramThreadPayload: Decodable {
        let participants: [InstagramParticipantPayload]
        let messages: [InstagramMessagePayload]
        let title: String?
        let threadPath: String?

        enum CodingKeys: String, CodingKey {
            case participants
            case messages
            case title
            case threadPath = "thread_path"
        }
    }

    private struct InstagramParticipantPayload: Decodable {
        let name: String
    }

    private struct InstagramMessagePayload: Decodable {
        let senderName: String?
        let timestampMs: Int64?
        let content: String?
        let share: InstagramSharePayload?

        enum CodingKeys: String, CodingKey {
            case senderName = "sender_name"
            case timestampMs = "timestamp_ms"
            case content
            case share
        }
    }

    private struct InstagramSharePayload: Decodable {
        let shareText: String?

        enum CodingKeys: String, CodingKey {
            case shareText = "share_text"
        }
    }

    private func isInstagramMessageJSON(_ entry: OfficialExportFileEntry) -> Bool {
        let lowerPath = entry.relativePath.lowercased()
        guard lowerPath.hasSuffix(".json") else { return false }
        guard let object = try? JSONSerialization.jsonObject(with: entry.data) as? [String: Any] else {
            return false
        }
        guard object["participants"] is [Any], object["messages"] is [Any] else {
            return false
        }
        return true
    }
}
