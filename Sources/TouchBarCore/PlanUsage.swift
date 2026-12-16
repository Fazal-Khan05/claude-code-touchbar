import Foundation

/// One plan limit: the 5-hour session window, the weekly window, a per-model weekly window.
public struct PlanWindow: Equatable, Codable {
    public var label: String
    public var percentUsed: Double
    public var resetsAt: Date?
}

/// The account's plan limits as last reported.
///
/// Claude Code only exposes these in two places: the status line input (terminal sessions) and
/// Claude's own usage tool (desktop sessions, pushed here by the /touchbar-sync command).
public struct PlanUsage: Equatable, Codable {
    public var plan: String?
    public var windows: [PlanWindow]
    public var asOf: Date

    /// From the JSON Claude's usage tool returns, either the whole report or just its "plan" part.
    public init?(usageReport report: JSONValue, now: Date) {
        let container: JSONValue
        if let inner = report["plan"], case .object = inner { container = inner } else { container = report }
        guard let list = container["windows"]?.array else { return nil }
        let windows = list.compactMap(Self.window)
        guard !windows.isEmpty else { return nil }
        self.plan = container["plan"]?.string
        self.windows = windows
        self.asOf = now
    }

    /// From the `rate_limits` object in the status line input.
    public init?(statusLine payload: JSONValue, now: Date) {
        guard let limits = payload["rate_limits"] else { return nil }
        var windows: [PlanWindow] = []
        for (key, label) in [("five_hour", "5-hour limit"), ("seven_day", "Weekly · all models")] {
            guard let percent = limits[key]?["used_percentage"]?.double else { continue }
            let resets = limits[key]?["resets_at"]?.double.map { Date(timeIntervalSince1970: $0) }
            windows.append(PlanWindow(label: label, percentUsed: Self.clamp(percent), resetsAt: resets))
        }
        guard !windows.isEmpty else { return nil }
        self.plan = nil
        self.windows = windows
        self.asOf = now
    }

    public init?(saved data: Data) {
        guard let decoded = try? JSONDecoder().decode(PlanUsage.self, from: data) else { return nil }
        self = decoded
    }

    public func saved() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }

    /// The same figures as of `now`: a window whose reset time has passed has started again from zero.
    public func current(at now: Date) -> PlanUsage {
        var copy = self
        copy.windows = windows.map { window in
            guard let resets = window.resetsAt, resets <= now else { return window }
            return PlanWindow(label: window.label, percentUsed: 0, resetsAt: nil)
        }
        return copy
    }

    public var session: PlanWindow? {
        windows.first { window in
            let label = window.label.lowercased()
            return label.contains("5-hour") || label.contains("5h") || label.contains("five") || label.contains("session")
        }
    }

    public var weekly: PlanWindow? {
        let weekly = windows.filter { window in
            let label = window.label.lowercased()
            return label.contains("week") || label.contains("7-day") || label.contains("seven")
        }
        return weekly.first { $0.label.lowercased().contains("all") } ?? weekly.first
    }

    private static func clamp(_ percent: Double) -> Double {
        min(100, max(0, percent))
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain = ISO8601DateFormatter()

    private static func window(_ value: JSONValue) -> PlanWindow? {
        guard let label = value["label"]?.string, !label.isEmpty,
              let percent = value["percentUsed"]?.double ?? value["used_percentage"]?.double ?? value["percent_used"]?.double
        else { return nil }
        var resets: Date?
        if let text = value["resetsAt"]?.string ?? value["resets_at"]?.string {
            resets = isoFractional.date(from: text) ?? isoPlain.date(from: text)
        } else if let epoch = value["resetsAt"]?.double ?? value["resets_at"]?.double {
            resets = Date(timeIntervalSince1970: epoch)
        }
        return PlanWindow(label: label, percentUsed: clamp(percent), resetsAt: resets)
    }
}

/// One figure in the usage strip, e.g. "ctx 14%".
public struct UsageChip: Equatable {
    public enum Level: Equatable {
        case normal, warning, critical
        /// The figure is old or missing.
        case stale
    }

    public var label: String
    public var value: String
    public var level: Level
}

public enum UsageSummary {
    static let staleAfter: TimeInterval = 6 * 3_600

    public static func chips(contextTokens: Int?, contextWindow: Int?, plan: PlanUsage?, today: TokenTotals, now: Date) -> [UsageChip] {
        var chips: [UsageChip] = []

        if let used = contextTokens, let window = contextWindow, window > 0 {
            let percent = Double(used) / Double(window) * 100
            chips.append(UsageChip(label: "ctx", value: percentText(percent), level: level(percent)))
        }

        if let plan {
            let current = plan.current(at: now)
            let stale = now.timeIntervalSince(plan.asOf) > staleAfter
            func chip(_ label: String, _ window: PlanWindow) -> UsageChip {
                UsageChip(label: label, value: percentText(window.percentUsed), level: stale ? .stale : level(window.percentUsed))
            }
            if let session = current.session { chips.append(chip("5h", session)) }
            if let weekly = current.weekly { chips.append(chip("wk", weekly)) }
            if current.session == nil, current.weekly == nil, let first = current.windows.first {
                chips.append(chip("plan", first))
            }
        } else {
            chips.append(UsageChip(label: "plan", value: "sync", level: .stale))
        }

        chips.append(UsageChip(label: "today", value: Format.tokens(today.fresh), level: .normal))
        return chips
    }

    /// The expanded view: one short phrase per figure.
    public static func detail(contextTokens: Int?, contextWindow: Int?, plan: PlanUsage?, today: TokenTotals, now: Date) -> [String] {
        var parts: [String] = []
        if let used = contextTokens, let window = contextWindow, window > 0 {
            parts.append("Context \(Format.tokens(used)) / \(Format.tokens(window))")
        }

        if let plan {
            let current = plan.current(at: now)
            func phrase(_ name: String, _ window: PlanWindow) -> String {
                var text = "\(name) \(percentText(window.percentUsed))"
                if let resets = window.resetsAt { text += " · resets \(Format.countdown(resets.timeIntervalSince(now)))" }
                return text
            }
            let session = current.session, weekly = current.weekly
            if let session { parts.append(phrase("5h", session)) }
            if let weekly { parts.append(phrase("Week", weekly)) }
            for window in current.windows where window != session && window != weekly {
                parts.append("\(window.label) \(percentText(window.percentUsed))")
            }
            let age = now.timeIntervalSince(plan.asOf)
            if age > 600 { parts.append("Plan as of \(Format.countdown(age)) ago") }
        } else {
            parts.append("Plan limits: run /touchbar-sync")
        }

        var todayText = "Today \(Format.tokens(today.fresh))"
        if today.cacheRead > 0 { todayText += " (+\(Format.tokens(today.cacheRead)) cached)" }
        parts.append(todayText)
        return parts
    }

    /// Clamped first: converting an absurd or non-finite number to Int would crash.
    static func percentText(_ percent: Double) -> String {
        guard percent.isFinite else { return "?%" }
        return "\(Int(min(999, max(0, percent)).rounded()))%"
    }

    static func level(_ percent: Double) -> UsageChip.Level {
        if percent >= 90 { return .critical }
        if percent >= 75 { return .warning }
        return .normal
    }
}
