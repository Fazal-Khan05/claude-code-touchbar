import XCTest
@testable import TouchBarCore

/// Builds transcript lines shaped like the ones Claude Code writes to ~/.claude/projects/**.jsonl
enum Transcript {
    static func assistant(id: String, request: String? = nil, at timestamp: String, input: Int = 2, output: Int = 100,
                          cacheWrite: Int = 0, cacheRead: Int = 0, sidechain: Bool = false) -> String {
        #"{"parentUuid":"p","isSidechain":\#(sidechain),"message":{"id":"\#(id)","type":"message","role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"hi"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(cacheWrite),"cache_read_input_tokens":\#(cacheRead),"output_tokens":\#(output),"service_tier":"standard"}},"requestId":"\#(request ?? "req_" + id)","type":"assistant","uuid":"u","timestamp":"\#(timestamp)","sessionId":"s1","entrypoint":"claude-desktop"}"#
    }

    static let user = #"{"type":"user","message":{"role":"user","content":"hello \"usage\" there"},"timestamp":"2026-12-16T08:00:00.000Z"}"#

    static func date(_ iso: String) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: iso)!
    }
}

final class TranscriptParserTests: XCTestCase {
    func testReadsTokenUsageFromAnAssistantLine() throws {
        let line = Transcript.assistant(id: "msg_1", at: "2026-12-16T08:27:30.594Z", input: 2, output: 715, cacheWrite: 32_498, cacheRead: 58_024)
        let r = try XCTUnwrap(TranscriptParser.usageRecord(fromLine: line))
        XCTAssertEqual(r.tokens, TokenTotals(input: 2, output: 715, cacheWrite: 32_498, cacheRead: 58_024))
        XCTAssertEqual(r.key, "msg_1:req_msg_1")
        XCTAssertEqual(r.timestamp, Transcript.date("2026-12-16T08:27:30.594Z"))
        XCTAssertFalse(r.isSidechain)
        XCTAssertEqual(r.contextTokens, 2 + 715 + 32_498 + 58_024)
    }

    func testReadsTimestampsWithoutFractionalSeconds() {
        let r = TranscriptParser.usageRecord(fromLine: Transcript.assistant(id: "m", at: "2026-12-16T08:27:30Z"))
        XCTAssertEqual(r?.timestamp, Transcript.date("2026-12-16T08:27:30.000Z"))
    }

    func testMarksSubagentMessages() {
        XCTAssertEqual(TranscriptParser.usageRecord(fromLine: Transcript.assistant(id: "m", at: "2026-12-16T08:00:00.000Z", sidechain: true))?.isSidechain, true)
    }

    func testIgnoresLinesThatAreNotAssistantMessages() {
        XCTAssertNil(TranscriptParser.usageRecord(fromLine: Transcript.user))
        XCTAssertNil(TranscriptParser.usageRecord(fromLine: #"{"type":"queue-operation","operation":"enqueue"}"#))
        XCTAssertNil(TranscriptParser.usageRecord(fromLine: ""))
    }

    func testIgnoresAssistantLinesWithoutUsage() {
        XCTAssertNil(TranscriptParser.usageRecord(fromLine: #"{"type":"assistant","message":{"id":"m","role":"assistant","content":[]},"timestamp":"2026-12-16T08:00:00.000Z"}"#))
    }

    func testIgnoresCorruptLines() {
        XCTAssertNil(TranscriptParser.usageRecord(fromLine: #"{"type":"assistant","message":{"usage":{"input_tokens":"#))
    }

    func testTokenTotalsSeparateFreshTokensFromCacheReads() {
        let t = TokenTotals(input: 10, output: 20, cacheWrite: 30, cacheRead: 1_000)
        XCTAssertEqual(t.fresh, 60)
        XCTAssertEqual(t.all, 1_060)
    }
}

/// The scanner reads a handful of fields without building the whole JSON document. These tests
/// hold it to the same answers as a full parse, on lines built to trip a shortcut.
final class TranscriptFieldScanTests: XCTestCase {
    /// An assistant line as Claude Code 2.1.3xx writes it, with awkward content in the middle.
    private func realistic(content: String, sidechain: Bool = false) -> String {
        #"{"parentUuid":"2c0f","isSidechain":\#(sidechain),"message":{"model":"claude-fable-5-2","id":"msg_011Ci55","type":"message","role":"assistant","content":\#(content),"container":null,"stop_reason":"tool_use","stop_sequence":null,"stop_details":null,"usage":{"input_tokens":2,"cache_creation_input_tokens":8558,"cache_read_input_tokens":99106,"output_tokens":2330,"output_tokens_details":{"thinking_tokens":55},"server_tool_use":{"web_search_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":8558,"ephemeral_5m_input_tokens":0},"iterations":[{"input_tokens":2,"output_tokens":2330,"type":"message"}],"speed":"standard"},"input_transformations":[],"diagnostics":{"notes":["a{b}"]},"context_management":null},"toolInputStreamMs":12,"requestId":"req_011Ci55","type":"assistant","uuid":"e93-a128","timestamp":"2026-12-16T08:13:41.019Z","effort":"xhigh","entrypoint":"claude-desktop","cwd":"/Users/me","sessionId":"6aeaaf48","version":"2.1.345","gitBranch":"HEAD"}"#
    }

    private func assertSameAsFullParse(_ line: String, file: StaticString = #filePath, lineNumber: UInt = #line) {
        let data = Data(line.utf8)
        let full = TranscriptParser.usageRecordByFullParse(data)
        let scanned = TranscriptParser.usageRecord(fromLineData: data)
        XCTAssertEqual(scanned, full, file: file, line: lineNumber)
    }

    func testAgreesWithAFullParseOnAnOrdinaryLine() throws {
        let line = realistic(content: #"[{"type":"text","text":"Hello"}]"#)
        let record = try XCTUnwrap(TranscriptParser.usageRecord(fromLine: line))
        XCTAssertEqual(record.key, "msg_011Ci55:req_011Ci55")
        XCTAssertEqual(record.tokens, TokenTotals(input: 2, output: 2330, cacheWrite: 8558, cacheRead: 99106))
        XCTAssertEqual(record.timestamp, Transcript.date("2026-12-16T08:13:41.019Z"))
        assertSameAsFullParse(line)
    }

    func testIsNotFooledByTextThatLooksLikeFields() {
        // Quoted JSON inside a string: escaped quotes, braces, a fake usage block and a fake timestamp.
        let text = #"{\"usage\":{\"input_tokens\":999999},\"timestamp\":\"1999-01-01T00:00:00.000Z\",\"type\":\"user\"} }}}{{{ \\"#
        assertSameAsFullParse(realistic(content: #"[{"type":"text","text":"\#(text)"}]"#))
    }

    func testIsNotFooledByARealUsageKeyInsideAToolCall() {
        // Tool arguments are real JSON, so a key called "usage" there is unescaped.
        let content = #"[{"type":"tool_use","id":"toolu_1","name":"mcp__x__report","input":{"usage":{"input_tokens":777,"output_tokens":777},"id":"not-the-message-id","timestamp":"2001-01-01T00:00:00.000Z","type":"user","requestId":"req_fake","isSidechain":true}}]"#
        let line = realistic(content: content)
        XCTAssertEqual(TranscriptParser.usageRecord(fromLine: line)?.tokens.input, 2)
        XCTAssertEqual(TranscriptParser.usageRecord(fromLine: line)?.isSidechain, false)
        assertSameAsFullParse(line)
    }

    func testHandlesStringsEndingInBackslashes() {
        assertSameAsFullParse(realistic(content: #"[{"type":"text","text":"path C:\\\\"},{"type":"text","text":"quote \\\" and \\\\\\\" end"}]"#))
    }

    func testHandlesUnicodeAndEmptyContent() {
        assertSameAsFullParse(realistic(content: #"[{"type":"text","text":"caf\u00e9 — ✓ 日本語"}]"#))
        assertSameAsFullParse(realistic(content: "[]"))
    }

    func testReadsTheSubagentFlag() {
        let line = realistic(content: "[]", sidechain: true)
        XCTAssertEqual(TranscriptParser.usageRecord(fromLine: line)?.isSidechain, true)
        assertSameAsFullParse(line)
    }

    func testAnAssistantMessageEmbeddedInAnotherKindOfLineIsNotCounted() {
        // Progress lines can carry a copy of a subagent's message; only real assistant lines count.
        let embedded = #"{"type":"progress","data":{"message":{"model":"m","id":"msg_x","type":"message","role":"assistant","content":[],"usage":{"input_tokens":5,"output_tokens":5}},"type":"assistant"},"timestamp":"2026-12-16T08:00:00.000Z","requestId":"req_x"}"#
        XCTAssertNil(TranscriptParser.usageRecord(fromLine: embedded))
        assertSameAsFullParse(embedded)
    }

    func testFieldsInAnyOrderStillWork() {
        let line = #"{"timestamp":"2026-12-16T08:00:00.000Z","type":"assistant","requestId":"r1","message":{"usage":{"output_tokens":7,"input_tokens":1},"role":"assistant","id":"m1"},"isSidechain":true}"#
        XCTAssertEqual(TranscriptParser.usageRecord(fromLine: line)?.key, "m1:r1")
        assertSameAsFullParse(line)
    }

    func testWhitespaceBetweenTokensDoesNotMatter() throws {
        // Claude Code writes compact JSON today, but nothing promises it always will.
        let spaced = #"{ "isSidechain": false, "message": { "id": "m1", "role": "assistant", "usage": { "input_tokens": 3, "output_tokens": 40, "cache_read_input_tokens": 500 } }, "requestId": "r1", "type": "assistant", "timestamp": "2026-12-16T08:00:00.000Z" }"#
        let record = try XCTUnwrap(TranscriptParser.usageRecord(fromLine: spaced))
        XCTAssertEqual(record.tokens, TokenTotals(input: 3, output: 40, cacheWrite: 0, cacheRead: 500))
        assertSameAsFullParse(spaced)
    }

    func testAnAbsurdTokenCountDoesNotCrash() {
        assertSameAsFullParse(#"{"message":{"id":"m","usage":{"output_tokens":99999999999999999999999999999999,"input_tokens":1}},"requestId":"r","type":"assistant","timestamp":"2026-12-16T08:00:00.000Z"}"#)
    }

    func testANegativeCountIsReadTheSameWayAsAFullParse() {
        assertSameAsFullParse(#"{"message":{"id":"m","usage":{"output_tokens":-5,"input_tokens":1}},"requestId":"r","type":"assistant","timestamp":"2026-12-16T08:00:00.000Z"}"#)
    }

    func testMissingRequestOrMessageIDFallsBackLikeAFullParse() {
        assertSameAsFullParse(#"{"uuid":"u-1","message":{"role":"assistant","usage":{"output_tokens":7}},"type":"assistant","timestamp":"2026-12-16T08:00:00.000Z"}"#)
    }

    func testBrokenLinesAreRejected() {
        for broken in [
            #"{"message":{"id":"m","usage":{"output_tokens":7}},"type":"assistant","timestamp":"2026-12-16T08:00:00.000Z""#,
            #"{"message":{"id":"m","usage":{"output_tokens":7},"type":"assistant","timestamp":"2026-12-16T08:00:00.000Z"}"#,
            #"{"message":{"id":"m","usage":{"output_tokens":"#,
            #"{"message":{"id":"m","usage":{"output_tokens":7}},"type":"assistant","timestamp":"not a date"}"#,
        ] {
            XCTAssertNil(TranscriptParser.usageRecord(fromLine: broken), broken)
        }
    }

    func testManyAssistantMessagesAreReadQuickly() throws {
        // Real days hold tens of thousands of assistant messages, each several kilobytes.
        let text = String(repeating: "lorem ipsum {dolor} \\\"sit\\\" amet ", count: 150)
        let line = Data((realistic(content: #"[{"type":"text","text":"\#(text)"}]"#) + "\n").utf8)
        var lines = 0
        let started = Date()
        for _ in 0..<12_000 where TranscriptParser.usageRecord(fromLineData: line.dropLast()) != nil { lines += 1 }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(lines, 12_000)
        XCTAssertLessThan(elapsed, 1.5 * Speed.allowance, "reading \(12_000 * line.count / 1_000_000) MB of assistant messages took \(elapsed)s")
    }
}

final class UsageLedgerTests: XCTestCase {
    private func record(_ id: String, _ iso: String, output: Int = 100, cacheRead: Int = 0, sidechain: Bool = false, file: String? = nil) -> UsageRecord {
        var r = TranscriptParser.usageRecord(fromLine: Transcript.assistant(id: id, at: iso, output: output, cacheRead: cacheRead, sidechain: sidechain))!
        r.file = file
        return r
    }

    private let dayStart = Transcript.date("2026-12-16T00:00:00.000Z")
    private let dayEnd = Transcript.date("2026-12-17T00:00:00.000Z")

    func testCountsAMessageOnceEvenThoughItIsLoggedOncePerContentBlock() {
        var ledger = UsageLedger()
        for _ in 0..<3 { ledger.add(record("msg_1", "2026-12-16T08:00:00.000Z", output: 461)) }
        XCTAssertEqual(ledger.total(from: dayStart, to: dayEnd).output, 461)
        XCTAssertEqual(ledger.messageCount(from: dayStart, to: dayEnd), 1)
    }

    func testALaterCopyOfAMessageReplacesTheEarlierOne() {
        var ledger = UsageLedger()
        ledger.add(record("msg_1", "2026-12-16T08:00:00.000Z", output: 10))
        ledger.add(record("msg_1", "2026-12-16T08:00:01.000Z", output: 461))
        XCTAssertEqual(ledger.total(from: dayStart, to: dayEnd).output, 461)
    }

    func testTotalsCoverOnlyTheRequestedPeriod() {
        var ledger = UsageLedger()
        ledger.add(record("yesterday", "2026-12-15T23:59:59.000Z", output: 1_000))
        ledger.add(record("today", "2026-12-16T00:00:00.000Z", output: 5))
        ledger.add(record("tomorrow", "2026-12-17T00:00:00.000Z", output: 70_000))
        XCTAssertEqual(ledger.total(from: dayStart, to: dayEnd).output, 5)
    }

    func testAddsUpAllTokenKinds() {
        var ledger = UsageLedger()
        ledger.add(record("a", "2026-12-16T01:00:00.000Z", output: 100, cacheRead: 1_000))
        ledger.add(record("b", "2026-12-16T02:00:00.000Z", output: 200, cacheRead: 2_000))
        let total = ledger.total(from: dayStart, to: dayEnd)
        XCTAssertEqual(total.output, 300)
        XCTAssertEqual(total.cacheRead, 3_000)
        XCTAssertEqual(total.input, 4)
    }

    func testContextIsTheLatestMainConversationMessageOfThatTranscript() {
        var ledger = UsageLedger()
        ledger.add(record("main1", "2026-12-16T08:00:00.000Z", output: 100, cacheRead: 50_000, file: "/t/s1.jsonl"))
        ledger.add(record("main2", "2026-12-16T08:05:00.000Z", output: 200, cacheRead: 90_000, file: "/t/s1.jsonl"))
        ledger.add(record("sub", "2026-12-16T08:06:00.000Z", output: 5, cacheRead: 1_000, sidechain: true, file: "/t/s1.jsonl"))
        ledger.add(record("other", "2026-12-16T08:07:00.000Z", output: 7, cacheRead: 7, file: "/t/s2.jsonl"))
        XCTAssertEqual(ledger.contextTokens(forTranscript: "/t/s1.jsonl"), 2 + 200 + 90_000)
        XCTAssertNil(ledger.contextTokens(forTranscript: "/t/unknown.jsonl"))
    }

    func testAnOlderMessageArrivingLateDoesNotRewindTheContext() {
        var ledger = UsageLedger()
        ledger.add(record("new", "2026-12-16T08:05:00.000Z", cacheRead: 90_000, file: "/t/s1.jsonl"))
        ledger.add(record("old", "2026-12-16T08:00:00.000Z", cacheRead: 10_000, file: "/t/s1.jsonl"))
        XCTAssertEqual(ledger.contextTokens(forTranscript: "/t/s1.jsonl"), 2 + 100 + 90_000)
    }

    func testPruningForgetsOldMessages() {
        var ledger = UsageLedger()
        ledger.add(record("old", "2026-12-14T08:00:00.000Z"))
        ledger.add(record("new", "2026-12-16T08:00:00.000Z"))
        ledger.prune(before: dayStart)
        XCTAssertEqual(ledger.messageCount(from: .distantPast, to: .distantFuture), 1)
    }
}

final class TranscriptScannerTests: XCTestCase {
    private var root: URL!
    private let longAgo = Date(timeIntervalSince1970: 0)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ctb-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func write(_ relative: String, _ lines: [String], terminated: Bool = true) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + (terminated ? "\n" : "")).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func append(_ url: URL, _ text: String) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(text.data(using: .utf8)!)
    }

    func testFindsTranscriptsInProjectAndSubagentFolders() throws {
        try write("proj-a/s1.jsonl", [Transcript.user, Transcript.assistant(id: "a", at: "2026-12-16T08:00:00.000Z")])
        try write("proj-a/s1/subagents/agent-x.jsonl", [Transcript.assistant(id: "b", at: "2026-12-16T08:01:00.000Z", sidechain: true)])
        try write("proj-b/s2.jsonl", [Transcript.assistant(id: "c", at: "2026-12-16T08:02:00.000Z")])
        let records = TranscriptScanner(projectsDirectory: root).scan(modifiedSince: longAgo)
        XCTAssertEqual(Set(records.map(\.key)), ["a:req_a", "b:req_b", "c:req_c"])
    }

    func testRecordsRememberWhichTranscriptTheyCameFrom() throws {
        let url = try write("proj/s1.jsonl", [Transcript.assistant(id: "a", at: "2026-12-16T08:00:00.000Z")])
        let records = TranscriptScanner(projectsDirectory: root).scan(modifiedSince: longAgo)
        XCTAssertEqual(records.first?.file.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, url.resolvingSymlinksInPath().path)
    }

    func testASecondScanOnlyReturnsWhatWasAppended() throws {
        let url = try write("proj/s1.jsonl", [Transcript.assistant(id: "a", at: "2026-12-16T08:00:00.000Z")])
        let scanner = TranscriptScanner(projectsDirectory: root)
        XCTAssertEqual(scanner.scan(modifiedSince: longAgo).count, 1)
        XCTAssertEqual(scanner.scan(modifiedSince: longAgo).count, 0)
        try append(url, Transcript.assistant(id: "b", at: "2026-12-16T08:01:00.000Z") + "\n")
        XCTAssertEqual(scanner.scan(modifiedSince: longAgo).map(\.key), ["b:req_b"])
    }

    func testAHalfWrittenLineIsPickedUpOnceItIsComplete() throws {
        let full = Transcript.assistant(id: "b", at: "2026-12-16T08:01:00.000Z")
        let cut = full.index(full.startIndex, offsetBy: full.count / 2)
        let url = try write("proj/s1.jsonl", [Transcript.assistant(id: "a", at: "2026-12-16T08:00:00.000Z"), String(full[..<cut])], terminated: false)
        let scanner = TranscriptScanner(projectsDirectory: root)
        XCTAssertEqual(scanner.scan(modifiedSince: longAgo).map(\.key), ["a:req_a"])
        try append(url, String(full[cut...]) + "\n")
        XCTAssertEqual(scanner.scan(modifiedSince: longAgo).map(\.key), ["b:req_b"])
    }

    func testSkipsTranscriptsNotTouchedSinceTheCutoff() throws {
        let url = try write("proj/old.jsonl", [Transcript.assistant(id: "old", at: "2026-12-01T08:00:00.000Z")])
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10 * 86_400)], ofItemAtPath: url.path)
        try write("proj/new.jsonl", [Transcript.assistant(id: "new", at: "2026-12-16T08:00:00.000Z")])
        let records = TranscriptScanner(projectsDirectory: root).scan(modifiedSince: Date(timeIntervalSinceNow: -86_400))
        XCTAssertEqual(records.map(\.key), ["new:req_new"])
    }

    func testAReplacedShorterFileIsReadAgainFromTheStart() throws {
        let url = try write("proj/s1.jsonl", [Transcript.assistant(id: "a", at: "2026-12-16T08:00:00.000Z"), Transcript.assistant(id: "b", at: "2026-12-16T08:01:00.000Z")])
        let scanner = TranscriptScanner(projectsDirectory: root)
        XCTAssertEqual(scanner.scan(modifiedSince: longAgo).count, 2)
        try (Transcript.assistant(id: "c", at: "2026-12-16T08:02:00.000Z") + "\n").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(scanner.scan(modifiedSince: longAgo).map(\.key), ["c:req_c"])
    }

    func testIgnoresFilesThatAreNotTranscripts() throws {
        try write("proj/notes.txt", [Transcript.assistant(id: "a", at: "2026-12-16T08:00:00.000Z")])
        try write("proj/s1/custom-title.json", [#"{"title":"x"}"#])
        XCTAssertTrue(TranscriptScanner(projectsDirectory: root).scan(modifiedSince: longAgo).isEmpty)
    }

    func testContextIsFoundWhenTheTranscriptIsReachedThroughASymlink() throws {
        // Claude Code reports a transcript by one path; walking the folder can yield another
        // (a symlinked ~/.claude, or /tmp versus /private/tmp). Both must mean the same session.
        try write("real/proj/s1.jsonl", [Transcript.assistant(id: "a", at: "2026-12-16T08:00:00.000Z", output: 100, cacheRead: 50_000)])
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("real"))
        var ledger = UsageLedger()
        for record in TranscriptScanner(projectsDirectory: root.appendingPathComponent("real")).scan(modifiedSince: longAgo) {
            ledger.add(record)
        }
        XCTAssertEqual(ledger.contextTokens(forTranscript: link.appendingPathComponent("proj/s1.jsonl").path), 2 + 100 + 50_000)
    }

    func testALargeTranscriptIsScannedQuickly() throws {
        // A day of real transcripts is hundreds of megabytes, almost all of it lines that carry
        // no usage (tool results, request bodies). Skipping those has to be cheap.
        let filler = #"{"type":"user","message":{"role":"user","content":"\#(String(repeating: "x", count: 2_000))"},"timestamp":"2026-12-16T08:00:00.000Z"}"# + "\n"
        var data = Data()
        data.reserveCapacity(121_000_000)
        let block = Data(String(repeating: filler, count: 1_000).utf8)
        for _ in 0..<60 { data.append(block) }
        data.append(Data((Transcript.assistant(id: "needle", at: "2026-12-16T08:00:00.000Z") + "\n").utf8))
        let url = root.appendingPathComponent("proj/big.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)

        let started = Date()
        let records = TranscriptScanner(projectsDirectory: root).scan(modifiedSince: longAgo)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(records.map(\.key), ["needle:req_needle"])
        XCTAssertLessThan(elapsed, 1.2 * Speed.allowance, "scanning \(data.count / 1_000_000) MB took \(elapsed)s")
    }

    func testMissingProjectsFolderIsNotAnError() {
        let scanner = TranscriptScanner(projectsDirectory: root.appendingPathComponent("nope"))
        XCTAssertTrue(scanner.scan(modifiedSince: longAgo).isEmpty)
    }
}

final class PlanUsageTests: XCTestCase {
    private let now = Transcript.date("2026-12-16T08:20:00.000Z")
    /// The exact shape Claude's own usage tool returns in a desktop session.
    private let report = #"""
    {"plan":{"status":"ok","plan":"Team","windows":[
      {"label":"5-hour limit","percentUsed":12,"resetsAt":"2026-12-16T13:20:00.393Z","resetsIn":"4h 59m"},
      {"label":"Weekly · all models","percentUsed":18,"resetsAt":"2026-12-16T20:00:00.393Z","resetsIn":"11h 39m"},
      {"label":"Weekly · Fable","percentUsed":26,"resetsAt":"2026-12-16T20:00:00.393Z","resetsIn":"11h 39m"}],
      "extraUsage":{"enabled":false,"currency":"USD"}},
     "context":{"session":"self","status":"ok","tokensUsed":141366,"contextWindow":1000000,"percentUsed":14}}
    """#

    func testReadsTheUsageToolReport() throws {
        let plan = try XCTUnwrap(PlanUsage(usageReport: JSONValue.parse(report)!, now: now))
        XCTAssertEqual(plan.plan, "Team")
        XCTAssertEqual(plan.windows.map(\.label), ["5-hour limit", "Weekly · all models", "Weekly · Fable"])
        XCTAssertEqual(plan.session?.percentUsed, 12)
        XCTAssertEqual(plan.session?.resetsAt, Transcript.date("2026-12-16T13:20:00.393Z"))
        XCTAssertEqual(plan.weekly?.percentUsed, 18)
        XCTAssertEqual(plan.asOf, now)
    }

    func testAcceptsJustThePlanPartOfTheReport() throws {
        let inner = JSONValue.parse(report)!["plan"]!
        let plan = try XCTUnwrap(PlanUsage(usageReport: inner, now: now))
        XCTAssertEqual(plan.plan, "Team")
        XCTAssertEqual(plan.windows.count, 3)
    }

    func testRejectsAReportWithNoLimitsInIt() {
        XCTAssertNil(PlanUsage(usageReport: JSONValue.parse(#"{"plan":{"status":"unavailable","note":"try later"}}"#)!, now: now))
        XCTAssertNil(PlanUsage(usageReport: JSONValue.parse(#"{"plan":{"status":"ok","windows":[]}}"#)!, now: now))
        XCTAssertNil(PlanUsage(usageReport: .string("12%"), now: now))
    }

    func testSkipsWindowsWithoutALabelOrPercentage() throws {
        let plan = try XCTUnwrap(PlanUsage(usageReport: JSONValue.parse(#"{"windows":[{"label":"5-hour limit","percentUsed":40},{"label":"Broken"},{"percentUsed":3}]}"#)!, now: now))
        XCTAssertEqual(plan.windows.map(\.label), ["5-hour limit"])
        XCTAssertNil(plan.windows[0].resetsAt)
    }

    func testPercentagesAreKeptWithinRange() throws {
        let plan = try XCTUnwrap(PlanUsage(usageReport: JSONValue.parse(#"{"windows":[{"label":"5-hour limit","percentUsed":140},{"label":"Weekly · all models","percentUsed":-3}]}"#)!, now: now))
        XCTAssertEqual(plan.windows.map(\.percentUsed), [100, 0])
    }

    func testReadsTheStatusLineRateLimits() throws {
        let payload = JSONValue.parse(#"{"session_id":"s","rate_limits":{"five_hour":{"used_percentage":42.5,"resets_at":1797419400},"seven_day":{"used_percentage":17,"resets_at":1797800000}}}"#)!
        let plan = try XCTUnwrap(PlanUsage(statusLine: payload, now: now))
        XCTAssertEqual(plan.session?.percentUsed, 42.5)
        XCTAssertEqual(plan.session?.resetsAt, Date(timeIntervalSince1970: 1_797_419_400))
        XCTAssertEqual(plan.weekly?.percentUsed, 17)
    }

    func testStatusLineWithOnlyOneWindowStillCounts() throws {
        let plan = try XCTUnwrap(PlanUsage(statusLine: JSONValue.parse(#"{"rate_limits":{"seven_day":{"used_percentage":9}}}"#)!, now: now))
        XCTAssertNil(plan.session)
        XCTAssertEqual(plan.weekly?.percentUsed, 9)
    }

    func testStatusLineWithoutRateLimitsHasNoPlanUsage() {
        XCTAssertNil(PlanUsage(statusLine: JSONValue.parse(#"{"session_id":"s","cost":{"total_cost_usd":1.5}}"#)!, now: now))
    }

    func testALimitThatHasResetSinceShowsZero() throws {
        let plan = try XCTUnwrap(PlanUsage(usageReport: JSONValue.parse(report)!, now: now))
        let later = plan.current(at: Transcript.date("2026-12-16T14:00:00.000Z"))
        XCTAssertEqual(later.session?.percentUsed, 0)
        XCTAssertNil(later.session?.resetsAt)
        XCTAssertEqual(later.weekly?.percentUsed, 18, "the weekly limit has not reset yet")
    }

    func testSurvivesBeingSavedAndLoaded() throws {
        let plan = try XCTUnwrap(PlanUsage(usageReport: JSONValue.parse(report)!, now: now))
        XCTAssertEqual(PlanUsage(saved: plan.saved()), plan)
        XCTAssertNil(PlanUsage(saved: Data("garbage".utf8)))
    }
}

final class UsageSummaryTests: XCTestCase {
    private let now = Transcript.date("2026-12-16T08:20:00.000Z")

    private func plan(session: Double, weekly: Double, asOf: Date? = nil) -> PlanUsage {
        PlanUsage(usageReport: JSONValue.parse(#"{"windows":[{"label":"5-hour limit","percentUsed":\#(session)},{"label":"Weekly · all models","percentUsed":\#(weekly)}]}"#)!, now: asOf ?? now)!
    }

    func testShowsContextPlanAndTodaysTokens() {
        let chips = UsageSummary.chips(contextTokens: 141_366, contextWindow: 1_000_000, plan: plan(session: 12, weekly: 18),
                                       today: TokenTotals(input: 100, output: 400_000, cacheWrite: 2_000_000, cacheRead: 90_000_000), now: now)
        XCTAssertEqual(chips.map(\.label), ["ctx", "5h", "wk", "today"])
        XCTAssertEqual(chips.map(\.value), ["14%", "12%", "18%", "2.4M"])
        XCTAssertEqual(chips.map(\.level), [.normal, .normal, .normal, .normal])
    }

    func testHighUsageIsFlagged() {
        let chips = UsageSummary.chips(contextTokens: 190_000, contextWindow: 200_000, plan: plan(session: 80, weekly: 50), today: TokenTotals(), now: now)
        XCTAssertEqual(chips[0].level, .critical)
        XCTAssertEqual(chips[1].level, .warning)
        XCTAssertEqual(chips[2].level, .normal)
    }

    func testWithoutPlanDataItInvitesASync() {
        let chips = UsageSummary.chips(contextTokens: nil, contextWindow: nil, plan: nil, today: TokenTotals(input: 0, output: 950, cacheWrite: 0, cacheRead: 0), now: now)
        XCTAssertEqual(chips.map(\.label), ["plan", "today"])
        XCTAssertEqual(chips[0].value, "sync")
        XCTAssertEqual(chips[0].level, .stale)
        XCTAssertEqual(chips[1].value, "950")
    }

    func testOldPlanFiguresAreMarkedStale() {
        let old = plan(session: 12, weekly: 18, asOf: now.addingTimeInterval(-7 * 3_600))
        let chips = UsageSummary.chips(contextTokens: nil, contextWindow: nil, plan: old, today: TokenTotals(), now: now)
        XCTAssertEqual(chips.first { $0.label == "5h" }?.level, .stale)
        XCTAssertEqual(chips.first { $0.label == "wk" }?.level, .stale)
    }

    func testContextNeedsBothNumbers() {
        let chips = UsageSummary.chips(contextTokens: 5_000, contextWindow: nil, plan: plan(session: 1, weekly: 1), today: TokenTotals(), now: now)
        XCTAssertFalse(chips.contains { $0.label == "ctx" })
    }
}
