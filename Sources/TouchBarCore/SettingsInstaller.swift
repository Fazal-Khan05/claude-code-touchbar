import Foundation

/// Adds and removes this app's hooks in Claude Code's `settings.json`, leaving everything else alone.
public enum SettingsInstaller {
    /// A shell comment appended to every command this app installs, so its entries can be
    /// recognised later without guessing.
    public static let tag = "# claude-touchbar"

    /// Events that only feed the live display. They run in the background so a slow or missing
    /// helper can never delay Claude. Every name here exists in Claude Code 2.1.311; an unknown
    /// name could make Claude Code reject the whole settings file.
    public static let backgroundEvents = [
        "SessionStart", "SessionEnd", "UserPromptSubmit",
        "PreToolUse", "PostToolUse", "PostToolUseFailure",
        "Stop", "StopFailure", "SubagentStart", "SubagentStop",
        "Notification", "PreCompact", "PostCompact", "PermissionDenied",
    ]

    /// How long a permission question may wait on the Touch Bar. Claude's own dialog is shown
    /// at the same time and whichever is answered first wins, so a long wait blocks nothing.
    public static let permissionTimeoutSeconds = 3_600

    /// Returns the settings with this app's hooks added, or nil if the settings are not in a
    /// shape that can be edited safely.
    public static func installed(into settings: JSONValue, helperPath: String, statusLine: Bool = true) -> JSONValue? {
        guard case .object = settings else { return nil }
        if let hooks = settings["hooks"] {
            guard case .object(let events) = hooks else { return nil }
            for value in events.values {
                guard case .array = value else { return nil }
            }
        }
        guard case .object(var root) = removed(from: settings) else { return nil }
        var hooks = root["hooks"]?.object ?? [:]
        let command = "\(shellQuote(helperPath)) hook 2>/dev/null || true \(tag)"

        func add(_ event: String, _ fields: [String: JSONValue]) {
            var hook: [String: JSONValue] = ["type": .string("command"), "command": .string(command)]
            hook.merge(fields) { _, new in new }
            hooks[event] = .array((hooks[event]?.array ?? []) + [.object(["hooks": .array([.object(hook)])])])
        }
        for event in backgroundEvents {
            add(event, ["async": .bool(true), "timeout": .number(10)])
        }
        add("PermissionRequest", ["timeout": .number(Double(permissionTimeoutSeconds))])
        root["hooks"] = .object(hooks)

        // The status line is the only place terminal sessions report plan limits. Never replace one the user set up.
        if statusLine, root["statusLine"] == nil {
            root["statusLine"] = .object([
                "type": .string("command"),
                "command": .string("\(shellQuote(helperPath)) statusline 2>/dev/null || true \(tag)"),
            ])
        }
        return .object(root)
    }

    /// Returns the settings with every entry this app added taken out again.
    public static func removed(from settings: JSONValue) -> JSONValue {
        guard case .object(var root) = settings else { return settings }

        if case .object(var hooks)? = root["hooks"] {
            var changed = false
            for (event, value) in hooks {
                guard case .array(let groups) = value else { continue }
                var kept: [JSONValue] = []
                for group in groups {
                    guard case .object(var fields) = group, case .array(let entries)? = fields["hooks"] else {
                        kept.append(group)
                        continue
                    }
                    let others = entries.filter { !isOurs($0) }
                    if others.count == entries.count {
                        kept.append(group)
                    } else {
                        changed = true
                        if !others.isEmpty {
                            fields["hooks"] = .array(others)
                            kept.append(.object(fields))
                        }
                    }
                }
                if kept.count != groups.count, kept.isEmpty {
                    hooks[event] = nil
                } else {
                    hooks[event] = .array(kept)
                }
            }
            if changed, hooks.isEmpty {
                root["hooks"] = nil
            } else {
                root["hooks"] = .object(hooks)
            }
        }

        if let line = root["statusLine"], isOurs(line) {
            root["statusLine"] = nil
        }
        return .object(root)
    }

    public static func isInstalled(in settings: JSONValue) -> Bool {
        guard case .object(let events)? = settings["hooks"] else { return false }
        return events.values.contains { groups in
            (groups.array ?? []).contains { group in
                (group["hooks"]?.array ?? []).contains(where: isOurs)
            }
        }
    }

    private static func isOurs(_ entry: JSONValue) -> Bool {
        entry["command"]?.string?.contains(tag) ?? false
    }

    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
