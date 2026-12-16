import Foundation

/// Small text helpers. The Touch Bar is 30 points tall and about 700 wide, so everything is terse.
public enum Format {
    /// 950 → "950", 12_345 → "12.3K", 1_234_567 → "1.2M".
    public static func tokens(_ n: Int) -> String {
        let value = Double(max(0, n))
        if value < 1_000 { return "\(max(0, n))" }
        if value < 999_950 { return String(format: "%.1fK", value / 1_000) }
        if value < 999_950_000 { return String(format: "%.1fM", value / 1_000_000) }
        return String(format: "%.1fB", value / 1_000_000_000)
    }

    /// Whole seconds, safe for any input: converting NaN or a huge value to Int would crash.
    static func wholeSeconds(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite else { return 0 }
        return Int(min(max(seconds, 0), 1e12))
    }

    /// 134 → "2m 14s". Used for "Done in …".
    public static func elapsed(_ seconds: TimeInterval) -> String {
        let s = wholeSeconds(seconds)
        if s < 60 { return "\(s)s" }
        if s < 3_600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3_600)h \(String(format: "%02d", (s % 3_600) / 60))m"
    }

    /// 134 → "2:14". Used for the running timer, which must not change width every second.
    public static func clock(_ seconds: TimeInterval) -> String {
        let s = wholeSeconds(seconds)
        if s < 3_600 { return String(format: "%d:%02d", s / 60, s % 60) }
        return String(format: "%d:%02d:%02d", s / 3_600, (s % 3_600) / 60, s % 60)
    }

    /// Time until a limit resets: "4h 59m", "45m", "3d 2h".
    public static func countdown(_ seconds: TimeInterval) -> String {
        if seconds.isNaN || seconds <= 0 { return "now" }
        let s = wholeSeconds(seconds)
        if s < 60 { return "<1m" }
        if s < 3_600 { return "\(s / 60)m" }
        if s < 86_400 { return "\(s / 3_600)h \((s % 3_600) / 60)m" }
        return "\(s / 86_400)d \((s % 86_400) / 3_600)h"
    }

    public static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    public static func truncateMiddle(_ s: String, max: Int) -> String {
        guard s.count > max else { return s }
        guard max > 1 else { return "…" }
        let keep = max - 1
        let head = (keep + 1) / 2
        let tail = keep / 2
        return String(s.prefix(head)) + "…" + String(s.suffix(tail))
    }

    public static func truncateEnd(_ s: String, max: Int) -> String {
        guard s.count > max else { return s }
        guard max > 1 else { return "…" }
        return String(s.prefix(max - 1)) + "…"
    }

    /// The folder a session runs in, as a short project label.
    public static func projectName(cwd: String?) -> String {
        guard var path = cwd, !path.isEmpty else { return "Claude" }
        // Sessions in a Claude worktree live in <project>/.claude/worktrees/<name>; show the project.
        if let range = path.range(of: "/.claude/worktrees/") {
            path = String(path[..<range.lowerBound])
        }
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        return name.isEmpty ? "Claude" : name
    }

    static func fileName(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "" }
        return path.split(separator: "/").last.map(String.init) ?? path
    }
}
