import Foundation

/// Token counts as Claude Code reports them for each API response.
public struct TokenTotals: Equatable {
    public var input: Int
    public var output: Int
    public var cacheWrite: Int
    public var cacheRead: Int

    public init(input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
    }

    /// Tokens that were newly processed: everything except re-reading the cached prefix.
    /// This is the headline "tokens today" figure; cache reads would inflate it roughly 20x.
    public var fresh: Int { input + output + cacheWrite }

    public var all: Int { fresh + cacheRead }

    static func += (lhs: inout TokenTotals, rhs: TokenTotals) {
        lhs.input += rhs.input
        lhs.output += rhs.output
        lhs.cacheWrite += rhs.cacheWrite
        lhs.cacheRead += rhs.cacheRead
    }
}

/// The usage of one assistant message found in a transcript.
public struct UsageRecord: Equatable {
    /// Message id plus request id. Claude Code writes one line per content block, all sharing these.
    public let key: String
    public let timestamp: Date
    public let tokens: TokenTotals
    /// True for messages produced inside a subagent.
    public let isSidechain: Bool
    public var file: String?

    /// How full the context window was after this message.
    public var contextTokens: Int { tokens.all }
}

public enum TranscriptParser {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let usageNeedle = Array(#""usage""#.utf8)
    private static let assistantNeedle = Array(#""assistant""#.utf8)
    /// An assistant message is at most a few hundred kilobytes; anything far larger that happens
    /// to contain both markers is a logged request body, not worth parsing.
    private static let maxLineLength = 2_000_000

    /// Cheap test on raw bytes for "this line could be an assistant message with usage".
    /// Only whole quoted words are matched, so it does not depend on how the JSON is spaced.
    static func mayHoldUsage(_ line: UnsafeRawPointer, _ length: Int) -> Bool {
        guard length > 2, length <= maxLineLength else { return false }
        return memmem(line, length, usageNeedle, usageNeedle.count) != nil
            && memmem(line, length, assistantNeedle, assistantNeedle.count) != nil
    }

    public static func usageRecord(fromLine line: String) -> UsageRecord? {
        usageRecord(fromLineData: Data(line.utf8))
    }

    static func usageRecord(fromLineData line: Data) -> UsageRecord? {
        line.withUnsafeBytes { raw in
            raw.baseAddress.flatMap { usageRecord(bytes: $0, count: raw.count) }
        }
    }

    /// Transcripts are mostly very large lines that carry no usage (tool results, request bodies),
    /// and a busy day still has tens of thousands that do. So: a byte search rules lines out, then a
    /// structural scan pulls out just the six fields needed. Building the whole document for every
    /// message took ten seconds a day; this takes a fraction of one.
    static func usageRecord(bytes: UnsafeRawPointer, count: Int) -> UsageRecord? {
        guard mayHoldUsage(bytes, count) else { return nil }
        switch TranscriptLineScanner.record(bytes, count) {
        case .record(let record): return record
        case .notUsage: return nil
        case .unsure: return usageRecordByFullParse(Data(bytes: bytes, count: count))
        }
    }

    /// The straightforward implementation: parse the whole line. Kept as the reference the scanner
    /// is tested against, and as the fallback for anything the scanner is not sure about.
    static func usageRecordByFullParse(_ line: Data) -> UsageRecord? {
        guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              root["type"] as? String == "assistant",
              let message = root["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let stamp = root["timestamp"] as? String,
              let timestamp = date(stamp)
        else { return nil }

        func count(_ key: String) -> Int { clamp((usage[key] as? NSNumber)?.doubleValue ?? 0) }
        let tokens = TokenTotals(
            input: count("input_tokens"),
            output: count("output_tokens"),
            cacheWrite: count("cache_creation_input_tokens"),
            cacheRead: count("cache_read_input_tokens")
        )
        return UsageRecord(
            key: key(messageID: message["id"] as? String, uuid: root["uuid"] as? String, requestID: root["requestId"] as? String),
            timestamp: timestamp,
            tokens: tokens,
            isSidechain: (root["isSidechain"] as? Bool) ?? false,
            file: nil
        )
    }

    /// Token counts are added up, so one absurd value in a file must not be able to overflow the sum.
    static let maxCount = 1_000_000_000_000

    static func clamp(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(min(max(value, 0), Double(maxCount)))
    }

    static func key(messageID: String?, uuid: String?, requestID: String?) -> String {
        "\(messageID ?? uuid ?? UUID().uuidString):\(requestID ?? "")"
    }

    static func date(_ stamp: String) -> Date? {
        fastDate(stamp) ?? fractional.date(from: stamp) ?? plain.date(from: stamp)
    }

    /// "2026-12-16T08:13:41.019Z", the one shape Claude Code writes, without a date formatter.
    private static func fastDate(_ stamp: String) -> Date? {
        let b = Array(stamp.utf8)
        guard b.count == 20 || b.count == 24, b[4] == 0x2D, b[7] == 0x2D, b[10] == 0x54,
              b[13] == 0x3A, b[16] == 0x3A, b[b.count - 1] == 0x5A
        else { return nil }
        func number(_ from: Int, _ length: Int) -> Int? {
            var value = 0
            for i in from..<(from + length) {
                guard b[i] >= 0x30, b[i] <= 0x39 else { return nil }
                value = value * 10 + Int(b[i] - 0x30)
            }
            return value
        }
        guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61
        else { return nil }
        var millis = 0
        if b.count == 24 {
            guard b[19] == 0x2E, let m = number(20, 3) else { return nil }
            millis = m
        }
        // Days since 1970-01-01 in the proleptic Gregorian calendar.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        return Date(timeIntervalSince1970: Double(days * 86_400 + hour * 3_600 + minute * 60 + second) + Double(millis) / 1_000)
    }
}

/// Reads the few fields a usage record needs straight from the bytes of one transcript line.
///
/// It walks the JSON structure (objects, arrays, strings with escapes) but only looks at keys of
/// the top-level object and of its "message" object, so text or tool arguments that merely look
/// like those fields are never mistaken for them.
enum TranscriptLineScanner {
    enum Outcome {
        case record(UsageRecord)
        /// Well-formed, but not an assistant message with usage.
        case notUsage
        /// Something unexpected; let the full parser decide.
        case unsure
    }

    private struct Fields {
        var type: Range<Int>?
        var timestamp: Range<Int>?
        var requestID: Range<Int>?
        var uuid: Range<Int>?
        var messageID: Range<Int>?
        var usage: Range<Int>?
        var isSidechain = false
        var hasMessage = false
    }

    /// A cursor over the line's bytes.
    private struct Cursor {
        let bytes: UnsafePointer<UInt8>
        let count: Int
        var index = 0

        var atEnd: Bool { index >= count }
        var current: UInt8 { bytes[index] }

        mutating func skipSpace() {
            while index < count, bytes[index] == 0x20 || bytes[index] == 0x09 || bytes[index] == 0x0D || bytes[index] == 0x0A {
                index += 1
            }
        }

        /// At an opening quote: returns the range between the quotes and moves past the closing one.
        mutating func string() -> Range<Int>? {
            let start = index + 1
            var from = start
            while from < count, let hit = memchr(bytes + from, 0x22, count - from) {
                let quote = bytes.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                // A quote is escaped when an odd number of backslashes comes right before it.
                var slashes = 0
                var back = quote - 1
                while back >= start, bytes[back] == 0x5C {
                    slashes += 1
                    back -= 1
                }
                if slashes % 2 == 0 {
                    index = quote + 1
                    return start..<quote
                }
                from = quote + 1
            }
            return nil
        }

        func matches(_ range: Range<Int>, _ literal: StaticString) -> Bool {
            range.count == literal.utf8CodeUnitCount && memcmp(bytes + range.lowerBound, literal.utf8Start, range.count) == 0
        }

        /// Text of a string value, or nil if it contains an escape (rare for ids and timestamps).
        func text(_ range: Range<Int>) -> String? {
            guard memchr(bytes + range.lowerBound, 0x5C, range.count) == nil else { return nil }
            return String(decoding: UnsafeBufferPointer(start: bytes + range.lowerBound, count: range.count), as: UTF8.self)
        }
    }

    static func record(_ base: UnsafeRawPointer, _ count: Int) -> Outcome {
        var cursor = Cursor(bytes: base.assumingMemoryBound(to: UInt8.self), count: count)
        guard let fields = scan(&cursor) else { return .unsure }
        guard fields.hasMessage, let type = fields.type, cursor.matches(type, "assistant"),
              let usage = fields.usage, let stampRange = fields.timestamp
        else { return .notUsage }

        guard let stamp = cursor.text(stampRange) else { return .unsure }
        guard let timestamp = TranscriptParser.date(stamp) else { return .notUsage }
        var texts: [String?] = []
        for range in [fields.messageID, fields.uuid, fields.requestID] {
            guard let range else {
                texts.append(nil)
                continue
            }
            guard let text = cursor.text(range) else { return .unsure }
            texts.append(text)
        }
        guard let tokens = counts(&cursor, usage) else { return .unsure }
        return .record(UsageRecord(
            key: TranscriptParser.key(messageID: texts[0], uuid: texts[1], requestID: texts[2]),
            timestamp: timestamp,
            tokens: tokens,
            isSidechain: fields.isSidechain,
            file: nil
        ))
    }

    /// Walks the whole line. Returns nil unless it is exactly one well-bracketed JSON object.
    private static func scan(_ cursor: inout Cursor) -> Fields? {
        cursor.skipSpace()
        guard !cursor.atEnd, cursor.current == 0x7B else { return nil }
        cursor.index += 1
        var depth = 1
        var inMessage = false
        var usageStart: Int?
        var fields = Fields()

        while !cursor.atEnd {
            switch cursor.current {
            case 0x22:
                guard let key = cursor.string() else { return nil }
                guard depth == 1 || (depth == 2 && inMessage) else { continue }
                cursor.skipSpace()
                // Only a string followed by a colon is a key; otherwise it was a value.
                guard !cursor.atEnd, cursor.current == 0x3A else { continue }
                cursor.index += 1
                cursor.skipSpace()
                guard !cursor.atEnd else { return nil }
                let value = cursor.current
                if depth == 1 {
                    if cursor.matches(key, "message") {
                        if value == 0x7B {
                            inMessage = true
                            fields.hasMessage = true
                        }
                    } else if cursor.matches(key, "isSidechain") {
                        fields.isSidechain = value == 0x74
                    } else if value == 0x22 {
                        if cursor.matches(key, "type") {
                            fields.type = cursor.string()
                        } else if cursor.matches(key, "timestamp") {
                            fields.timestamp = cursor.string()
                        } else if cursor.matches(key, "requestId") {
                            fields.requestID = cursor.string()
                        } else if cursor.matches(key, "uuid") {
                            fields.uuid = cursor.string()
                        }
                    }
                } else if cursor.matches(key, "id") {
                    if value == 0x22 { fields.messageID = cursor.string() }
                } else if cursor.matches(key, "usage"), value == 0x7B {
                    usageStart = cursor.index
                    fields.usage = nil
                }
            case 0x7B, 0x5B:
                depth += 1
                cursor.index += 1
            case 0x7D, 0x5D:
                depth -= 1
                cursor.index += 1
                if depth == 2, inMessage, let start = usageStart {
                    fields.usage = start..<cursor.index
                    usageStart = nil
                }
                if depth == 1 { inMessage = false }
                if depth == 0 {
                    cursor.skipSpace()
                    return cursor.atEnd ? fields : nil
                }
            default:
                cursor.index += 1
            }
        }
        return nil
    }

    /// The four token counts, read from the keys of the usage object itself (its nested
    /// "iterations" entries repeat the same key names and must be skipped).
    private static func counts(_ outer: inout Cursor, _ usage: Range<Int>) -> TokenTotals? {
        var cursor = Cursor(bytes: outer.bytes + usage.lowerBound, count: usage.count)
        guard cursor.current == 0x7B else { return nil }
        cursor.index = 1
        var depth = 1
        var totals = TokenTotals()

        while !cursor.atEnd {
            switch cursor.current {
            case 0x22:
                guard let key = cursor.string() else { return nil }
                guard depth == 1 else { continue }
                cursor.skipSpace()
                guard !cursor.atEnd, cursor.current == 0x3A else { continue }
                cursor.index += 1
                cursor.skipSpace()
                let wanted: WritableKeyPath<TokenTotals, Int>?
                if cursor.matches(key, "input_tokens") {
                    wanted = \.input
                } else if cursor.matches(key, "output_tokens") {
                    wanted = \.output
                } else if cursor.matches(key, "cache_creation_input_tokens") {
                    wanted = \.cacheWrite
                } else if cursor.matches(key, "cache_read_input_tokens") {
                    wanted = \.cacheRead
                } else {
                    wanted = nil
                }
                guard let wanted else { continue }
                // Only a plain, sensibly sized count is read here. A sign, a fraction, an exponent or
                // an absurd number of digits goes to the full parser, which clamps it.
                if !cursor.atEnd, cursor.current == 0x2D { return nil }
                var value = 0
                var digits = 0
                while !cursor.atEnd, cursor.current >= 0x30, cursor.current <= 0x39 {
                    guard digits < 12 else { return nil }
                    value = value * 10 + Int(cursor.current - 0x30)
                    digits += 1
                    cursor.index += 1
                }
                if digits > 0, !cursor.atEnd, cursor.current == 0x2E || cursor.current == 0x65 || cursor.current == 0x45 { return nil }
                totals[keyPath: wanted] = value
            case 0x7B, 0x5B:
                depth += 1
                cursor.index += 1
            case 0x7D, 0x5D:
                depth -= 1
                cursor.index += 1
            default:
                cursor.index += 1
            }
        }
        return depth == 0 ? totals : nil
    }
}

/// One spelling for each transcript file, however it was reached (symlinked folders,
/// /tmp versus /private/tmp), so paths from different sources can be compared.
enum TranscriptPath {
    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}

/// Every message seen so far, counted once each.
public struct UsageLedger {
    private var records: [String: UsageRecord] = [:]
    private var latestMainByFile: [String: UsageRecord] = [:]

    public init() {}

    public mutating func add(_ record: UsageRecord) {
        records[record.key] = record
        guard !record.isSidechain, let file = record.file else { return }
        if let current = latestMainByFile[file], current.timestamp > record.timestamp { return }
        latestMainByFile[file] = record
    }

    public func total(from start: Date, to end: Date) -> TokenTotals {
        var total = TokenTotals()
        for record in records.values where record.timestamp >= start && record.timestamp < end {
            total += record.tokens
        }
        return total
    }

    public func messageCount(from start: Date, to end: Date) -> Int {
        records.values.filter { $0.timestamp >= start && $0.timestamp < end }.count
    }

    /// Context fill of a session: its latest main-conversation message (subagents have their own windows).
    public func contextTokens(forTranscript path: String) -> Int? {
        latestMainByFile[TranscriptPath.canonical(path)]?.contextTokens
    }

    /// Context fill of a session found by its id: transcripts are named `<session id>.jsonl`.
    public func contextTokens(forSession id: String) -> Int? {
        let name = id + ".jsonl"
        return latestMainByFile.first { URL(fileURLWithPath: $0.key).lastPathComponent == name }?.value.contextTokens
    }

    public mutating func prune(before cutoff: Date) {
        records = records.filter { $0.value.timestamp >= cutoff }
    }
}

/// Reads transcripts incrementally: each scan returns only what was appended since the last one.
public final class TranscriptScanner {
    private let root: URL
    private var offsets: [String: UInt64] = [:]
    private static let chunkSize = 8 * 1024 * 1024

    public init(projectsDirectory: URL) {
        self.root = projectsDirectory
    }

    public func scan(modifiedSince cutoff: Date) -> [UsageRecord] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        var out: [UsageRecord] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= cutoff
            else { continue }
            read(url, size: UInt64(values.fileSize ?? 0), into: &out)
        }
        return out
    }

    private func read(_ url: URL, size: UInt64, into out: inout [UsageRecord]) {
        let path = url.path
        let canonical = TranscriptPath.canonical(path)
        var offset = offsets[path] ?? 0
        if size < offset { offset = 0 } // file was replaced or truncated
        guard size > offset, let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        handle.seek(toFileOffset: offset)

        var carry = Data()
        var finished = false
        while !finished {
            // A day's transcripts run to hundreds of megabytes. Draining the pool per chunk keeps
            // the temporary objects from piling up until the whole scan is over.
            autoreleasepool {
                let chunk = handle.readData(ofLength: Self.chunkSize)
                if chunk.isEmpty {
                    finished = true
                    return
                }
                carry.append(chunk)
                // Work on the raw bytes: finding line ends and skipping lines is the hot path.
                let consumed = carry.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return 0 }
                    var start = 0
                    while start < raw.count, let hit = memchr(base + start, 0x0A, raw.count - start) {
                        let end = base.distance(to: UnsafeRawPointer(hit))
                        if var record = TranscriptParser.usageRecord(bytes: base + start, count: end - start) {
                            record.file = canonical
                            out.append(record)
                        }
                        start = end + 1
                    }
                    return start
                }
                offset += UInt64(consumed)
                carry = Data(carry.dropFirst(consumed))
            }
        }
        // Whatever is left in `carry` is a line still being written; it is re-read next time.
        offsets[path] = offset
    }
}
