import Foundation

/// Where the app and its hook helper meet.
public enum IPC {
    /// Set to use a different socket, so tests never talk to the real app.
    public static let socketEnvironmentKey = "CTB_SOCKET"

    public static func supportDirectory(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/ClaudeTouchBar", isDirectory: true)
    }

    public static func socketPath(environment: [String: String], home: URL) -> String {
        if let override = environment[socketEnvironmentKey], !override.isEmpty { return override }
        return supportDirectory(home: home).appendingPathComponent("ctb.sock").path
    }
}

/// One message from the helper to the app: a single line of JSON.
public enum ClientMessage: Equatable {
    /// A Claude Code hook fired; the payload is what the hook received on stdin.
    case hook(JSONValue)
    /// The JSON Claude Code feeds a status line command.
    case statusLine(JSONValue)
    /// Plan limits pushed by the /touchbar-sync command.
    case plan(JSONValue)
    /// "What are you showing?" — answered with a JSON description of the app's state.
    case status
    /// Test-only controls. Ignored by release builds.
    case debug(JSONValue)

    public init?(wire: String) {
        guard let value = JSONValue.parse(wire), let type = value["type"]?.string else { return nil }
        if type == "status" {
            self = .status
            return
        }
        guard let payload = value["payload"] else { return nil }
        switch type {
        case "hook": self = .hook(payload)
        case "statusline": self = .statusLine(payload)
        case "plan": self = .plan(payload)
        case "debug": self = .debug(payload)
        default: return nil
        }
    }

    public func wire() -> String {
        func message(_ type: String, _ payload: JSONValue? = nil) -> String {
            var fields: [String: JSONValue] = ["type": .string(type)]
            if let payload { fields["payload"] = payload }
            return JSONValue.object(fields).serialized()
        }
        switch self {
        case .hook(let payload): return message("hook", payload)
        case .statusLine(let payload): return message("statusline", payload)
        case .plan(let payload): return message("plan", payload)
        case .status: return message("status")
        case .debug(let payload): return message("debug", payload)
        }
    }

    /// Whether the helper should wait for a line back. Everything else is fire-and-forget.
    public var expectsReply: Bool {
        switch self {
        case .hook(let payload): return payload["hook_event_name"]?.string == "PermissionRequest"
        case .statusLine: return false
        case .plan, .status, .debug: return true
        }
    }
}

/// Decides when the Touch Bar is taken over.
public enum BarVisibility {
    public enum Mode: String {
        /// While Claude works, when Claude is the front app, and for questions.
        case auto
        /// All the time.
        case always
        /// Only when Claude asks something.
        case questionsOnly
    }

    /// Apps Claude Code runs in: the desktop app, terminals and editors.
    static let hosts: Set<String> = [
        "com.anthropic.claudefordesktop",
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed", "com.exafunction.windsurf",
    ]

    public static func isClaudeHost(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return hosts.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.")
    }

    public static func shouldShow(mode: Mode, hasQuestion: Bool, working: Bool, justFinished: Bool, frontmostIsHost: Bool, dismissed: Bool) -> Bool {
        // A question is the one thing worth interrupting for, even after the bar was closed.
        if hasQuestion { return true }
        if dismissed { return false }
        switch mode {
        case .always: return true
        case .questionsOnly: return false
        case .auto: return working || justFinished || frontmostIsHost
        }
    }
}
