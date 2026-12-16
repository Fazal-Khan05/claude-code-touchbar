import XCTest
@testable import TouchBarCore

final class ActivityStoreTests: XCTestCase {
    private let t0 = Hook.t0
    private var store = ActivityStore()

    override func setUp() { store = ActivityStore() }

    func testPromptStartsATurn() {
        store.apply(Hook.prompt(), at: t0)
        let s = store.focused
        XCTAssertEqual(s?.phase, .thinking)
        XCTAssertEqual(s?.headline, "Thinking")
        XCTAssertEqual(s?.project, "webshop")
        XCTAssertEqual(s?.turnStartedAt, t0)
        XCTAssertEqual(s?.toolCount, 0)
    }

    func testToolUseShowsWhatClaudeIsDoing() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("Bash", #"{"command":"npm test","description":"Run tests"}"#), at: t0 + 2)
        let s = store.focused
        XCTAssertEqual(s?.phase, .tool)
        XCTAssertEqual(s?.headline, "Running")
        XCTAssertEqual(s?.detail, "Run tests")
        XCTAssertEqual(s?.symbol, "terminal")
        XCTAssertEqual(s?.toolCount, 1)
        XCTAssertEqual(s?.turnStartedAt, t0)
    }

    func testFinishingAToolReturnsToThinking() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("Read", #"{"file_path":"/a/x.swift"}"#), at: t0 + 1)
        store.apply(Hook.post("Read", #"{"file_path":"/a/x.swift"}"#), at: t0 + 2)
        XCTAssertEqual(store.focused?.phase, .thinking)
        XCTAssertEqual(store.focused?.headline, "Thinking")
        XCTAssertEqual(store.focused?.detail, "")
    }

    func testParallelToolsKeepShowingTheOneStillRunning() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("Read", #"{"file_path":"/a/x.swift"}"#, id: "a"), at: t0 + 1)
        store.apply(Hook.pre("Grep", #"{"pattern":"TODO"}"#, id: "b"), at: t0 + 1)
        store.apply(Hook.post("Grep", #"{"pattern":"TODO"}"#, id: "b"), at: t0 + 2)
        XCTAssertEqual(store.focused?.phase, .tool)
        XCTAssertEqual(store.focused?.detail, "x.swift")
        store.apply(Hook.post("Read", #"{"file_path":"/a/x.swift"}"#, id: "a"), at: t0 + 3)
        XCTAssertEqual(store.focused?.phase, .thinking)
        XCTAssertEqual(store.focused?.toolCount, 2)
    }

    func testStopReportsDurationAndToolCount() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("Read", id: "a"), at: t0 + 1)
        store.apply(Hook.post("Read", id: "a"), at: t0 + 2)
        store.apply(Hook.pre("Edit", id: "b"), at: t0 + 3)
        store.apply(Hook.post("Edit", id: "b"), at: t0 + 4)
        store.apply(Hook.event("Stop"), at: t0 + 134)
        XCTAssertEqual(store.focused?.phase, .done)
        XCTAssertEqual(store.focused?.headline, "Done")
        XCTAssertEqual(store.focused?.detail, "2m 14s · 2 tools")
        XCTAssertEqual(store.focused?.turnEndedAt, t0 + 134)
    }

    func testStopSummaryHandlesOneAndZeroTools() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("Stop"), at: t0 + 5)
        XCTAssertEqual(store.focused?.detail, "5s")
        store.apply(Hook.prompt(), at: t0 + 10)
        store.apply(Hook.pre("Read"), at: t0 + 11)
        store.apply(Hook.post("Read"), at: t0 + 12)
        store.apply(Hook.event("Stop"), at: t0 + 15)
        XCTAssertEqual(store.focused?.detail, "5s · 1 tool")
    }

    func testANewPromptResetsTheToolCount() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("Read"), at: t0 + 1)
        store.apply(Hook.post("Read"), at: t0 + 2)
        store.apply(Hook.event("Stop"), at: t0 + 3)
        store.apply(Hook.prompt(), at: t0 + 60)
        XCTAssertEqual(store.focused?.toolCount, 0)
        XCTAssertEqual(store.focused?.turnStartedAt, t0 + 60)
        XCTAssertNil(store.focused?.turnEndedAt)
    }

    func testToolUseSeenMidTurnStillStartsATimer() {
        // The app can be launched while Claude is already working, so no prompt event was seen.
        store.apply(Hook.pre("Bash", #"{"command":"make"}"#), at: t0 + 7)
        XCTAssertEqual(store.focused?.phase, .tool)
        XCTAssertEqual(store.focused?.turnStartedAt, t0 + 7)
    }

    func testPermissionRequestMarksTheSessionAsWaiting() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("Bash", #"{"command":"rm -rf build"}"#), at: t0 + 1)
        store.apply(Hook.permission("Bash", #"{"command":"rm -rf build"}"#), at: t0 + 1)
        XCTAssertEqual(store.focused?.phase, .waitingPermission)
        XCTAssertEqual(store.focused?.headline, "Needs permission")
        XCTAssertEqual(store.focused?.detail, "rm -rf build")
    }

    func testFinishedToolClearsTheWaitingState() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("Bash", #"{"command":"rm -rf build"}"#), at: t0 + 1)
        store.apply(Hook.permission("Bash", #"{"command":"rm -rf build"}"#), at: t0 + 1)
        store.apply(Hook.post("Bash", #"{"command":"rm -rf build"}"#), at: t0 + 9)
        XCTAssertEqual(store.focused?.phase, .thinking)
    }

    func testAnsweringThePermissionShowsTheToolAgain() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("Bash", #"{"command":"make all","description":"Build everything"}"#), at: t0 + 1)
        store.apply(Hook.permission("Bash", #"{"command":"make all"}"#), at: t0 + 1)
        store.permissionAnswered(sessionID: "s1", at: t0 + 4)
        XCTAssertEqual(store.focused?.phase, .tool)
        XCTAssertEqual(store.focused?.detail, "Build everything")
    }

    func testToolResultOvertakingItsStartDoesNotLeaveAStuckTool() {
        // Hooks run in the background, so for a fast tool "finished" can arrive before "started".
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.post("Read", #"{"file_path":"/a/x.swift"}"#, id: "a"), at: t0 + 1)
        store.apply(Hook.pre("Read", #"{"file_path":"/a/x.swift"}"#, id: "a"), at: t0 + 1)
        XCTAssertEqual(store.focused?.phase, .thinking)
        XCTAssertEqual(store.focused?.toolCount, 1)
    }

    func testQuestionAskedMidTurnOutranksAWorkingSession() {
        store.apply(Hook.prompt(session: "busy"), at: t0 + 30)
        store.apply(Hook.prompt(session: "asker"), at: t0)
        store.apply(Hook.pre("AskUserQuestion", #"{"questions":[{"question":"Which?","options":[{"label":"A"},{"label":"B"}]}]}"#, session: "asker"), at: t0 + 1)
        XCTAssertEqual(store.focused?.sessionID, "asker")
    }

    func testIdleReminderDoesNotOutrankAWorkingSession() {
        store.apply(Hook.prompt(session: "busy"), at: t0)
        store.apply(Hook.prompt(session: "finished"), at: t0)
        store.apply(Hook.event("Stop", session: "finished"), at: t0 + 5)
        store.apply(Hook.event("Notification", session: "finished", #""message":"Claude is waiting for your input","notification_type":"idle_prompt""#), at: t0 + 65)
        XCTAssertEqual(store.focused?.sessionID, "busy")
    }

    func testPermissionNotificationAlsoMarksWaiting() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("Notification", #""message":"Claude needs your permission to use Bash","notification_type":"permission_prompt""#), at: t0 + 6)
        XCTAssertEqual(store.focused?.phase, .waitingPermission)
    }

    func testIdleNotificationMeansWaitingForTheUser() {
        store.apply(Hook.event("Notification", #""message":"Claude is waiting for your input","notification_type":"idle_prompt""#), at: t0)
        XCTAssertEqual(store.focused?.phase, .waitingInput)
        XCTAssertEqual(store.focused?.headline, "Waiting for you")
    }

    func testAskingAQuestionMeansWaitingForTheUser() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.pre("AskUserQuestion", #"{"questions":[{"question":"Public or private?","options":[{"label":"Public"},{"label":"Private"}]}]}"#), at: t0 + 1)
        XCTAssertEqual(store.focused?.phase, .waitingInput)
        XCTAssertEqual(store.focused?.headline, "Asking you")
        XCTAssertEqual(store.focused?.detail, "Public or private?")
    }

    func testCompactionIsShown() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("PreCompact"), at: t0 + 1)
        XCTAssertEqual(store.focused?.phase, .compacting)
        XCTAssertEqual(store.focused?.headline, "Compacting")
        store.apply(Hook.event("PostCompact"), at: t0 + 30)
        XCTAssertEqual(store.focused?.phase, .thinking)
    }

    func testFailedTurnIsShownAsStopped() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("StopFailure"), at: t0 + 3)
        XCTAssertEqual(store.focused?.phase, .error)
        XCTAssertEqual(store.focused?.headline, "Stopped")
    }

    func testSubagentFinishingDoesNotEndTheTurn() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("SubagentStop"), at: t0 + 5)
        XCTAssertEqual(store.focused?.phase, .thinking)
    }

    func testSessionEndForgetsTheSession() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("SessionEnd"), at: t0 + 1)
        XCTAssertNil(store.focused)
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testNewSessionStartsReady() {
        store.apply(Hook.event("SessionStart"), at: t0)
        XCTAssertEqual(store.focused?.phase, .idle)
        XCTAssertEqual(store.focused?.headline, "Ready")
    }

    func testSessionStartDoesNotInterruptAWorkingSession() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("SessionStart"), at: t0 + 1)
        XCTAssertEqual(store.focused?.phase, .thinking)
    }

    func testFocusPrefersPermissionThenWorkingThenMostRecent() {
        store.apply(Hook.prompt(session: "done"), at: t0)
        store.apply(Hook.event("Stop", session: "done"), at: t0 + 50)
        store.apply(Hook.prompt(session: "working"), at: t0 + 10)
        XCTAssertEqual(store.focused?.sessionID, "working", "a working session beats a more recently finished one")

        store.apply(Hook.prompt(session: "asking"), at: t0 + 5)
        store.apply(Hook.permission("Bash", #"{"command":"ls"}"#, session: "asking"), at: t0 + 6)
        XCTAssertEqual(store.focused?.sessionID, "asking", "a session waiting on the user beats a working one")

        store.apply(Hook.prompt(session: "working2"), at: t0 + 20)
        store.apply(Hook.post("Bash", #"{"command":"ls"}"#, session: "asking"), at: t0 + 7)
        XCTAssertEqual(store.focused?.sessionID, "working2", "among working sessions the most recently active wins")
    }

    func testWorkingCountCountsOnlyBusySessions() {
        store.apply(Hook.prompt(session: "a"), at: t0)
        store.apply(Hook.prompt(session: "b"), at: t0)
        store.apply(Hook.event("Stop", session: "b"), at: t0 + 1)
        store.apply(Hook.event("SessionStart", session: "c"), at: t0)
        XCTAssertEqual(store.workingCount, 1)
        XCTAssertTrue(store.anyWorking)
    }

    func testDoneFadesToReadyAfterAWhile() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("Stop"), at: t0 + 10)
        store.expire(at: t0 + 10 + 60)
        XCTAssertEqual(store.focused?.phase, .done)
        store.expire(at: t0 + 10 + 121)
        XCTAssertEqual(store.focused?.phase, .idle)
        XCTAssertEqual(store.focused?.headline, "Ready")
        XCTAssertEqual(store.focused?.detail, "")
    }

    func testSilentThinkingSessionGoesStale() {
        // If Claude Code is killed mid-turn no Stop event arrives; don't show "Thinking" forever.
        store.apply(Hook.prompt(), at: t0)
        store.expire(at: t0 + 14 * 60)
        XCTAssertEqual(store.focused?.phase, .thinking)
        store.expire(at: t0 + 16 * 60)
        XCTAssertEqual(store.focused?.phase, .idle)
    }

    func testLongRunningToolIsGivenMoreTime() {
        store.apply(Hook.pre("Bash", #"{"command":"make all"}"#), at: t0)
        store.expire(at: t0 + 16 * 60)
        XCTAssertEqual(store.focused?.phase, .tool)
        store.expire(at: t0 + 61 * 60)
        XCTAssertEqual(store.focused?.phase, .idle)
    }

    func testLongIdleSessionsAreForgotten() {
        store.apply(Hook.event("SessionStart"), at: t0)
        store.expire(at: t0 + 11 * 3600)
        XCTAssertEqual(store.sessions.count, 1)
        store.expire(at: t0 + 13 * 3600)
        XCTAssertTrue(store.sessions.isEmpty)
    }

    func testRemembersTranscriptAndContextWindow() {
        store.apply(Hook.prompt(), at: t0)
        XCTAssertEqual(store.focused?.transcriptPath, "/t/s1.jsonl")
        XCTAssertEqual(store.focused?.contextWindowSize, 1_000_000)
        XCTAssertEqual(store.focused?.model, "claude-fable-5-2")
    }

    func testUnknownEventsOnlyRefreshLastSeen() {
        store.apply(Hook.prompt(), at: t0)
        store.apply(Hook.event("SomethingNew"), at: t0 + 9)
        XCTAssertEqual(store.focused?.phase, .thinking)
        XCTAssertEqual(store.focused?.lastEventAt, t0 + 9)
    }
}
