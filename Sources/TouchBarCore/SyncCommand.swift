import Foundation

public enum AppInfo {
    public static let version = "1.0.0"
    public static let name = "ClaudeTouchBar"
}

/// The `/touchbar-sync` slash command installed into `~/.claude/commands`.
///
/// Desktop-app sessions never run a status line, so the only thing that can read the plan limits
/// there is Claude itself. This command asks it to, and to hand the result to the helper.
public enum SyncCommand {
    public static let name = "touchbar-sync"
    /// Identifies the file as written by this app, so uninstall never deletes someone else's.
    public static let marker = "<!-- claude-touchbar -->"

    public static func markdown(helperPath: String) -> String {
        """
        ---
        description: Refresh the plan usage shown on the Touch Bar
        ---
        \(marker)

        Refresh the plan limits shown on my Touch Bar. Do exactly this and nothing else:

        1. Read my current Claude plan usage with your usage tool. In the Claude desktop app this is
           `mcp__ccd_session_mgmt__get_usage` (load it with ToolSearch first if it is deferred).
        2. Pipe the tool's JSON result, unchanged, to the helper:

           ```bash
           \(SettingsInstaller.shellQuote(helperPath)) plan <<'JSON'
           <the JSON result>
           JSON
           ```
        3. Reply with one short line giving the 5-hour and weekly percentages.

        If this session has no usage tool, say so in one line and stop. Terminal sessions do not
        need this command: there the status line keeps the Touch Bar up to date by itself.

        """
    }
}
