#if os(macOS)
import Foundation

/// Pure-Swift macOS decoder extracting clean UTF-8 text from Apple Messages `message.attributedBody` BLOBs.
///
/// Supports:
/// - Apple's legacy `NSArchiver` / `typedstream` binary format used by macOS Ventura+ `chat.db`.
/// - `NSKeyedUnarchiver` (`bplist00` / XML plist) `NSAttributedString` payloads as a fallback.
///
/// Guarantees:
/// - Bounds-checked and overflow-safe; never crashes on empty, truncated, malformed, or random bytes.
/// - Zero PII logging and zero `try!` / `NSException` usage.
public enum AttributedBodyDecoder {
    /// Length-prefix encoding override used by `encodeTypedStreamForTesting(_:lengthEncoding:)`.
    public enum TypedStreamLengthEncoding: Sendable, Equatable {
        case automatic
        case singleByte
        case twoByteLE
        case fourByteLE
        case eightByteLE
    }

    private static let bplistPrefix: [UInt8] = Array("bplist00".utf8)
    private static let xmlPrefix: [UInt8] = Array("<?xml".utf8)
    private static let nsStringMarker: [UInt8] = Array("NSString".utf8)
    private static let typedStreamPreambleTail: [UInt8] = [0x84, 0x01, 0x2B]
    private static let maxPreambleScanBytes = 16

    /// Extracts UTF-8 text from an Apple Messages `message.attributedBody` BLOB.
    /// Returns `nil` cleanly for `nil`, empty, malformed, truncated, or unparseable payloads.
    public static func decode(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        return decode(data)
    }

    /// Extracts UTF-8 text from an Apple Messages `message.attributedBody` BLOB.
    /// Returns `nil` cleanly for empty, malformed, truncated, or unparseable payloads.
    public static func decode(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }

        let bytes = [UInt8](data)

        // Keyed-archiver payloads begin with a binary or XML plist header; route directly to
        // NSKeyedUnarchiver so we never misinterpret plist class-name strings as typedstream.
        if hasPrefix(bytes, bplistPrefix) || hasPrefix(bytes, xmlPrefix) {
            return decodeKeyedArchive(data)
        }

        if let typedStreamText = decodeTypedStream(bytes) {
            return typedStreamText
        }

        return decodeKeyedArchive(data)
    }

    // MARK: - Typedstream (`NSArchiver`) Parser

    private static func decodeTypedStream(_ bytes: [UInt8]) -> String? {
        guard bytes.count > nsStringMarker.count else { return nil }

        var searchStart = 0
        while let markerIndex = findSubsequence(nsStringMarker, in: bytes, from: searchStart) {
            let afterMarker = markerIndex + nsStringMarker.count
            if let decoded = decodeAfterNSStringMarker(bytes, markerEnd: afterMarker) {
                return decoded
            }
            searchStart = afterMarker
        }

        return nil
    }

    private static func decodeAfterNSStringMarker(_ bytes: [UInt8], markerEnd: Int) -> String? {
        guard markerEnd < bytes.count else { return nil }
        let scanLimit = min(bytes.count, markerEnd + maxPreambleScanBytes)

        // Preferred match: standard NSString typedstream preamble ending in `0x84 0x01 0x2B` ('+').
        if let tailStart = findSubsequence(
            typedStreamPreambleTail,
            in: bytes,
            from: markerEnd,
            end: scanLimit
        ) {
            let lengthStart = tailStart + typedStreamPreambleTail.count
            if let decoded = decodeLengthPrefixedUTF8(bytes, at: lengthStart) {
                return decoded
            }
        }

        // Secondary fallback: scan for a standalone '+' (0x2B) UTF-8 string tag within the preamble window.
        var idx = markerEnd
        while idx < scanLimit {
            if bytes[idx] == 0x2B {
                if let decoded = decodeLengthPrefixedUTF8(bytes, at: idx + 1) {
                    return decoded
                }
            }
            idx += 1
        }

        return nil
    }

    private static func decodeLengthPrefixedUTF8(_ bytes: [UInt8], at index: Int) -> String? {
        guard index < bytes.count else { return nil }

        let tag = bytes[index]
        let length: Int
        let textStart: Int

        if tag < 0x80 {
            length = Int(tag)
            textStart = index + 1
        } else if tag == 0x81 {
            guard bytes.count - index >= 3 else { return nil }
            let raw = UInt16(bytes[index + 1]) | (UInt16(bytes[index + 2]) << 8)
            length = Int(raw)
            textStart = index + 3
        } else if tag == 0x82 {
            guard bytes.count - index >= 5 else { return nil }
            let raw = UInt32(bytes[index + 1])
                | (UInt32(bytes[index + 2]) << 8)
                | (UInt32(bytes[index + 3]) << 16)
                | (UInt32(bytes[index + 4]) << 24)
            guard let exactLength = Int(exactly: raw) else { return nil }
            length = exactLength
            textStart = index + 5
        } else if tag == 0x83 {
            guard bytes.count - index >= 9 else { return nil }
            var raw: UInt64 = 0
            for offset in 0..<8 {
                raw |= UInt64(bytes[index + 1 + offset]) << (UInt64(offset) * 8)
            }
            guard let exactLength = Int(exactly: raw) else { return nil }
            length = exactLength
            textStart = index + 9
        } else {
            return nil
        }

        guard textStart <= bytes.count else { return nil }
        guard length >= 0, length <= bytes.count - textStart else { return nil }

        if length == 0 {
            return ""
        }

        let utf8Slice = Data(bytes[textStart..<(textStart + length)])
        return String(data: utf8Slice, encoding: .utf8)
    }

    // MARK: - NSKeyedUnarchiver Fallback

    private static func decodeKeyedArchive(_ data: Data) -> String? {
        do {
            if let attributed = try NSKeyedUnarchiver.unarchivedObject(
                ofClass: NSAttributedString.self,
                from: data
            ) {
                return attributed.string
            }
            if let plain = try NSKeyedUnarchiver.unarchivedObject(
                ofClass: NSString.self,
                from: data
            ) {
                return plain as String
            }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Byte Scanning Helpers

    private static func hasPrefix(_ bytes: [UInt8], _ prefix: [UInt8]) -> Bool {
        guard bytes.count >= prefix.count else { return false }
        for i in 0..<prefix.count where bytes[i] != prefix[i] {
            return false
        }
        return true
    }

    private static func findSubsequence(
        _ needle: [UInt8],
        in haystack: [UInt8],
        from start: Int,
        end: Int? = nil
    ) -> Int? {
        let upper = min(end ?? haystack.count, haystack.count)
        guard !needle.isEmpty, start >= 0, upper - start >= needle.count else { return nil }

        let lastStart = upper - needle.count
        var i = start
        while i <= lastStart {
            var matched = true
            for j in 0..<needle.count where haystack[i + j] != needle[j] {
                matched = false
                break
            }
            if matched {
                return i
            }
            i += 1
        }
        return nil
    }

    // MARK: - Deterministic Test Fixture Builders

    /// Builds a deterministic Apple `typedstream` (`NSArchiver`) `attributedBody` blob for tests.
    public static func encodeTypedStreamForTesting(
        _ text: String,
        lengthEncoding: TypedStreamLengthEncoding = .automatic
    ) -> Data {
        let utf8 = [UInt8](text.utf8)
        var bytes: [UInt8] = [
            // `0x04 0x0b "streamtyped"` header + NSAttributedString / NSObject class chain
            0x04, 0x0B,
            0x73, 0x74, 0x72, 0x65, 0x61, 0x6D, 0x74, 0x79, 0x70, 0x65, 0x64,
            0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84,
            0x12,
            0x4E, 0x53, 0x41, 0x74, 0x74, 0x72, 0x69, 0x62, 0x75, 0x74,
            0x65, 0x64, 0x53, 0x74, 0x72, 0x69, 0x6E, 0x67, 0x00,
            0x84, 0x84, 0x08,
            0x4E, 0x53, 0x4F, 0x62, 0x6A, 0x65, 0x63, 0x74, 0x00,
            0x85, 0x92, 0x84, 0x84, 0x84,
            // `0x08 "NSString"` + version/superclass preamble ending in `0x84 0x01 0x2B`
            0x08,
            0x4E, 0x53, 0x53, 0x74, 0x72, 0x69, 0x6E, 0x67,
            0x01, 0x94, 0x84, 0x01, 0x2B
        ]

        let resolvedEncoding: TypedStreamLengthEncoding
        switch lengthEncoding {
        case .automatic:
            if utf8.count < 0x80 {
                resolvedEncoding = .singleByte
            } else if utf8.count <= Int(UInt16.max) {
                resolvedEncoding = .twoByteLE
            } else {
                resolvedEncoding = .fourByteLE
            }
        default:
            resolvedEncoding = lengthEncoding
        }

        switch resolvedEncoding {
        case .automatic, .singleByte:
            bytes.append(UInt8(clamping: min(utf8.count, 0x7F)))
        case .twoByteLE:
            let len = UInt16(clamping: utf8.count)
            bytes.append(0x81)
            bytes.append(UInt8(len & 0xFF))
            bytes.append(UInt8((len >> 8) & 0xFF))
        case .fourByteLE:
            let len = UInt32(clamping: utf8.count)
            bytes.append(0x82)
            bytes.append(UInt8(len & 0xFF))
            bytes.append(UInt8((len >> 8) & 0xFF))
            bytes.append(UInt8((len >> 16) & 0xFF))
            bytes.append(UInt8((len >> 24) & 0xFF))
        case .eightByteLE:
            let len = UInt64(utf8.count)
            bytes.append(0x83)
            for shift in stride(from: 0, to: 64, by: 8) {
                bytes.append(UInt8((len >> UInt64(shift)) & 0xFF))
            }
        }

        bytes.append(contentsOf: utf8)
        // Closing typedstream object trailer (`0x86` + empty attribute dictionary)
        bytes.append(contentsOf: [
            0x86, 0x84, 0x02, 0x69, 0x49, 0x01, 0x01, 0x92, 0x84, 0x84, 0x84,
            0x0C, 0x4E, 0x53, 0x44, 0x69, 0x63, 0x74, 0x69, 0x6F, 0x6E, 0x61, 0x72, 0x79, 0x00,
            0x94, 0x84, 0x01, 0x69, 0x00, 0x86, 0x86
        ])
        return Data(bytes)
    }

    /// Builds a deterministic `NSKeyedArchiver` (`bplist00`) `NSAttributedString` blob for tests.
    public static func encodeKeyedArchiveForTesting(_ text: String) throws -> Data {
        try NSKeyedArchiver.archivedData(
            withRootObject: NSAttributedString(string: text),
            requiringSecureCoding: true
        )
    }
}
#endif
