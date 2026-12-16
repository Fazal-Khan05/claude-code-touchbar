import XCTest
@testable import TouchBarCore

/// Runs the real `ctb` executable the way Claude Code runs a hook: JSON on stdin, decision on stdout.
final class HelperBinaryTests: XCTestCase {
    private var config: URL!
    private let permission = #"{"session_id":"s1","cwd":"/x","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"rm -rf build"}}"#

    override func setUpWithError() throws {
        config = FileManager.default.temporaryDirectory.appendingPathComponent("ctb-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: config) }

    private var helper: URL {
        Bundle(for: HelperBinaryTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("ctb")
    }

    private func run(_ arguments: [String], stdin: String = "", socket: String = "/tmp/ctb-test-nobody.sock") throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = helper
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["CTB_SOCKET"] = socket
        environment["CLAUDE_CONFIG_DIR"] = config.path
        process.environment = environment
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        input.fileHandleForWriting.write(Data(stdin.utf8))
        input.fileHandleForWriting.closeFile()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
    }

    func testHookPrintsTheAnswerTappedOnTheBar() throws {
        let app = FakeApp { _ in HookDecision.allow(updatedInput: nil).wire() }
        defer { app.stop() }
        let result = try run(["hook"], stdin: permission, socket: app.path)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"# + "\n")
    }

    func testHookIsSilentAndSucceedsWhenTheAppIsNotRunning() throws {
        let result = try run(["hook"], stdin: permission)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
    }

    func testHookIsSilentAndSucceedsOnGarbageInput() throws {
        let app = FakeApp { _ in HookDecision.allow(updatedInput: nil).wire() }
        defer { app.stop() }
        let result = try run(["hook"], stdin: "definitely not json", socket: app.path)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
    }

    func testHookForOrdinaryEventsPrintsNothing() throws {
        let app = FakeApp { _ in HookDecision.allow(updatedInput: nil).wire() }
        defer { app.stop() }
        let result = try run(["hook"], stdin: #"{"session_id":"s1","hook_event_name":"Stop"}"#, socket: app.path)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
    }

    func testStatusLinePrintsASummaryAndForwardsTheData() throws {
        let app = FakeApp { _ in nil }
        defer { app.stop() }
        let result = try run(["statusline"], stdin: #"{"session_id":"s","model":{"display_name":"Opus 5.5"},"context_window":{"used_percentage":42},"rate_limits":{"five_hour":{"used_percentage":12}}}"#, socket: app.path)
        XCTAssertEqual(result.stdout, "Opus 5.5 · ctx 42% · 5h 12%\n")
        let deadline = Date().addingTimeInterval(2)
        while app.received.isEmpty, Date() < deadline { usleep(10_000) }
        guard case .statusLine(let payload)? = app.received.first.flatMap(ClientMessage.init(wire:)) else { return XCTFail("status line data was not forwarded") }
        XCTAssertEqual(payload["rate_limits"]?["five_hour"]?["used_percentage"]?.double, 12)
    }

    func testStatusLineStillPrintsWhenTheAppIsNotRunning() throws {
        let result = try run(["statusline"], stdin: #"{"session_id":"s","model":{"display_name":"Opus 5.5"}}"#)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "Opus 5.5\n")
    }

    func testPlanForwardsTheUsageReport() throws {
        let app = FakeApp { _ in #"{"ok":true,"summary":"5h 12% · wk 18%"}"# }
        defer { app.stop() }
        let report = #"{"plan":{"status":"ok","plan":"Team","windows":[{"label":"5-hour limit","percentUsed":12},{"label":"Weekly · all models","percentUsed":18}]}}"#
        let result = try run(["plan"], stdin: "Here is the result:\n" + report + "\n", socket: app.path)
        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertTrue(result.stdout.contains("5h 12% · wk 18%"), result.stdout)
        guard case .plan(let payload)? = app.received.first.flatMap(ClientMessage.init(wire:)) else { return XCTFail("plan was not forwarded") }
        XCTAssertEqual(payload["plan"]?["plan"]?.string, "Team")
    }

    func testPlanRejectsInputWithoutLimits() throws {
        let app = FakeApp { _ in #"{"ok":true}"# }
        defer { app.stop() }
        let result = try run(["plan"], stdin: #"{"note":"nothing here"}"#, socket: app.path)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(app.received.isEmpty)
    }

    func testPlanSaysWhenTheAppIsNotRunning() throws {
        let result = try run(["plan"], stdin: #"{"windows":[{"label":"5-hour limit","percentUsed":12}]}"#)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.stderr.contains("not running"), result.stderr)
    }

    func testInstallAddsHooksPointingAtThisHelperAndUninstallRemovesThem() throws {
        let settings = config.appendingPathComponent("settings.json")
        let original = #"{"enabledPlugins":{"superpowers@claude-plugins-official":true}}"#
        try original.write(to: settings, atomically: true, encoding: .utf8)

        XCTAssertEqual(try run(["install"]).status, 0)
        let installed = try XCTUnwrap(JSONValue.parse(try Data(contentsOf: settings)))
        XCTAssertTrue(SettingsInstaller.isInstalled(in: installed))
        let command = try XCTUnwrap(installed["hooks"]?["PermissionRequest"]?[0]?["hooks"]?[0]?["command"]?.string)
        XCTAssertTrue(command.contains(helper.resolvingSymlinksInPath().path), command)
        XCTAssertEqual(installed["enabledPlugins"], JSONValue.parse(original)?["enabledPlugins"])
        let syncCommand = config.appendingPathComponent("commands/touchbar-sync.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: syncCommand.path))

        XCTAssertEqual(try run(["uninstall"]).status, 0)
        XCTAssertEqual(JSONValue.parse(try Data(contentsOf: settings)), JSONValue.parse(original))
        XCTAssertFalse(FileManager.default.fileExists(atPath: syncCommand.path))
    }

    func testUninstallLeavesACommandFileItDidNotWrite() throws {
        let mine = config.appendingPathComponent("commands/touchbar-sync.md")
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "my own command".write(to: mine, atomically: true, encoding: .utf8)
        XCTAssertEqual(try run(["uninstall"]).status, 0)
        XCTAssertEqual(try String(contentsOf: mine, encoding: .utf8), "my own command")
    }

    func testInstallRefusesToTouchUnreadableSettings() throws {
        let settings = config.appendingPathComponent("settings.json")
        try "{ broken".write(to: settings, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(try run(["install"]).status, 0)
        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8), "{ broken")
    }

    func testUnknownSubcommandFailsWithUsage() throws {
        let result = try run(["frobnicate"])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.stderr.contains("Usage"), result.stderr)
    }
}

final class SyncCommandTests: XCTestCase {
    func testTheSyncCommandTellsClaudeToPipeItsUsageToTheHelper() {
        let text = SyncCommand.markdown(helperPath: "/Users/me/Applications/ClaudeTouchBar.app/Contents/MacOS/ctb")
        XCTAssertEqual(Frontmatter.parse(text)["description"], "Refresh the plan usage shown on the Touch Bar")
        XCTAssertTrue(text.contains("'/Users/me/Applications/ClaudeTouchBar.app/Contents/MacOS/ctb' plan"))
        XCTAssertTrue(text.contains(SyncCommand.marker))
    }

    func testItIsFoundAsAnOrdinarySlashCommand() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("ctb-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("commands/\(SyncCommand.name).md")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SyncCommand.markdown(helperPath: "/x/ctb").write(to: file, atomically: true, encoding: .utf8)
        let found = try XCTUnwrap(CommandDiscovery(claudeHome: home).userCommands().first)
        XCTAssertEqual(found.name, "touchbar-sync")
        XCTAssertEqual(found.tapPlan, KeystrokePlan(text: "/touchbar-sync", submit: true))
    }
}
