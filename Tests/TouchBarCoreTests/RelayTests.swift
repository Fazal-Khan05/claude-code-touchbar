import XCTest
@testable import TouchBarCore

/// A stand-in for the app: accepts connections on a socket and answers each line with `reply`.
///
/// The accept loop owns the listening socket and is the only thing that closes it, and `stop()`
/// waits for the loop to finish. Closing the socket from another thread would let its descriptor
/// number be reused by the next test's server while this loop was still accepting on it, so one
/// test's fake app could answer another test's request.
final class FakeApp {
    let path: String
    private let listener: Int32
    private let queue = DispatchQueue(label: "fake-app")
    private let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var lines: [String] = []
    private var stopping = false
    private var stopped = false

    /// `reply` returns the line to send back, or nil to hang up without replying.
    /// Return `FakeApp.silent` to keep the connection open and say nothing.
    static let silent = "\u{0}silent"

    init(reply: @escaping (String) -> String?) {
        path = "/tmp/ctb-test-\(UUID().uuidString.prefix(8)).sock"
        listener = UnixSocket.listen(path: path)!
        queue.async { [self] in
            var open: [Int32] = []
            while let client = UnixSocket.accept(listener) {
                if isStopping {
                    UnixSocket.close(client)
                    break
                }
                guard let line = UnixSocket.readLine(client, timeout: 2) else {
                    UnixSocket.close(client)
                    continue
                }
                lock.lock(); lines.append(line); lock.unlock()
                let answer = reply(line)
                if answer == FakeApp.silent {
                    open.append(client)
                    continue
                }
                if let answer { UnixSocket.writeLine(client, answer) }
                UnixSocket.close(client)
            }
            open.forEach(UnixSocket.close)
            UnixSocket.close(listener)
            finished.signal()
        }
    }

    private var isStopping: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopping
    }

    var received: [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }

    func stop() {
        lock.lock()
        let alreadyStopped = stopped
        stopped = true
        stopping = true
        lock.unlock()
        guard !alreadyStopped else { return }
        // Wake the loop with one last connection so it sees the flag, then wait for it to exit.
        if let wake = UnixSocket.connect(path: path) { UnixSocket.close(wake) }
        finished.wait()
        unlink(path)
    }
}

final class UnixSocketTests: XCTestCase {
    func testALineReachesTheServerAndTheReplyComesBack() throws {
        let app = FakeApp { line in "echo:" + line }
        defer { app.stop() }
        let fd = try XCTUnwrap(UnixSocket.connect(path: app.path))
        defer { UnixSocket.close(fd) }
        XCTAssertTrue(UnixSocket.writeLine(fd, #"{"hello":"world"}"#))
        XCTAssertEqual(UnixSocket.readLine(fd, timeout: 2), #"echo:{"hello":"world"}"#)
    }

    func testLargeLinesArriveWhole() throws {
        let big = String(repeating: "x", count: 300_000)
        let app = FakeApp { line in String(line.count) }
        defer { app.stop() }
        let fd = try XCTUnwrap(UnixSocket.connect(path: app.path))
        defer { UnixSocket.close(fd) }
        XCTAssertTrue(UnixSocket.writeLine(fd, big))
        XCTAssertEqual(UnixSocket.readLine(fd, timeout: 3), "300000")
    }

    func testConnectingWhenNothingListensFails() {
        XCTAssertNil(UnixSocket.connect(path: "/tmp/ctb-test-nobody-\(UUID().uuidString.prefix(8)).sock"))
    }

    func testReadingGivesUpAfterTheTimeout() throws {
        let app = FakeApp { _ in FakeApp.silent }
        defer { app.stop() }
        let fd = try XCTUnwrap(UnixSocket.connect(path: app.path))
        defer { UnixSocket.close(fd) }
        UnixSocket.writeLine(fd, "hi")
        let started = Date()
        XCTAssertNil(UnixSocket.readLine(fd, timeout: 0.3))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testReadingStopsWhenTheOtherSideHangsUp() throws {
        let app = FakeApp { _ in nil }
        defer { app.stop() }
        let fd = try XCTUnwrap(UnixSocket.connect(path: app.path))
        defer { UnixSocket.close(fd) }
        UnixSocket.writeLine(fd, "hi")
        let started = Date()
        XCTAssertNil(UnixSocket.readLine(fd, timeout: 5))
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "a hang-up must not wait out the timeout")
    }

    func testAPathTooLongForASocketIsRejected() {
        XCTAssertNil(UnixSocket.listen(path: "/tmp/" + String(repeating: "a", count: 200) + ".sock"))
        XCTAssertNil(UnixSocket.connect(path: "/tmp/" + String(repeating: "a", count: 200) + ".sock"))
    }

    func testALeftoverSocketFileFromACrashIsReplaced() throws {
        let path = "/tmp/ctb-test-\(UUID().uuidString.prefix(8)).sock"
        let first = try XCTUnwrap(UnixSocket.listen(path: path))
        UnixSocket.close(first) // the file stays behind, as after a crash
        let second = try XCTUnwrap(UnixSocket.listen(path: path))
        UnixSocket.close(second)
        unlink(path)
    }

    func testASecondAppCannotTakeOverALiveSocket() throws {
        let app = FakeApp { _ in nil }
        defer { app.stop() }
        XCTAssertNil(UnixSocket.listen(path: app.path))
    }
}

final class HookPayloadTests: XCTestCase {
    func testDropsToolResults() throws {
        let slim = HookPayload.slimmed(JSONValue.parse(#"{"session_id":"s","hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/a"},"tool_response":{"file":{"content":"lots of text"}}}"#)!)
        XCTAssertNil(slim["tool_response"])
        XCTAssertEqual(slim["tool_input"]?["file_path"]?.string, "/a")
        XCTAssertEqual(slim["session_id"]?.string, "s")
    }

    func testShortensVeryLongToolArguments() throws {
        let content = String(repeating: "a", count: 50_000)
        let slim = HookPayload.slimmed(.object(["session_id": .string("s"), "tool_input": .object(["file_path": .string("/a"), "content": .string(content)])]))
        let shortened = try XCTUnwrap(slim["tool_input"]?["content"]?.string)
        XCTAssertLessThan(shortened.count, 2_100)
        XCTAssertTrue(shortened.hasSuffix("…(+48000 more)"), String(shortened.suffix(30)))
        XCTAssertEqual(slim["tool_input"]?["file_path"]?.string, "/a")
    }

    func testSaysWhenItHadToShortenSomething() {
        let long = JSONValue.object(["session_id": .string("s"), "tool_input": .object(["command": .string(String(repeating: "c", count: 5_000))])])
        XCTAssertEqual(HookPayload.slimmed(long)[HookPayload.shortenedKey], .bool(true))
        let short = JSONValue.object(["session_id": .string("s"), "tool_input": .object(["command": .string("ls")])])
        XCTAssertNil(HookPayload.slimmed(short)[HookPayload.shortenedKey])
    }

    func testTheSameCallAlwaysSlimsToTheSameValue() {
        // The app matches a permission question to its tool result by comparing arguments.
        let input = JSONValue.object(["command": .string(String(repeating: "b", count: 9_000))])
        let request = HookPayload.slimmed(.object(["session_id": .string("s"), "hook_event_name": .string("PermissionRequest"), "tool_input": input]))
        let result = HookPayload.slimmed(.object(["session_id": .string("s"), "hook_event_name": .string("PostToolUse"), "tool_input": input, "tool_response": .string("ok")]))
        XCTAssertEqual(request["tool_input"], result["tool_input"])
    }

    func testLeavesQuestionListsExactlyAsTheyWere() {
        let questions = JSONValue.parse(#"{"questions":[{"question":"Pick?","header":"H","options":[{"label":"A","description":"\#(String(repeating: "d", count: 5_000))"},{"label":"B"}],"multiSelect":false}]}"#)!
        let slim = HookPayload.slimmed(.object(["session_id": .string("s"), "tool_name": .string("AskUserQuestion"), "tool_input": questions]))
        XCTAssertEqual(slim["tool_input"], questions, "the questions are sent back to Claude Code with the answer, so they must not be altered")
    }

    func testLeavesOrdinaryPayloadsUnchanged() {
        let payload = JSONValue.parse(#"{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls","description":"List"}}"#)!
        XCTAssertEqual(HookPayload.slimmed(payload), payload)
    }
}

final class HookRelayTests: XCTestCase {
    private let permission = Data(#"{"session_id":"s1","cwd":"/x","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf build"}}"#.utf8)
    private let toolStart = Data(#"{"session_id":"s1","cwd":"/x","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"},"tool_use_id":"t1"}"#.utf8)

    func testAnOrdinaryEventIsForwardedAndPrintsNothing() throws {
        let app = FakeApp { _ in nil }
        defer { app.stop() }
        let result = HookRelay.relay(input: toolStart, socketPath: app.path, waitForAnswer: 2)
        XCTAssertNil(result.output)
        XCTAssertTrue(result.delivered)
        let deadline = Date().addingTimeInterval(2)
        while app.received.isEmpty, Date() < deadline { usleep(10_000) }
        let message = try XCTUnwrap(ClientMessage(wire: try XCTUnwrap(app.received.first)))
        guard case .hook(let payload) = message else { return XCTFail("expected a hook message") }
        XCTAssertEqual(payload["tool_input"]?["command"]?.string, "ls")
    }

    func testAnOrdinaryEventDoesNotWaitForAReply() {
        let app = FakeApp { _ in FakeApp.silent }
        defer { app.stop() }
        let started = Date()
        _ = HookRelay.relay(input: toolStart, socketPath: app.path, waitForAnswer: 30)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testYesOnTheBarBecomesAnAllowDecisionForClaudeCode() throws {
        let app = FakeApp { _ in HookDecision.allow(updatedInput: nil).wire() }
        defer { app.stop() }
        let result = HookRelay.relay(input: permission, socketPath: app.path, waitForAnswer: 2)
        XCTAssertEqual(result.output, #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
    }

    func testNoOnTheBarBecomesADenyDecision() throws {
        let app = FakeApp { _ in HookDecision.deny(message: "Denied from the Touch Bar").wire() }
        defer { app.stop() }
        let output = try XCTUnwrap(HookRelay.relay(input: permission, socketPath: app.path, waitForAnswer: 2).output)
        XCTAssertEqual(JSONValue.parse(output)?["hookSpecificOutput"]?["decision"]?["behavior"]?.string, "deny")
    }

    // Everything below is the fail-safe: whenever no clear answer arrives, the helper stays
    // silent and Claude Code's own permission dialog decides.

    func testWithTheAppNotRunningItStaysSilent() {
        let result = HookRelay.relay(input: permission, socketPath: "/tmp/ctb-test-nobody-\(UUID().uuidString.prefix(8)).sock", waitForAnswer: 2)
        XCTAssertNil(result.output)
        XCTAssertFalse(result.delivered)
    }

    func testWithNoAnswerInTimeItStaysSilent() {
        let app = FakeApp { _ in FakeApp.silent }
        defer { app.stop() }
        XCTAssertNil(HookRelay.relay(input: permission, socketPath: app.path, waitForAnswer: 0.3).output)
    }

    func testWhenTheAppHangsUpItStaysSilent() {
        let app = FakeApp { _ in nil }
        defer { app.stop() }
        XCTAssertNil(HookRelay.relay(input: permission, socketPath: app.path, waitForAnswer: 5).output)
    }

    func testAGarbledReplyIsNotAnAnswer() {
        for garbage in ["allow", "{}", #"{"decision":"yes"}"#, #"{"hookSpecificOutput":{"decision":{"behavior":"allow"}}}"#] {
            let app = FakeApp { _ in garbage }
            XCTAssertNil(HookRelay.relay(input: permission, socketPath: app.path, waitForAnswer: 2).output, "reply: \(garbage)")
            app.stop()
        }
    }

    func testAnExplicitNoDecisionReplyStaysSilent() {
        let app = FakeApp { _ in HookDecision.none.wire() }
        defer { app.stop() }
        XCTAssertNil(HookRelay.relay(input: permission, socketPath: app.path, waitForAnswer: 2).output)
    }

    func testInputThatIsNotAHookPayloadIsNotForwarded() {
        let app = FakeApp { _ in HookDecision.allow(updatedInput: nil).wire() }
        defer { app.stop() }
        for junk in ["", "not json", "[]", #"{"hook_event_name":"PermissionRequest"}"#] {
            let result = HookRelay.relay(input: Data(junk.utf8), socketPath: app.path, waitForAnswer: 1)
            XCTAssertNil(result.output, junk)
            XCTAssertFalse(result.delivered, junk)
        }
        XCTAssertTrue(app.received.isEmpty)
    }

    func testAnAllowReplyToAnOrdinaryEventIsNeverPrinted() {
        // Only a PermissionRequest may produce a decision, whatever the other side sends.
        let app = FakeApp { _ in HookDecision.allow(updatedInput: nil).wire() }
        defer { app.stop() }
        XCTAssertNil(HookRelay.relay(input: toolStart, socketPath: app.path, waitForAnswer: 2).output)
    }
}

final class StatusLineTextTests: XCTestCase {
    func testShowsModelContextAndPlanLimits() {
        let payload = JSONValue.parse(#"{"session_id":"s","model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},"context_window":{"used_percentage":41.6},"rate_limits":{"five_hour":{"used_percentage":12},"seven_day":{"used_percentage":18.4}}}"#)!
        XCTAssertEqual(StatusLineText.render(payload), "Opus 5.5 · ctx 42% · 5h 12% · wk 18%")
    }

    func testNonsensePercentagesDoNotCrashTheStatusLine() {
        let payload = JSONValue.parse(#"{"session_id":"s","model":{"display_name":"Opus 5.5"},"context_window":{"used_percentage":1e300},"rate_limits":{"five_hour":{"used_percentage":-4e200}}}"#)!
        XCTAssertEqual(StatusLineText.render(payload), "Opus 5.5 · ctx 999% · 5h 0%")
    }

    func testLeavesOutWhatClaudeCodeDidNotSend() {
        XCTAssertEqual(StatusLineText.render(JSONValue.parse(#"{"session_id":"s","model":{"display_name":"Opus 5.5"}}"#)!), "Opus 5.5")
        XCTAssertEqual(StatusLineText.render(JSONValue.parse(#"{"session_id":"s"}"#)!), "Claude")
    }
}

final class SettingsFileTests: XCTestCase {
    private var dir: URL!
    private var file: URL { dir.appendingPathComponent("settings.json") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ctb-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private var backups: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains(".bak") }
    }

    func testChangesAreWrittenAndTheOldFileIsKeptAsABackup() throws {
        let original = #"{"agentPushNotifEnabled":true}"#
        try original.write(to: file, atomically: true, encoding: .utf8)
        let outcome = try SettingsFile.update(at: file) { settings in
            guard case .object(var o) = settings else { return nil }
            o["added"] = .number(1)
            return .object(o)
        }
        XCTAssertEqual(outcome, .changed)
        XCTAssertEqual(JSONValue.parse(try Data(contentsOf: file)), JSONValue.parse(#"{"agentPushNotifEnabled":true,"added":1}"#))
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(backups[0]), encoding: .utf8), original)
    }

    func testTheWrittenFileIsHumanReadable() throws {
        try "{}".write(to: file, atomically: true, encoding: .utf8)
        _ = try SettingsFile.update(at: file) { _ in JSONValue.parse(#"{"a":{"b":1}}"#) }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("\n  "))
    }

    func testAFileThatCannotBeParsedIsLeftAlone() throws {
        let broken = "{ this is not json"
        try broken.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try SettingsFile.update(at: file) { _ in .object([:]) })
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), broken)
        XCTAssertTrue(backups.isEmpty)
    }

    func testAMissingFileIsCreated() throws {
        let outcome = try SettingsFile.update(at: file) { settings in
            XCTAssertEqual(settings, .object([:]))
            return JSONValue.parse(#"{"a":1}"#)
        }
        XCTAssertEqual(outcome, .changed)
        XCTAssertEqual(JSONValue.parse(try Data(contentsOf: file)), JSONValue.parse(#"{"a":1}"#))
        XCTAssertTrue(backups.isEmpty, "there was nothing to back up")
    }

    func testASymlinkedSettingsFileStaysASymlink() throws {
        // People keep settings.json in a dotfiles repo and link it into ~/.claude.
        let real = dir.appendingPathComponent("dotfiles/settings.json")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"a":1}"#.write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        _ = try SettingsFile.update(at: file) { _ in JSONValue.parse(#"{"a":1,"added":true}"#) }
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file.path), real.path, "the link must survive")
        XCTAssertEqual(JSONValue.parse(try Data(contentsOf: real)), JSONValue.parse(#"{"a":1,"added":true}"#))
    }

    func testSettingsThatWouldNotSurviveARewriteAreLeftAlone() throws {
        // This app rewrites the whole file. A number too large to keep exactly would come back
        // changed, so such a file is refused rather than quietly altered.
        let original = #"{"a":1,"big":9007199254740993}"#
        try original.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try SettingsFile.update(at: file) { settings in
            guard case .object(var o) = settings else { return nil }
            o["added"] = .bool(true)
            return .object(o)
        })
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original)
        XCTAssertTrue(backups.isEmpty)
    }

    func testAChangeMadeByAnotherProgramMeanwhileIsNotLost() throws {
        // Claude Code writes this file too. If it changes between our read and our write,
        // start again from the new contents instead of overwriting them.
        try #"{"a":1}"#.write(to: file, atomically: true, encoding: .utf8)
        var calls = 0
        _ = try SettingsFile.update(at: file) { settings in
            calls += 1
            if calls == 1 { try? #"{"a":2}"#.write(to: self.file, atomically: true, encoding: .utf8) }
            guard case .object(var o) = settings else { return nil }
            o["added"] = .bool(true)
            return .object(o)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(JSONValue.parse(try Data(contentsOf: file)), JSONValue.parse(#"{"a":2,"added":true}"#))
    }

    func testNothingIsWrittenWhenNothingChanges() throws {
        try #"{"a":1}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try SettingsFile.update(at: file) { $0 }, .unchanged)
        XCTAssertTrue(backups.isEmpty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"a":1}"#)
    }

    func testARejectedChangeLeavesTheFileAlone() throws {
        try #"{"a":1}"#.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try SettingsFile.update(at: file) { _ in nil })
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), #"{"a":1}"#)
    }
}

final class TapGuardTests: XCTestCase {
    func testTapsLandingJustAsAQuestionAppearsAreIgnored() {
        // The bar can change under a finger that was aiming at something else.
        let shown = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(TapGuard.accepts(tapAt: shown.addingTimeInterval(0.2), shownAt: shown))
        XCTAssertFalse(TapGuard.accepts(tapAt: shown.addingTimeInterval(0.69), shownAt: shown))
        XCTAssertTrue(TapGuard.accepts(tapAt: shown.addingTimeInterval(0.75), shownAt: shown))
    }

    func testATapBeforeAnythingWasShownIsIgnored() {
        XCTAssertFalse(TapGuard.accepts(tapAt: Date(), shownAt: nil))
    }
}

final class UsageDetailTests: XCTestCase {
    private let now = Transcript.date("2026-12-16T08:20:00.000Z")

    func testSpellsOutContextLimitsAndTokens() {
        let plan = PlanUsage(usageReport: JSONValue.parse(#"{"windows":[{"label":"5-hour limit","percentUsed":12,"resetsAt":"2026-12-16T13:19:30.000Z"},{"label":"Weekly · all models","percentUsed":18,"resetsAt":"2026-12-19T10:20:00.000Z"}]}"#)!, now: now)
        let parts = UsageSummary.detail(contextTokens: 141_366, contextWindow: 1_000_000, plan: plan,
                                        today: TokenTotals(input: 1_200, output: 400_000, cacheWrite: 2_000_000, cacheRead: 90_000_000), now: now)
        XCTAssertEqual(parts, [
            "Context 141.4K / 1.0M",
            "5h 12% · resets 4h 59m",
            "Week 18% · resets 3d 2h",
            "Today 2.4M (+90.0M cached)",
        ])
    }

    func testSaysHowOldThePlanFiguresAre() {
        let plan = PlanUsage(usageReport: JSONValue.parse(#"{"windows":[{"label":"5-hour limit","percentUsed":12}]}"#)!, now: now.addingTimeInterval(-7_200))
        let parts = UsageSummary.detail(contextTokens: nil, contextWindow: nil, plan: plan, today: TokenTotals(), now: now)
        XCTAssertEqual(parts, ["5h 12%", "Plan as of 2h 0m ago", "Today 0"])
    }

    func testWithoutPlanDataItSaysHowToGetIt() {
        let parts = UsageSummary.detail(contextTokens: nil, contextWindow: nil, plan: nil, today: TokenTotals(output: 950), now: now)
        XCTAssertEqual(parts, ["Plan limits: run /touchbar-sync", "Today 950"])
    }
}
