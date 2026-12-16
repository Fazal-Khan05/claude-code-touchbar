import XCTest
@testable import TouchBarCore

/// Time limits in the speed tests are set for a developer's Mac. Shared CI machines are slower
/// and noisier, so they get more room; the tests still catch an accidental return to full parsing.
enum Speed {
    static let allowance: Double = ProcessInfo.processInfo.environment["CI"] == nil ? 1 : 5
}

/// Builds hook events the way Claude Code sends them, so tests read like a session timeline.
enum Hook {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func event(_ name: String, session: String = "s1", cwd: String = "/Users/me/Desktop/webshop", _ extra: String = "") -> HookEvent {
        let tail = extra.isEmpty ? "" : "," + extra
        let text = #"{"session_id":"\#(session)","transcript_path":"/t/\#(session).jsonl","cwd":"\#(cwd)","hook_event_name":"\#(name)","context_window":{"context_window_size":1000000},"model":"claude-fable-5-2"\#(tail)}"#
        guard let e = HookEvent(jsonText: text) else { fatalError("bad test event: \(text)") }
        return e
    }

    static func prompt(session: String = "s1", cwd: String = "/Users/me/Desktop/webshop") -> HookEvent {
        event("UserPromptSubmit", session: session, cwd: cwd, #""prompt":"do the thing""#)
    }

    static func pre(_ tool: String, _ input: String = "{}", id: String = "t1", session: String = "s1", agent: String? = nil) -> HookEvent {
        event("PreToolUse", session: session, toolFields(tool, input, id: id, agent: agent))
    }

    static func post(_ tool: String, _ input: String = "{}", id: String = "t1", session: String = "s1", agent: String? = nil) -> HookEvent {
        event("PostToolUse", session: session, toolFields(tool, input, id: id, agent: agent))
    }

    static func permission(_ tool: String, _ input: String = "{}", session: String = "s1", agent: String? = nil) -> HookEvent {
        let agentField = agent.map { #","agent_id":"\#($0)""# } ?? ""
        return event("PermissionRequest", session: session, #""tool_name":"\#(tool)","tool_input":\#(input)\#(agentField)"#)
    }

    private static func toolFields(_ tool: String, _ input: String, id: String, agent: String?) -> String {
        let agentField = agent.map { #","agent_id":"\#($0)""# } ?? ""
        return #""tool_name":"\#(tool)","tool_input":\#(input),"tool_use_id":"\#(id)"\#(agentField)"#
    }
}
