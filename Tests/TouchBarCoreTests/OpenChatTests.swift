import XCTest
@testable import TouchBarCore

/// The Claude desktop app keeps one JSON file per chat. These are trimmed copies of the fields
/// this app reads, in the shape the app wrote them on 2026-12-17.
enum ChatFile {
    static func json(id: String = "local_505abc25", cli: String, prior: [String] = [], title: String = "Touch Bar Claude integration",
                     focused: Double? = 1_797_487_473_172, archived: Bool = false, cwd: String = "/Users/me/Desktop") -> String {
        let priorList = prior.map { "\"\($0)\"" }.joined(separator: ",")
        let focus = focused.map { String(format: "%.0f", $0) } ?? "null"
        return #"{"recordKind":"ccd","sessionId":"\#(id)","cliSessionId":"\#(cli)","cwd":"\#(cwd)","lastFocusedAt":\#(focus),"createdAt":1797408778730,"lastActivityAt":1797487475296,"model":"claude-opus-5-5","isArchived":\#(archived),"title":"\#(title)","titleSource":"auto","completedTurns":9,"priorCliSessionIds":[\#(priorList)],"sessionSettings":{"x":1}}"#
    }

    static func chat(_ text: String) -> DesktopChat {
        guard let chat = DesktopChat(json: Data(text.utf8)) else { fatalError("bad chat fixture") }
        return chat
    }
}

final class DesktopChatTests: XCTestCase {
    func testReadsAChatFile() throws {
        let chat = try XCTUnwrap(DesktopChat(json: Data(ChatFile.json(cli: "c16e96a5", prior: ["6aeaaf48", "11111111"]).utf8)))
        XCTAssertEqual(chat.id, "local_505abc25")
        XCTAssertEqual(chat.title, "Touch Bar Claude integration")
        XCTAssertEqual(chat.sessionIDs, ["c16e96a5", "6aeaaf48", "11111111"], "a rewound chat keeps answering to its earlier session ids")
        XCTAssertEqual(chat.lastFocusedAt, Date(timeIntervalSince1970: 1_797_487_473.172))
        XCTAssertEqual(chat.cwd, "/Users/me/Desktop")
        XCTAssertFalse(chat.isArchived)
    }

    func testAChatThatWasNeverFocusedHasNoFocusTime() throws {
        XCTAssertNil(try XCTUnwrap(DesktopChat(json: Data(ChatFile.json(cli: "a", focused: nil).utf8))).lastFocusedAt)
    }

    func testFilesThatAreNotChatsAreRejected() {
        XCTAssertNil(DesktopChat(json: Data("not json".utf8)))
        XCTAssertNil(DesktopChat(json: Data(#"{"title":"no session id"}"#.utf8)))
        XCTAssertNil(DesktopChat(json: Data(#"{"cliSessionId":"","title":"empty id"}"#.utf8)))
        XCTAssertNil(DesktopChat(json: Data("[]".utf8)))
    }

    func testAMissingTitleFallsBackToTheFolder() throws {
        let chat = try XCTUnwrap(DesktopChat(json: Data(#"{"cliSessionId":"a","cwd":"/Users/me/Desktop/webshop"}"#.utf8)))
        XCTAssertEqual(chat.title, "webshop")
    }

    func testTheOpenChatIsTheOneFocusedLast() {
        let chats = [
            ChatFile.chat(ChatFile.json(id: "local_a", cli: "a", title: "Older", focused: 1_000)),
            ChatFile.chat(ChatFile.json(id: "local_b", cli: "b", title: "Newest", focused: 3_000)),
            ChatFile.chat(ChatFile.json(id: "local_c", cli: "c", title: "Never", focused: nil)),
        ]
        XCTAssertEqual(DesktopChats.open(in: chats)?.title, "Newest")
    }

    func testAnArchivedChatIsNeverTheOpenOne() {
        let chats = [
            ChatFile.chat(ChatFile.json(id: "local_a", cli: "a", title: "Live", focused: 1_000)),
            ChatFile.chat(ChatFile.json(id: "local_b", cli: "b", title: "Archived", focused: 9_000, archived: true)),
        ]
        XCTAssertEqual(DesktopChats.open(in: chats)?.title, "Live")
    }

    func testNoChatsMeansNoOpenChat() {
        XCTAssertNil(DesktopChats.open(in: []))
        XCTAssertNil(DesktopChats.open(in: [ChatFile.chat(ChatFile.json(cli: "a", focused: nil))]))
    }

    func testFindsTheTitleForASession() {
        let chats = [ChatFile.chat(ChatFile.json(cli: "now", prior: ["before"], title: "Touch Bar"))]
        XCTAssertEqual(DesktopChats.title(forSession: "before", in: chats), "Touch Bar")
        XCTAssertEqual(DesktopChats.title(forSession: "now", in: chats), "Touch Bar")
        XCTAssertNil(DesktopChats.title(forSession: "elsewhere", in: chats))
    }
}

final class DesktopChatScannerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ctb-chats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func write(_ name: String, _ text: String, modified: Date? = nil) throws {
        // The app nests chat files under an organisation and a user folder.
        let url = root.appendingPathComponent("org-1/user-1/\(name)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    func testReadsEveryChatFile() throws {
        try write("local_a.json", ChatFile.json(id: "local_a", cli: "a", title: "One"))
        try write("local_b.json", ChatFile.json(id: "local_b", cli: "b", title: "Two"))
        try write("notes.txt", "ignore me")
        try write("local_broken.json", "{ half")
        XCTAssertEqual(Set(DesktopChatScanner(root: root).scan().map(\.title)), ["One", "Two"])
    }

    func testSeesAChatBeingFocused() throws {
        let scanner = DesktopChatScanner(root: root)
        try write("local_a.json", ChatFile.json(id: "local_a", cli: "a", title: "One", focused: 1_000), modified: Date(timeIntervalSinceNow: -60))
        try write("local_b.json", ChatFile.json(id: "local_b", cli: "b", title: "Two", focused: 2_000), modified: Date(timeIntervalSinceNow: -60))
        XCTAssertEqual(DesktopChats.open(in: scanner.scan())?.title, "Two")
        try write("local_a.json", ChatFile.json(id: "local_a", cli: "a", title: "One", focused: 3_000))
        XCTAssertEqual(DesktopChats.open(in: scanner.scan())?.title, "One")
    }

    func testForgetsADeletedChat() throws {
        let scanner = DesktopChatScanner(root: root)
        try write("local_a.json", ChatFile.json(id: "local_a", cli: "a", title: "One"))
        XCTAssertEqual(scanner.scan().count, 1)
        try FileManager.default.removeItem(at: root.appendingPathComponent("org-1/user-1/local_a.json"))
        XCTAssertTrue(scanner.scan().isEmpty)
    }

    func testAMissingFolderMeansNoChats() {
        XCTAssertTrue(DesktopChatScanner(root: root.appendingPathComponent("nope")).scan().isEmpty)
    }
}

final class CurrentChatTests: XCTestCase {
    private let t0 = Hook.t0
    private var store = ActivityStore()

    override func setUp() { store = ActivityStore() }

    private func chat(_ sessions: [String], title: String = "Touch Bar") -> DesktopChat {
        ChatFile.chat(ChatFile.json(cli: sessions[0], prior: Array(sessions.dropFirst()), title: title))
    }

    func testShowsTheOpenChatEvenWhenAnotherChatIsBusier() {
        store.apply(Hook.prompt(session: "open"), at: t0)
        store.apply(Hook.event("Stop", session: "open"), at: t0 + 5)
        store.apply(Hook.prompt(session: "busy"), at: t0 + 10)
        store.apply(Hook.pre("Bash", #"{"command":"make"}"#, session: "busy"), at: t0 + 11)
        XCTAssertEqual(store.focused?.sessionID, "busy", "without knowing the open chat, the busy one wins")
        XCTAssertEqual(store.current(openChat: chat(["open"]))?.sessionID, "open")
    }

    func testFollowsAChatThroughARewind() {
        store.apply(Hook.prompt(session: "before-rewind"), at: t0)
        XCTAssertEqual(store.current(openChat: chat(["after-rewind", "before-rewind"]))?.sessionID, "before-rewind")
    }

    func testAnOpenChatWithNoActivityYetShowsAsReady() throws {
        store.apply(Hook.prompt(session: "other"), at: t0)
        let current = try XCTUnwrap(store.current(openChat: chat(["quiet"], title: "Webshop redesign")))
        XCTAssertEqual(current.sessionID, "quiet")
        XCTAssertEqual(current.phase, .idle)
        XCTAssertEqual(current.headline, "Ready")
        XCTAssertEqual(current.cwd, "/Users/me/Desktop")
    }

    func testAQuestionFromAnotherChatStillTakesOver() {
        store.apply(Hook.prompt(session: "open"), at: t0)
        store.apply(Hook.prompt(session: "asking"), at: t0)
        store.apply(Hook.permission("Bash", #"{"command":"ls"}"#, session: "asking"), at: t0 + 1)
        XCTAssertEqual(store.current(openChat: chat(["open"]))?.sessionID, "asking")
    }

    func testTheOpenChatsOwnQuestionComesFirst() {
        store.apply(Hook.prompt(session: "other"), at: t0)
        store.apply(Hook.permission("Bash", #"{"command":"ls"}"#, session: "other"), at: t0 + 5)
        store.apply(Hook.prompt(session: "open"), at: t0)
        store.apply(Hook.permission("Bash", #"{"command":"pwd"}"#, session: "open"), at: t0 + 1)
        XCTAssertEqual(store.current(openChat: chat(["open"]))?.sessionID, "open")
    }

    func testWithoutAnOpenChatTheOldRuleApplies() {
        store.apply(Hook.prompt(session: "a"), at: t0)
        XCTAssertEqual(store.current(openChat: nil)?.sessionID, store.focused?.sessionID)
    }

    func testCountsTheOtherChatsThatAreWorking() {
        store.apply(Hook.prompt(session: "open"), at: t0)
        store.apply(Hook.prompt(session: "b"), at: t0)
        store.apply(Hook.prompt(session: "c"), at: t0)
        store.apply(Hook.event("Stop", session: "c"), at: t0 + 1)
        XCTAssertEqual(store.workingCount(excluding: "open"), 1)
        XCTAssertEqual(store.workingCount(excluding: nil), 2)
    }
}

final class LedgerBySessionTests: XCTestCase {
    func testFindsContextBySessionID() {
        var ledger = UsageLedger()
        var record = TranscriptParser.usageRecord(fromLine: Transcript.assistant(id: "m", at: "2026-12-16T08:00:00.000Z", output: 100, cacheRead: 40_000))!
        record.file = "/Users/me/.claude/projects/-Users-me-Desktop/c16e96a5.jsonl"
        ledger.add(record)
        XCTAssertEqual(ledger.contextTokens(forSession: "c16e96a5"), 2 + 100 + 40_000)
        XCTAssertNil(ledger.contextTokens(forSession: "c16e96"), "only a whole file name matches")
        XCTAssertNil(ledger.contextTokens(forSession: "other"))
    }
}

final class MascotTests: XCTestCase {
    /// Measured from the mascot in the Claude app: an 8 by 6 body, two arms, two eyes, four legs.
    private let standing = [
        "..########..",
        "..#o####o#..",
        "############",
        "############",
        "..########..",
        "..########..",
        "..#.#..#.#..",
        "..#.#..#.#..",
    ]

    func testStandingPoseMatchesTheAppsMascot() {
        XCTAssertEqual(Mascot.frames[0], standing)
    }

    func testEveryFrameHasTheSameSize() {
        for frame in Mascot.frames {
            XCTAssertEqual(frame.count, Mascot.rows)
            XCTAssertTrue(frame.allSatisfy { $0.count == Mascot.columns })
        }
    }

    func testWalkingOnlyMovesTheLegs() {
        XCTAssertGreaterThan(Mascot.frames.count, 1)
        for frame in Mascot.frames.dropFirst() {
            XCTAssertEqual(Array(frame.prefix(6)), Array(standing.prefix(6)), "body, arms and eyes stay put")
            XCTAssertNotEqual(frame, standing)
        }
    }

    func testCellsListEveryFilledSquare() {
        let cells = Mascot.cells(frame: 0)
        XCTAssertEqual(cells.filter { $0.isEye }.count, 2)
        XCTAssertEqual(cells.filter { !$0.isEye }.count, standing.joined().filter { $0 == "#" }.count)
        XCTAssertTrue(cells.contains { $0.column == 3 && $0.row == 1 && $0.isEye })
    }

    func testFrameNumbersWrapAround() {
        XCTAssertEqual(Mascot.cells(frame: Mascot.frames.count), Mascot.cells(frame: 0))
        XCTAssertEqual(Mascot.cells(frame: -1), Mascot.cells(frame: Mascot.frames.count - 1))
    }
}
