import XCTest
@testable import TouchBarCore

final class ToolSummaryTests: XCTestCase {
    private func describe(_ tool: String, _ json: String = "{}") -> ToolDescription {
        ToolSummary.describe(toolName: tool, input: JSONValue.parse(json))
    }

    func testBashPrefersItsHumanDescription() {
        let d = describe("Bash", #"{"command":"npm test -- --watch=false","description":"Run the test suite"}"#)
        XCTAssertEqual(d.verb, "Running")
        XCTAssertEqual(d.detail, "Run the test suite")
    }

    func testBashFallsBackToTheCommandOnOneLine() {
        let d = describe("Bash", #"{"command":"cd app &&\n  npm test"}"#)
        XCTAssertEqual(d.detail, "cd app && npm test")
    }

    func testFileToolsShowOnlyTheFileName() {
        XCTAssertEqual(describe("Read", #"{"file_path":"/Users/me/app/src/main.swift"}"#), ToolDescription(verb: "Reading", detail: "main.swift", symbol: "doc.text"))
        XCTAssertEqual(describe("Edit", #"{"file_path":"/a/b/View.tsx"}"#).verb, "Editing")
        XCTAssertEqual(describe("Edit", #"{"file_path":"/a/b/View.tsx"}"#).detail, "View.tsx")
        XCTAssertEqual(describe("Write", #"{"file_path":"/a/README.md"}"#).verb, "Writing")
        XCTAssertEqual(describe("NotebookEdit", #"{"notebook_path":"/a/lab.ipynb"}"#).detail, "lab.ipynb")
    }

    func testSearchToolsShowThePattern() {
        XCTAssertEqual(describe("Grep", #"{"pattern":"TODO"}"#).verb, "Searching")
        XCTAssertEqual(describe("Grep", #"{"pattern":"TODO"}"#).detail, "TODO")
        XCTAssertEqual(describe("Glob", #"{"pattern":"**/*.swift"}"#).detail, "**/*.swift")
    }

    func testWebToolsShowHostOrQuery() {
        XCTAssertEqual(describe("WebFetch", #"{"url":"https://code.claude.com/docs/en/hooks.md"}"#).detail, "code.claude.com")
        XCTAssertEqual(describe("WebSearch", #"{"query":"swift nstouchbar"}"#).detail, "swift nstouchbar")
    }

    func testAgentAndSkillShowTheirNames() {
        XCTAssertEqual(describe("Agent", #"{"description":"Verify hook facts","prompt":"..."}"#), ToolDescription(verb: "Agent", detail: "Verify hook facts", symbol: "person.2"))
        XCTAssertEqual(describe("Task", #"{"description":"Explore repo"}"#).verb, "Agent")
        XCTAssertEqual(describe("Skill", #"{"skill":"superpowers:brainstorming"}"#).detail, "superpowers:brainstorming")
    }

    func testAskUserQuestionShowsTheQuestion() {
        let d = describe("AskUserQuestion", #"{"questions":[{"question":"Public or private?","header":"Repo","options":[{"label":"Public"},{"label":"Private"}],"multiSelect":false}]}"#)
        XCTAssertEqual(d.verb, "Asking")
        XCTAssertEqual(d.detail, "Public or private?")
    }

    func testMCPToolNamesAreMadeReadable() {
        let d = describe("mcp__ccd_turn__update_plan")
        XCTAssertEqual(d.verb, "Update plan")
        XCTAssertEqual(d.detail, "ccd_turn")
    }

    func testUnknownToolFallsBackToItsName() {
        let d = describe("FutureTool", #"{"x":1}"#)
        XCTAssertEqual(d.verb, "FutureTool")
        XCTAssertEqual(d.detail, "")
    }

    func testMissingInputDoesNotCrash() {
        XCTAssertEqual(ToolSummary.describe(toolName: "Bash", input: nil).verb, "Running")
        XCTAssertEqual(ToolSummary.describe(toolName: "Read", input: nil).detail, "")
    }
}

final class FormatTests: XCTestCase {
    func testTokenCounts() {
        XCTAssertEqual(Format.tokens(0), "0")
        XCTAssertEqual(Format.tokens(950), "950")
        XCTAssertEqual(Format.tokens(1_000), "1.0K")
        XCTAssertEqual(Format.tokens(12_345), "12.3K")
        XCTAssertEqual(Format.tokens(999_949), "999.9K")
        XCTAssertEqual(Format.tokens(1_234_567), "1.2M")
        XCTAssertEqual(Format.tokens(48_000_000), "48.0M")
        XCTAssertEqual(Format.tokens(2_500_000_000), "2.5B")
    }

    func testElapsedTime() {
        XCTAssertEqual(Format.elapsed(0), "0s")
        XCTAssertEqual(Format.elapsed(42.9), "42s")
        XCTAssertEqual(Format.elapsed(134), "2m 14s")
        XCTAssertEqual(Format.elapsed(3_780), "1h 03m")
        XCTAssertEqual(Format.elapsed(-5), "0s")
    }

    func testClockStyleTimer() {
        XCTAssertEqual(Format.clock(5), "0:05")
        XCTAssertEqual(Format.clock(134), "2:14")
        XCTAssertEqual(Format.clock(3_725), "1:02:05")
    }

    func testResetCountdown() {
        XCTAssertEqual(Format.countdown(4 * 3600 + 59 * 60 + 30), "4h 59m")
        XCTAssertEqual(Format.countdown(45 * 60), "45m")
        XCTAssertEqual(Format.countdown(30), "<1m")
        XCTAssertEqual(Format.countdown(3 * 86_400 + 2 * 3600), "3d 2h")
        XCTAssertEqual(Format.countdown(-10), "now")
    }

    func testNonsenseDurationsDoNotCrash() {
        // Reset times arrive as numbers from outside; a wild one must not take the app down.
        for wild in [Double.infinity, -Double.infinity, Double.nan, 1e300, -1e300] {
            _ = Format.elapsed(wild)
            _ = Format.clock(wild)
            _ = Format.countdown(wild)
        }
        XCTAssertEqual(Format.countdown(.nan), "now")
        XCTAssertEqual(Format.elapsed(.nan), "0s")
    }

    func testOneLineCollapsesWhitespace() {
        XCTAssertEqual(Format.oneLine("  a\n\tb   c \n"), "a b c")
    }

    func testMiddleTruncationKeepsBothEnds() {
        XCTAssertEqual(Format.truncateMiddle("short", max: 10), "short")
        XCTAssertEqual(Format.truncateMiddle("abcdefghijklmnopqrstuvwxyz", max: 11), "abcde…vwxyz")
        XCTAssertEqual(Format.truncateMiddle("abcdef", max: 1), "…")
    }

    func testEndTruncation() {
        XCTAssertEqual(Format.truncateEnd("abcdefghij", max: 5), "abcd…")
        XCTAssertEqual(Format.truncateEnd("abc", max: 5), "abc")
    }

    func testProjectNameComesFromTheFolder() {
        XCTAssertEqual(Format.projectName(cwd: "/Users/me/Desktop/webshop"), "webshop")
        XCTAssertEqual(Format.projectName(cwd: "/Users/me/Desktop/webshop/"), "webshop")
        XCTAssertEqual(Format.projectName(cwd: nil), "Claude")
        XCTAssertEqual(Format.projectName(cwd: "/"), "Claude")
    }

    func testProjectNameSeesThroughClaudeWorktrees() {
        XCTAssertEqual(Format.projectName(cwd: "/Users/me/Desktop/webshop/.claude/worktrees/ui-indigo-restyle-60407a"), "webshop")
    }
}
