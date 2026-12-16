import XCTest
@testable import TouchBarCore

final class SettingsInstallerTests: XCTestCase {
    private let helper = "/Users/me/Applications/ClaudeTouchBar.app/Contents/MacOS/ctb"
    private let existing = #"""
    {"enabledPlugins":{"superpowers@claude-plugins-official":true},"agentPushNotifEnabled":true,
     "hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"/usr/local/bin/my-guard"}]}]}}
    """#

    private func commands(_ settings: JSONValue, _ event: String) -> [String] {
        (settings["hooks"]?[event]?.array ?? []).flatMap { ($0["hooks"]?.array ?? []).compactMap { $0["command"]?.string } }
    }

    func testAddsAHookForEveryEventItListensTo() throws {
        let out = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: helper))
        for event in SettingsInstaller.backgroundEvents + ["PermissionRequest"] {
            XCTAssertEqual(commands(out, event).count, 1, event)
            XCTAssertTrue(commands(out, event)[0].contains(helper), event)
        }
    }

    func testOnlyListensToEventsThisClaudeCodeVersionKnows() {
        // An unknown event name could make Claude Code reject the whole settings file.
        let known: Set<String> = ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PostToolBatch", "Notification", "UserPromptSubmit",
                                  "UserPromptExpansion", "SessionStart", "SessionEnd", "Stop", "StopFailure", "SubagentStart", "SubagentStop",
                                  "PreCompact", "PostCompact", "PermissionRequest", "PermissionDenied"]
        XCTAssertTrue(Set(SettingsInstaller.backgroundEvents).isSubset(of: known))
    }

    func testLiveActivityHooksRunInTheBackgroundSoTheyNeverSlowClaudeDown() throws {
        let out = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: helper))
        let hook = try XCTUnwrap(out["hooks"]?["PreToolUse"]?[0]?["hooks"]?[0])
        XCTAssertEqual(hook["async"]?.bool, true)
        XCTAssertEqual(hook["type"]?.string, "command")
    }

    func testThePermissionHookWaitsForAnAnswer() throws {
        let out = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: helper))
        let hook = try XCTUnwrap(out["hooks"]?["PermissionRequest"]?[0]?["hooks"]?[0])
        XCTAssertNil(hook["async"], "a background hook could not return the answer")
        XCTAssertEqual(hook["timeout"]?.int, SettingsInstaller.permissionTimeoutSeconds)
    }

    func testAFailingHelperCanNeverBreakATurn() throws {
        let out = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: helper))
        for event in SettingsInstaller.backgroundEvents + ["PermissionRequest"] {
            XCTAssertTrue(commands(out, event)[0].contains("|| true"), event)
        }
    }

    func testKeepsExistingHooksAndOtherSettings() throws {
        let before = JSONValue.parse(existing)!
        let out = try XCTUnwrap(SettingsInstaller.installed(into: before, helperPath: helper))
        XCTAssertEqual(out["enabledPlugins"], before["enabledPlugins"])
        XCTAssertEqual(out["agentPushNotifEnabled"], .bool(true))
        XCTAssertEqual(commands(out, "PreToolUse").first, "/usr/local/bin/my-guard")
        XCTAssertEqual(commands(out, "PreToolUse").count, 2)
        XCTAssertEqual(out["hooks"]?["PreToolUse"]?[0]?["matcher"]?.string, "Bash")
    }

    func testInstallingTwiceDoesNotDuplicateAnything() throws {
        let once = try XCTUnwrap(SettingsInstaller.installed(into: JSONValue.parse(existing)!, helperPath: helper))
        let twice = try XCTUnwrap(SettingsInstaller.installed(into: once, helperPath: helper))
        XCTAssertEqual(once, twice)
    }

    func testReinstallingFromANewLocationReplacesTheOldPath() throws {
        let old = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: "/old/ctb"))
        let new = try XCTUnwrap(SettingsInstaller.installed(into: old, helperPath: helper))
        XCTAssertEqual(commands(new, "Stop").count, 1)
        XCTAssertFalse(commands(new, "Stop")[0].contains("/old/ctb"))
    }

    func testRemovingRestoresExactlyWhatWasThereBefore() throws {
        let before = JSONValue.parse(existing)!
        let installed = try XCTUnwrap(SettingsInstaller.installed(into: before, helperPath: helper))
        XCTAssertEqual(SettingsInstaller.removed(from: installed), before)
    }

    func testRemovingFromFreshSettingsLeavesNoEmptyLeftovers() throws {
        let installed = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: helper))
        XCTAssertEqual(SettingsInstaller.removed(from: installed), .object([:]))
    }

    func testAddsAStatusLineOnlyWhenThereIsNone() throws {
        let fresh = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: helper))
        XCTAssertTrue(fresh["statusLine"]?["command"]?.string?.contains("statusline") == true)

        let mine = JSONValue.parse(#"{"statusLine":{"type":"command","command":"~/.claude/my-statusline.sh"}}"#)!
        let kept = try XCTUnwrap(SettingsInstaller.installed(into: mine, helperPath: helper))
        XCTAssertEqual(kept["statusLine"], mine["statusLine"])
        XCTAssertEqual(SettingsInstaller.removed(from: kept)["statusLine"], mine["statusLine"])
    }

    func testCanSkipTheStatusLine() throws {
        let out = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: helper, statusLine: false))
        XCTAssertNil(out["statusLine"])
    }

    func testKnowsWhetherItIsInstalled() throws {
        XCTAssertFalse(SettingsInstaller.isInstalled(in: JSONValue.parse(existing)!))
        let out = try XCTUnwrap(SettingsInstaller.installed(into: JSONValue.parse(existing)!, helperPath: helper))
        XCTAssertTrue(SettingsInstaller.isInstalled(in: out))
        XCTAssertFalse(SettingsInstaller.isInstalled(in: SettingsInstaller.removed(from: out)))
    }

    func testHelperPathsAreQuotedForTheShell() throws {
        let out = try XCTUnwrap(SettingsInstaller.installed(into: .object([:]), helperPath: "/Users/o'brien/My Apps/ctb"))
        XCTAssertTrue(commands(out, "Stop")[0].hasPrefix(#"'/Users/o'\''brien/My Apps/ctb' hook"#), commands(out, "Stop")[0])
    }

    func testRefusesSettingsThatAreNotAnObject() {
        XCTAssertNil(SettingsInstaller.installed(into: .array([]), helperPath: helper))
        XCTAssertNil(SettingsInstaller.installed(into: JSONValue.parse(#"{"hooks":"broken"}"#)!, helperPath: helper))
    }
}

final class IPCTests: XCTestCase {
    func testMessagesSurviveTheTripOverTheSocket() {
        let payload = JSONValue.parse(#"{"session_id":"s","hook_event_name":"Stop","text":"a\nb"}"#)!
        for message in [ClientMessage.hook(payload), .statusLine(payload), .plan(payload), .status, .debug(payload)] {
            let wire = message.wire()
            XCTAssertFalse(wire.contains("\n"))
            XCTAssertEqual(ClientMessage(wire: wire), message)
        }
    }

    func testUnknownOrBrokenMessagesAreRejected() {
        XCTAssertNil(ClientMessage(wire: #"{"type":"launch-missiles"}"#))
        XCTAssertNil(ClientMessage(wire: #"{"type":"hook"}"#), "a hook message needs its payload")
        XCTAssertNil(ClientMessage(wire: "hello"))
        XCTAssertNil(ClientMessage(wire: ""))
    }

    func testOnlyPermissionRequestsAndQueriesWaitForAReply() {
        XCTAssertTrue(ClientMessage.hook(JSONValue.parse(#"{"session_id":"s","hook_event_name":"PermissionRequest"}"#)!).expectsReply)
        XCTAssertFalse(ClientMessage.hook(JSONValue.parse(#"{"session_id":"s","hook_event_name":"PreToolUse"}"#)!).expectsReply)
        XCTAssertFalse(ClientMessage.statusLine(.object([:])).expectsReply)
        XCTAssertTrue(ClientMessage.plan(.object([:])).expectsReply)
        XCTAssertTrue(ClientMessage.status.expectsReply)
    }

    func testSocketLivesInTheUsersApplicationSupportFolder() {
        let home = URL(fileURLWithPath: "/Users/me")
        XCTAssertEqual(IPC.socketPath(environment: [:], home: home), "/Users/me/Library/Application Support/ClaudeTouchBar/ctb.sock")
    }

    func testSocketPathCanBeOverriddenForTesting() {
        XCTAssertEqual(IPC.socketPath(environment: ["CTB_SOCKET": "/tmp/x.sock"], home: URL(fileURLWithPath: "/Users/me")), "/tmp/x.sock")
        XCTAssertEqual(IPC.socketPath(environment: ["CTB_SOCKET": ""], home: URL(fileURLWithPath: "/Users/me")), "/Users/me/Library/Application Support/ClaudeTouchBar/ctb.sock")
    }
}

final class BarVisibilityTests: XCTestCase {
    private func show(mode: BarVisibility.Mode = .auto, question: Bool = false, working: Bool = false, justFinished: Bool = false,
                      host: Bool = false, dismissed: Bool = false) -> Bool {
        BarVisibility.shouldShow(mode: mode, hasQuestion: question, working: working, justFinished: justFinished, frontmostIsHost: host, dismissed: dismissed)
    }

    func testAQuestionAlwaysShowsEvenAfterTheBarWasClosed() {
        XCTAssertTrue(show(question: true, dismissed: true))
        XCTAssertTrue(show(mode: .questionsOnly, question: true))
    }

    func testShowsWhileClaudeWorksEvenInAnotherApp() {
        XCTAssertTrue(show(working: true, host: false))
        XCTAssertTrue(show(justFinished: true))
    }

    func testShowsWheneverClaudeIsTheFrontApp() {
        XCTAssertTrue(show(host: true))
    }

    func testStaysOutOfTheWayOtherwise() {
        XCTAssertFalse(show())
    }

    func testClosingTheBarHidesItUntilSomethingNewHappens() {
        XCTAssertFalse(show(working: true, host: true, dismissed: true))
    }

    func testAlwaysModeIgnoresWhatClaudeIsDoing() {
        XCTAssertTrue(show(mode: .always))
        XCTAssertFalse(show(mode: .always, dismissed: true))
    }

    func testQuestionsOnlyModeShowsNothingElse() {
        XCTAssertFalse(show(mode: .questionsOnly, working: true, host: true))
    }

    func testRecognisesTheAppsClaudeCodeRunsIn() {
        XCTAssertTrue(BarVisibility.isClaudeHost("com.anthropic.claudefordesktop"))
        XCTAssertTrue(BarVisibility.isClaudeHost("com.apple.Terminal"))
        XCTAssertTrue(BarVisibility.isClaudeHost("com.googlecode.iterm2"))
        XCTAssertTrue(BarVisibility.isClaudeHost("com.microsoft.VSCode"))
        XCTAssertFalse(BarVisibility.isClaudeHost("com.apple.Safari"))
        XCTAssertFalse(BarVisibility.isClaudeHost(nil))
    }
}
