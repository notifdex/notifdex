import Foundation
import Compression

/// Supported official user data export sources (user-exported GDPR / account archives).
public enum OfficialExportSourceKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case linkedin
    case instagram
    case whatsapp
    case discord

    public var providerID: String {
        switch self {
        case .linkedin: return "linkedin_export"
        case .instagram: return "instagram_export"
        case .whatsapp: return "whatsapp_export"
        case .discord: return "discord_export"
        }
    }

    public var appID: String {
        switch self {
        case .linkedin: return "LinkedIn"
        case .instagram: return "Instagram"
        case .whatsapp: return "WhatsApp"
        case .discord: return "Discord"
        }
    }

    public var displayName: String { appID }
}

/// In-memory representation of a validated file entry extracted from an official user export archive or directory.
public struct OfficialExportFileEntry: Equatable, Hashable, Sendable {
    public let relativePath: String
    public let data: Data

    public init(relativePath: String, data: Data) {
        self.relativePath = relativePath
        self.data = data
    }
}

/// Strictly non-PII errors emitted while reading or parsing official user exports.
public enum OfficialExportImportError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case unsupportedFormat
    case invalidArchive
    case zipSlipDetected
    case archiveTooLarge
    case entryTooLarge
    case tooManyEntries
    case malformedContent
    case emptyExport
    case fileReadFailed

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "official_export_unsupported_format"
        case .invalidArchive: return "official_export_invalid_archive"
        case .zipSlipDetected: return "official_export_zip_slip_detected"
        case .archiveTooLarge: return "official_export_archive_too_large"
        case .entryTooLarge: return "official_export_entry_too_large"
        case .tooManyEntries: return "official_export_too_many_entries"
        case .malformedContent: return "official_export_malformed_content"
        case .emptyExport: return "official_export_empty"
        case .fileReadFailed: return "official_export_file_read_failed"
        }
    }
}

/// Normalized batch of archive records produced by an `OfficialExportParser`.
public struct OfficialExportBatch: Equatable, Hashable, Sendable {
    public let sourceKind: OfficialExportSourceKind
    public let accountID: String
    public let accountHandle: String
    public let conversations: [ArchiveConversation]
    public let messages: [ArchiveMessage]
    public let participants: [ArchiveParticipant]

    public init(
        sourceKind: OfficialExportSourceKind,
        accountID: String,
        accountHandle: String,
        conversations: [ArchiveConversation],
        messages: [ArchiveMessage],
        participants: [ArchiveParticipant]
    ) {
        self.sourceKind = sourceKind
        self.accountID = accountID
        self.accountHandle = accountHandle
        self.conversations = conversations
        self.messages = messages
        self.participants = participants
    }
}

/// Summary returned after importing an official export into `ArchiveStore`.
public struct OfficialExportImportSummary: Codable, Equatable, Hashable, Sendable {
    public let sourceKind: OfficialExportSourceKind
    public let conversationsImported: Int
    public let messagesImported: Int
    public let duplicatesSkipped: Int

    public init(
        sourceKind: OfficialExportSourceKind,
        conversationsImported: Int,
        messagesImported: Int,
        duplicatesSkipped: Int
    ) {
        self.sourceKind = sourceKind
        self.conversationsImported = max(0, conversationsImported)
        self.messagesImported = max(0, messagesImported)
        self.duplicatesSkipped = max(0, duplicatesSkipped)
    }
}

/// Parser contract implemented by each official user data export importer (LinkedIn, Instagram, WhatsApp, Discord).
public protocol OfficialExportParser: Sendable {
    var sourceKind: OfficialExportSourceKind { get }

    func canParse(files: [OfficialExportFileEntry]) -> Bool
    func parse(files: [OfficialExportFileEntry], ownerHandleHint: String?) throws -> OfficialExportBatch
}

/// Pure-Swift + Apple `Compression` (`COMPRESSION_ZLIB`) ZIP archive reader with strict security bounds:
/// - Supports Stored (method 0) and Deflate (method 8) entries.
/// - Rejects zip-slip paths (`..` components, leading `/` or `\`, Windows drive prefixes, NUL bytes).
/// - Enforces per-entry uncompressed size caps, total uncompressed size caps, entry count caps,
///   and streaming zip-bomb / compression-ratio protection.
/// - Validates IEEE 802.3 CRC-32 checksums on every extracted file.
public struct SafeZIPArchiveReader: Sendable {
    public static let defaultMaxTotalUncompressedBytes: Int = 100 * 1024 * 1024
    public static let defaultMaxEntryUncompressedBytes: Int = 25 * 1024 * 1024
    public static let defaultMaxEntryCount: Int = 5_000
    public static let defaultMaxCompressionRatio: Double = 100.0

    public let maxTotalUncompressedBytes: Int
    public let maxEntryUncompressedBytes: Int
    public let maxEntryCount: Int
    public let maxCompressionRatio: Double

    public init(
        maxTotalUncompressedBytes: Int = SafeZIPArchiveReader.defaultMaxTotalUncompressedBytes,
        maxEntryUncompressedBytes: Int = SafeZIPArchiveReader.defaultMaxEntryUncompressedBytes,
        maxEntryCount: Int = SafeZIPArchiveReader.defaultMaxEntryCount,
        maxCompressionRatio: Double = SafeZIPArchiveReader.defaultMaxCompressionRatio
    ) {
        self.maxTotalUncompressedBytes = max(1, maxTotalUncompressedBytes)
        self.maxEntryUncompressedBytes = max(1, maxEntryUncompressedBytes)
        self.maxEntryCount = max(1, maxEntryCount)
        self.maxCompressionRatio = max(1.0, maxCompressionRatio)
    }

    /// Reads and validates all file entries from a ZIP archive on disk.
    public func readEntries(from url: URL) throws -> [OfficialExportFileEntry] {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize {
            // Allow modest header overhead above maxTotalUncompressedBytes for stored archives.
            let maxArchiveFileBytes = maxTotalUncompressedBytes + (16 * 1024 * 1024)
            if fileSize > maxArchiveFileBytes {
                throw OfficialExportImportError.archiveTooLarge
            }
        }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw OfficialExportImportError.fileReadFailed
        }
        return try readEntries(from: data)
    }

    /// Parses and validates all file entries from in-memory ZIP archive bytes.
    public func readEntries(from data: Data) throws -> [OfficialExportFileEntry] {
        guard data.count >= 22 else {
            throw OfficialExportImportError.invalidArchive
        }

        let eocdOffset = try locateEOCD(in: data)
        let diskNumber = readUInt16LE(data, at: eocdOffset + 4)
        let cdDiskNumber = readUInt16LE(data, at: eocdOffset + 6)
        guard diskNumber == 0 && cdDiskNumber == 0 else {
            throw OfficialExportImportError.unsupportedFormat
        }

        let totalEntriesU16 = readUInt16LE(data, at: eocdOffset + 10)
        let cdSizeU32 = readUInt32LE(data, at: eocdOffset + 12)
        let cdOffsetU32 = readUInt32LE(data, at: eocdOffset + 16)

        // Reject ZIP64 sentinel values rather than misinterpreting truncated counts/offsets.
        if totalEntriesU16 == 0xFFFF || cdSizeU32 == 0xFFFFFFFF || cdOffsetU32 == 0xFFFFFFFF {
            throw OfficialExportImportError.archiveTooLarge
        }

        let totalEntries = Int(totalEntriesU16)
        if totalEntries > maxEntryCount {
            throw OfficialExportImportError.tooManyEntries
        }

        let cdOffset = Int(cdOffsetU32)
        let cdSize = Int(cdSizeU32)
        guard cdOffset >= 0, cdSize >= 0, cdOffset <= data.count, cdSize <= data.count - cdOffset else {
            throw OfficialExportImportError.invalidArchive
        }

        let cdEnd = cdOffset + cdSize
        var cursor = cdOffset
        var entries: [OfficialExportFileEntry] = []
        entries.reserveCapacity(min(totalEntries, 256))
        var cumulativeUncompressedBytes = 0

        for _ in 0..<totalEntries {
            guard cursor + 46 <= cdEnd else {
                throw OfficialExportImportError.invalidArchive
            }
            guard readUInt32LE(data, at: cursor) == Self.centralDirectoryHeaderSignature else {
                throw OfficialExportImportError.invalidArchive
            }

            let generalPurposeFlags = readUInt16LE(data, at: cursor + 8)
            // Bit 0 indicates encrypted archive entry (unsupported).
            if (generalPurposeFlags & 0x0001) != 0 {
                throw OfficialExportImportError.unsupportedFormat
            }

            let compressionMethod = readUInt16LE(data, at: cursor + 10)
            let expectedCRC32 = readUInt32LE(data, at: cursor + 16)
            let compressedSizeU32 = readUInt32LE(data, at: cursor + 20)
            let uncompressedSizeU32 = readUInt32LE(data, at: cursor + 24)
            let fileNameLength = Int(readUInt16LE(data, at: cursor + 28))
            let extraLength = Int(readUInt16LE(data, at: cursor + 30))
            let commentLength = Int(readUInt16LE(data, at: cursor + 32))
            let localHeaderOffsetU32 = readUInt32LE(data, at: cursor + 42)

            if compressedSizeU32 == 0xFFFFFFFF || uncompressedSizeU32 == 0xFFFFFFFF || localHeaderOffsetU32 == 0xFFFFFFFF {
                throw OfficialExportImportError.entryTooLarge
            }

            let nameStart = cursor + 46
            let nameEnd = nameStart + fileNameLength
            let nextRecord = nameEnd + extraLength + commentLength
            guard nextRecord <= cdEnd else {
                throw OfficialExportImportError.invalidArchive
            }

            let rawNameData = data.subdata(in: nameStart..<nameEnd)
            if rawNameData.contains(0) {
                throw OfficialExportImportError.zipSlipDetected
            }
            guard let rawPath = String(data: rawNameData, encoding: .utf8)
                ?? String(data: rawNameData, encoding: .isoLatin1) else {
                throw OfficialExportImportError.invalidArchive
            }

            cursor = nextRecord

            let isDirectoryEntry = rawPath.hasSuffix("/") && uncompressedSizeU32 == 0
            let validatedPath = try Self.validateRelativePath(rawPath, allowDirectoryTrailingSlash: isDirectoryEntry)
            if isDirectoryEntry {
                continue
            }

            let declaredUncompressed = Int(uncompressedSizeU32)
            if declaredUncompressed > maxEntryUncompressedBytes {
                throw OfficialExportImportError.entryTooLarge
            }
            if cumulativeUncompressedBytes > maxTotalUncompressedBytes - declaredUncompressed {
                throw OfficialExportImportError.archiveTooLarge
            }

            let localOffset = Int(localHeaderOffsetU32)
            guard localOffset >= 0, localOffset + 30 <= data.count else {
                throw OfficialExportImportError.invalidArchive
            }
            guard readUInt32LE(data, at: localOffset) == Self.localFileHeaderSignature else {
                throw OfficialExportImportError.invalidArchive
            }

            let localNameLength = Int(readUInt16LE(data, at: localOffset + 26))
            let localExtraLength = Int(readUInt16LE(data, at: localOffset + 28))
            let payloadStart = localOffset + 30 + localNameLength + localExtraLength
            let compressedSize = Int(compressedSizeU32)
            guard payloadStart >= localOffset + 30,
                  payloadStart <= data.count,
                  compressedSize <= data.count - payloadStart else {
                throw OfficialExportImportError.invalidArchive
            }

            let payloadSlice = data[payloadStart..<(payloadStart + compressedSize)]
            let remainingTotalBudget = maxTotalUncompressedBytes - cumulativeUncompressedBytes
            let effectiveEntryCap = min(maxEntryUncompressedBytes, remainingTotalBudget)

            let extracted: Data
            switch compressionMethod {
            case 0: // Stored
                guard payloadSlice.count == declaredUncompressed else {
                    throw OfficialExportImportError.invalidArchive
                }
                if payloadSlice.count > maxEntryUncompressedBytes {
                    throw OfficialExportImportError.entryTooLarge
                }
                if payloadSlice.count > remainingTotalBudget {
                    throw OfficialExportImportError.archiveTooLarge
                }
                extracted = Data(payloadSlice)

            case 8: // Deflate (raw RFC 1951 stream)
                extracted = try inflateRawDeflate(
                    payloadSlice,
                    maxEntryBytes: maxEntryUncompressedBytes,
                    maxTotalRemainingBytes: remainingTotalBudget,
                    effectiveCap: effectiveEntryCap
                )
                if extracted.count != declaredUncompressed {
                    throw OfficialExportImportError.invalidArchive
                }

            default:
                throw OfficialExportImportError.unsupportedFormat
            }

            guard Self.crc32(extracted) == expectedCRC32 else {
                throw OfficialExportImportError.invalidArchive
            }

            cumulativeUncompressedBytes += extracted.count
            entries.append(OfficialExportFileEntry(relativePath: validatedPath, data: extracted))
        }

        return entries
    }

    /// Validates that a ZIP or export relative path cannot escape an extraction root (zip-slip protection).
    /// Rejects NUL bytes, leading `/` or `\`, Windows drive prefixes (`C:...`), backslashes, and `..` segments.
    public static func validateRelativePath(
        _ rawPath: String,
        allowDirectoryTrailingSlash: Bool = false
    ) throws -> String {
        guard !rawPath.isEmpty else {
            throw OfficialExportImportError.zipSlipDetected
        }
        if rawPath.unicodeScalars.contains(where: { $0.value == 0 }) {
            throw OfficialExportImportError.zipSlipDetected
        }
        if rawPath.hasPrefix("/") || rawPath.hasPrefix("\\") {
            throw OfficialExportImportError.zipSlipDetected
        }

        // Reject Windows drive-letter prefixes such as "C:foo" or "C:\foo".
        let chars = Array(rawPath)
        if chars.count >= 2 && chars[1] == ":" && chars[0].isASCII && chars[0].isLetter {
            throw OfficialExportImportError.zipSlipDetected
        }

        if rawPath.contains("\\") {
            throw OfficialExportImportError.zipSlipDetected
        }

        let trimmedForCheck: String
        if allowDirectoryTrailingSlash && rawPath.hasSuffix("/") {
            trimmedForCheck = String(rawPath.dropLast())
            if trimmedForCheck.isEmpty {
                throw OfficialExportImportError.zipSlipDetected
            }
        } else {
            trimmedForCheck = rawPath
        }

        let segments = trimmedForCheck.split(separator: "/", omittingEmptySubsequences: false)
        var cleaned: [Substring] = []
        cleaned.reserveCapacity(segments.count)
        for segment in segments {
            if segment == ".." {
                throw OfficialExportImportError.zipSlipDetected
            }
            if segment.isEmpty || segment == "." {
                continue
            }
            cleaned.append(segment)
        }

        guard !cleaned.isEmpty else {
            throw OfficialExportImportError.zipSlipDetected
        }
        return cleaned.joined(separator: "/")
    }

    // MARK: - Deterministic ZIP Builders for Unit Tests

    /// Builds a valid uncompressed (Stored, method 0) ZIP archive from `(path, data)` tuples.
    public static func makeStoredZIP(entries: [(path: String, data: Data)]) -> Data {
        buildZIP(entries: entries.map { entry in
            (path: entry.path, rawData: entry.data, compressedData: entry.data, method: 0)
        })
    }

    /// Builds a valid Deflate-compressed (method 8, raw RFC 1951) ZIP archive from `(path, data)` tuples.
    public static func makeDeflatedZIP(entries: [(path: String, data: Data)]) throws -> Data {
        var prepared: [(path: String, rawData: Data, compressedData: Data, method: UInt16)] = []
        prepared.reserveCapacity(entries.count)
        for entry in entries {
            let deflated = try deflateRaw(entry.data)
            prepared.append((path: entry.path, rawData: entry.data, compressedData: deflated, method: 8))
        }
        return buildZIP(entries: prepared)
    }

    // MARK: - Private ZIP & Compression Helpers

    private static let localFileHeaderSignature: UInt32 = 0x04034b50
    private static let centralDirectoryHeaderSignature: UInt32 = 0x02014b50
    private static let endOfCentralDirectorySignature: UInt32 = 0x06054b50

    private static func buildZIP(
        entries: [(path: String, rawData: Data, compressedData: Data, method: UInt16)]
    ) -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let crc = crc32(entry.rawData)
            let localOffset = UInt32(archive.count)

            // Local file header (30 bytes + filename)
            appendUInt32LE(&archive, localFileHeaderSignature)
            appendUInt16LE(&archive, 20) // version needed: 2.0
            appendUInt16LE(&archive, 0x0800) // UTF-8 filename flag
            appendUInt16LE(&archive, entry.method)
            appendUInt16LE(&archive, 0) // mod time
            appendUInt16LE(&archive, 0) // mod date
            appendUInt32LE(&archive, crc)
            appendUInt32LE(&archive, UInt32(entry.compressedData.count))
            appendUInt32LE(&archive, UInt32(entry.rawData.count))
            appendUInt16LE(&archive, UInt16(nameData.count))
            appendUInt16LE(&archive, 0) // extra length
            archive.append(nameData)
            archive.append(entry.compressedData)

            // Central directory header (46 bytes + filename)
            appendUInt32LE(&centralDirectory, centralDirectoryHeaderSignature)
            appendUInt16LE(&centralDirectory, 20) // version made by
            appendUInt16LE(&centralDirectory, 20) // version needed
            appendUInt16LE(&centralDirectory, 0x0800) // UTF-8 filename flag
            appendUInt16LE(&centralDirectory, entry.method)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt16LE(&centralDirectory, 0)
            appendUInt32LE(&centralDirectory, crc)
            appendUInt32LE(&centralDirectory, UInt32(entry.compressedData.count))
            appendUInt32LE(&centralDirectory, UInt32(entry.rawData.count))
            appendUInt16LE(&centralDirectory, UInt16(nameData.count))
            appendUInt16LE(&centralDirectory, 0) // extra length
            appendUInt16LE(&centralDirectory, 0) // comment length
            appendUInt16LE(&centralDirectory, 0) // disk start
            appendUInt16LE(&centralDirectory, 0) // internal attrs
            appendUInt32LE(&centralDirectory, 0) // external attrs
            appendUInt32LE(&centralDirectory, localOffset)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory record (22 bytes)
        appendUInt32LE(&archive, endOfCentralDirectorySignature)
        appendUInt16LE(&archive, 0) // disk number
        appendUInt16LE(&archive, 0) // cd start disk
        appendUInt16LE(&archive, UInt16(entries.count))
        appendUInt16LE(&archive, UInt16(entries.count))
        appendUInt32LE(&archive, cdSize)
        appendUInt32LE(&archive, cdOffset)
        appendUInt16LE(&archive, 0) // comment length

        return archive
    }

    private func locateEOCD(in data: Data) throws -> Int {
        let minOffset = max(0, data.count - 65_557)
        var offset = data.count - 22
        while offset >= minOffset {
            if readUInt32LE(data, at: offset) == Self.endOfCentralDirectorySignature {
                let commentLength = Int(readUInt16LE(data, at: offset + 20))
                if offset + 22 + commentLength == data.count {
                    return offset
                }
            }
            offset -= 1
        }
        throw OfficialExportImportError.invalidArchive
    }

    private func inflateRawDeflate(
        _ compressed: Data.SubSequence,
        maxEntryBytes: Int,
        maxTotalRemainingBytes: Int,
        effectiveCap: Int
    ) throws -> Data {
        if compressed.isEmpty {
            return Data()
        }

        let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let dummySrc = UnsafePointer<UInt8>(dummyDst)
        defer { dummyDst.deallocate() }

        var stream = compression_stream(
            dst_ptr: dummyDst,
            dst_size: 0,
            src_ptr: dummySrc,
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw OfficialExportImportError.invalidArchive
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 64 * 1024
        var outputBuffer = [UInt8](repeating: 0, count: chunkSize)
        var result = Data()

        // Ratio guard kicks in above 64 KB so small repetitive JSON stubs never false-positive.
        let ratioGuardFloor = 64 * 1024
        let ratioLimit = max(ratioGuardFloor, Int(min(Double(Int.max / 2), Double(max(1, compressed.count)) * maxCompressionRatio)))

        return try compressed.withUnsafeBytes { rawSrc -> Data in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else {
                return Data()
            }
            stream.src_ptr = srcBase
            stream.src_size = rawSrc.count

            while true {
                let status: compression_status = outputBuffer.withUnsafeMutableBytes { rawDst in
                    guard let dstBase = rawDst.bindMemory(to: UInt8.self).baseAddress else {
                        return COMPRESSION_STATUS_ERROR
                    }
                    stream.dst_ptr = dstBase
                    stream.dst_size = chunkSize
                    let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                    return compression_stream_process(&stream, flags)
                }

                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    let projectedSize = result.count + produced
                    if projectedSize > maxEntryBytes {
                        throw OfficialExportImportError.entryTooLarge
                    }
                    if projectedSize > maxTotalRemainingBytes {
                        throw OfficialExportImportError.archiveTooLarge
                    }
                    if projectedSize > effectiveCap || projectedSize > ratioLimit {
                        throw OfficialExportImportError.entryTooLarge
                    }
                    result.append(outputBuffer, count: produced)
                }

                switch status {
                case COMPRESSION_STATUS_OK:
                    if produced == 0 && stream.src_size == 0 {
                        throw OfficialExportImportError.invalidArchive
                    }
                case COMPRESSION_STATUS_END:
                    return result
                default:
                    throw OfficialExportImportError.invalidArchive
                }
            }
        }
    }

    private static func deflateRaw(_ input: Data) throws -> Data {
        if input.isEmpty {
            // Raw RFC 1951 empty final stored block: 0x03 0x00
            return Data([0x03, 0x00])
        }

        let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let dummySrc = UnsafePointer<UInt8>(dummyDst)
        defer { dummyDst.deallocate() }

        var stream = compression_stream(
            dst_ptr: dummyDst,
            dst_size: 0,
            src_ptr: dummySrc,
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw OfficialExportImportError.invalidArchive
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 64 * 1024
        var outputBuffer = [UInt8](repeating: 0, count: chunkSize)
        var result = Data()

        return try input.withUnsafeBytes { rawSrc -> Data in
            guard let srcBase = rawSrc.bindMemory(to: UInt8.self).baseAddress else {
                return Data([0x03, 0x00])
            }
            stream.src_ptr = srcBase
            stream.src_size = rawSrc.count

            while true {
                let status: compression_status = outputBuffer.withUnsafeMutableBytes { rawDst in
                    guard let dstBase = rawDst.bindMemory(to: UInt8.self).baseAddress else {
                        return COMPRESSION_STATUS_ERROR
                    }
                    stream.dst_ptr = dstBase
                    stream.dst_size = chunkSize
                    let flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                    return compression_stream_process(&stream, flags)
                }

                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    result.append(outputBuffer, count: produced)
                }

                switch status {
                case COMPRESSION_STATUS_OK:
                    continue
                case COMPRESSION_STATUS_END:
                    return result
                default:
                    throw OfficialExportImportError.invalidArchive
                }
            }
        }
    }

    private static let crc32Table: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var c = UInt32(index)
            for _ in 0..<8 {
                if (c & 1) != 0 {
                    c = 0xEDB88320 ^ (c >> 1)
                } else {
                    c = c >> 1
                }
            }
            return c
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let lookup = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crc32Table[lookup] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    private func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}
