// ctb — the small helper Claude Code runs. It passes hook events to the ClaudeTouchBar app and,
// for a permission request, prints the answer the user tapped. It decides nothing itself.
import Foundation
import TouchBarCore

signal(SIGPIPE, SIG_IGN)

let arguments = Array(CommandLine.arguments.dropFirst())
let environment = ProcessInfo.processInfo.environment
let home = FileManager.default.homeDirectoryForCurrentUser
let socketPath = IPC.socketPath(environment: environment, home: home)
let claudeHome = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    ?? home.appendingPathComponent(".claude")
let helperPath = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().path

func printOut(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

func printError(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func readInput() -> Data {
    FileHandle.standardInput.readDataToEndOfFile()
}

// MARK: hook

/// The app that contains this helper, if it is inside one.
func enclosingApp() -> String? {
    guard let range = helperPath.range(of: ".app/Contents/MacOS/") else { return nil }
    return String(helperPath[..<range.lowerBound]) + ".app"
}

/// Starts the app when a Claude session begins, unless the user quit it on purpose.
func launchAppIfWanted(for input: Data) -> Bool {
    guard environment[IPC.socketEnvironmentKey] == nil,
          let event = JSONValue.parse(input)?["hook_event_name"]?.string,
          event == "SessionStart" || event == "UserPromptSubmit",
          let app = enclosingApp()
    else { return false }
    let paused = IPC.supportDirectory(home: home).appendingPathComponent("paused")
    guard !FileManager.default.fileExists(atPath: paused.path) else { return false }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", app]
    do { try open.run() } catch { return false }
    open.waitUntilExit()
    return open.terminationStatus == 0
}

func runHook() -> Never {
    let input = readInput()
    // Stop waiting a little before Claude Code's own timeout so the exit is always clean.
    let wait = TimeInterval(SettingsInstaller.permissionTimeoutSeconds - 20)
    var result = HookRelay.relay(input: input, socketPath: socketPath, waitForAnswer: wait)
    if !result.delivered, launchAppIfWanted(for: input) {
        let deadline = Date().addingTimeInterval(5)
        while !result.delivered, Date() < deadline {
            usleep(200_000)
            result = HookRelay.relay(input: input, socketPath: socketPath, waitForAnswer: wait)
        }
    }
    if let output = result.output { printOut(output) }
    exit(0) // a hook helper must never fail a turn
}

// MARK: statusline

func runStatusLine() -> Never {
    guard let payload = JSONValue.parse(readInput()) else {
        printOut("Claude")
        exit(0)
    }
    _ = HookRelay.request(.statusLine(payload), socketPath: socketPath, timeout: 1)
    printOut(StatusLineText.render(payload))
    exit(0)
}

// MARK: plan

func runPlan() -> Never {
    var text = String(decoding: arguments.count > 1 ? Data(arguments[1].utf8) : readInput(), as: UTF8.self)
    // Tolerate a sentence before or after the JSON.
    if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end {
        text = String(text[start...end])
    }
    guard let report = JSONValue.parse(text), PlanUsage(usageReport: report, now: Date()) != nil else {
        printError("ctb plan: expected the usage tool's JSON (an object with plan limit \"windows\") on stdin.")
        exit(1)
    }
    guard let reply = HookRelay.request(.plan(report), socketPath: socketPath, timeout: 5) else {
        printError("ctb plan: ClaudeTouchBar is not running.")
        exit(1)
    }
    let parsed = JSONValue.parse(reply)
    guard parsed?["ok"]?.bool == true else {
        printError("ctb plan: " + (parsed?["error"]?.string ?? "the app did not accept the update."))
        exit(1)
    }
    printOut("Touch Bar updated: " + (parsed?["summary"]?.string ?? "plan usage saved"))
    exit(0)
}

// MARK: status

func runStatus() -> Never {
    guard let reply = HookRelay.request(.status, socketPath: socketPath, timeout: 3) else {
        printError("ClaudeTouchBar is not running.")
        exit(1)
    }
    printOut(JSONValue.parse(reply)?.serialized(pretty: true) ?? reply)
    exit(0)
}

// MARK: install / uninstall

func runInstall() -> Never {
    let settings = claudeHome.appendingPathComponent("settings.json")
    let wantsStatusLine = !arguments.contains("--no-statusline")
    do {
        let outcome = try SettingsFile.update(at: settings) {
            SettingsInstaller.installed(into: $0, helperPath: helperPath, statusLine: wantsStatusLine)
        }
        let command = claudeHome.appendingPathComponent("commands/\(SyncCommand.name).md")
        let existing = try? String(contentsOf: command, encoding: .utf8)
        if existing == nil || existing?.contains(SyncCommand.marker) == true {
            try FileManager.default.createDirectory(at: command.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SyncCommand.markdown(helperPath: helperPath).write(to: command, atomically: true, encoding: .utf8)
        } else {
            printError("Left \(command.path) alone: it exists and was not written by ClaudeTouchBar.")
        }
        printOut(outcome == .changed
            ? "Hooks installed in \(settings.path) (the previous file was kept as a .bak-touchbar-* backup)."
            : "Hooks were already installed in \(settings.path).")
        printOut("Helper: \(helperPath)")
        exit(0)
    } catch SettingsFile.Failure.unreadable {
        printError("ctb install: \(settings.path) is not valid JSON. Nothing was changed; fix the file and try again.")
        exit(1)
    } catch SettingsFile.Failure.rejected {
        printError("ctb install: the \"hooks\" section of \(settings.path) has an unexpected shape. Nothing was changed.")
        exit(1)
    } catch SettingsFile.Failure.wouldAlterValues {
        printError("ctb install: \(settings.path) holds a value (such as a very large number) that would not survive being rewritten. Nothing was changed; add the hooks by hand.")
        exit(1)
    } catch SettingsFile.Failure.busy {
        printError("ctb install: \(settings.path) kept changing while it was being edited. Nothing was changed; try again.")
        exit(1)
    } catch {
        printError("ctb install: \(error.localizedDescription)")
        exit(1)
    }
}

func runUninstall() -> Never {
    let settings = claudeHome.appendingPathComponent("settings.json")
    do {
        if FileManager.default.fileExists(atPath: settings.path) {
            try SettingsFile.update(at: settings) { SettingsInstaller.removed(from: $0) }
        }
        let command = claudeHome.appendingPathComponent("commands/\(SyncCommand.name).md")
        if let text = try? String(contentsOf: command, encoding: .utf8), text.contains(SyncCommand.marker) {
            try FileManager.default.removeItem(at: command)
        }
        printOut("ClaudeTouchBar hooks removed from \(settings.path).")
        exit(0)
    } catch SettingsFile.Failure.unreadable {
        printError("ctb uninstall: \(settings.path) is not valid JSON. Nothing was changed.")
        exit(1)
    } catch {
        printError("ctb uninstall: \(error.localizedDescription)")
        exit(1)
    }
}

// MARK: debug (test builds only)

#if DEBUG
func runDebug() -> Never {
    guard arguments.count > 1, let payload = JSONValue.parse(arguments[1]) else {
        printError("Usage: ctb debug '<json>'")
        exit(64)
    }
    guard let reply = HookRelay.request(.debug(payload), socketPath: socketPath, timeout: 3) else {
        printError("ClaudeTouchBar is not running.")
        exit(1)
    }
    printOut(reply)
    exit(0)
}
#endif

// MARK: entry

let usage = """
    Usage: ctb <command>

      install [--no-statusline]   add ClaudeTouchBar's hooks to Claude Code's settings.json
      uninstall                   remove them again
      status                      show what the Touch Bar is displaying, as JSON
      plan                        update plan limits from the usage tool's JSON on stdin
      version                     print the version

    Run by Claude Code itself (JSON on stdin):
      hook                        forward a hook event; print the answer to a permission request
      statusline                  forward status line data; print a one-line summary
    """

switch arguments.first {
case "hook": runHook()
case "statusline": runStatusLine()
case "plan": runPlan()
case "status": runStatus()
case "install": runInstall()
case "uninstall": runUninstall()
case "version", "--version", "-v":
    printOut(AppInfo.version)
#if DEBUG
case "debug": runDebug()
#endif
case nil, "help", "--help", "-h":
    printOut(usage)
default:
    printError(usage)
    exit(64)
}
