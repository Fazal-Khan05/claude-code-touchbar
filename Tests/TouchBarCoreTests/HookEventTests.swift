import XCTest
@testable import TouchBarCore

/// Payload shapes below are modelled on what Claude Code 2.1.311 really sends to hooks in a desktop-app session.
final class HookEventTests: XCTestCase {
    func testDecodesPreToolUse() throws {
        let e = try XCTUnwrap(HookEvent(jsonText: #"""
        {"session_id":"s1","transcript_path":"/t/s1.jsonl","cwd":"/Users/me/Desktop/webshop","prompt_id":"p1",
         "permission_mode":"auto","effort":{"level":"xhigh"},"model":"claude-fable-5-2",
         "context_window":{"context_window_size":1000000},"hook_event_name":"PreToolUse",
         "tool_name":"Bash","tool_input":{"command":"npm test","description":"Run tests"},"tool_use_id":"toolu_1"}
        """#))
        XCTAssertEqual(e.kind, .preToolUse)
        XCTAssertEqual(e.sessionID, "s1")
        XCTAssertEqual(e.cwd, "/Users/me/Desktop/webshop")
        XCTAssertEqual(e.transcriptPath, "/t/s1.jsonl")
        XCTAssertEqual(e.toolName, "Bash")
        XCTAssertEqual(e.toolInput?["command"]?.string, "npm test")
        XCTAssertEqual(e.toolUseID, "toolu_1")
        XCTAssertEqual(e.contextWindowSize, 1_000_000)
        XCTAssertEqual(e.model, "claude-fable-5-2")
        XCTAssertEqual(e.permissionMode, "auto")
    }

    func testDecodesNotification() throws {
        let e = try XCTUnwrap(HookEvent(jsonText: #"""
        {"session_id":"s1","transcript_path":"/t/s1.jsonl","cwd":"/x","hook_event_name":"Notification",
         "message":"Claude needs your permission","notification_type":"permission_prompt"}
        """#))
        XCTAssertEqual(e.kind, .notification)
        XCTAssertEqual(e.message, "Claude needs your permission")
        XCTAssertEqual(e.notificationType, "permission_prompt")
    }

    func testDecodesUserPrompt() throws {
        let e = try XCTUnwrap(HookEvent(jsonText: #"{"session_id":"s1","cwd":"/x","hook_event_name":"UserPromptSubmit","prompt":"fix the bug"}"#))
        XCTAssertEqual(e.kind, .userPromptSubmit)
        XCTAssertEqual(e.prompt, "fix the bug")
    }

    func testSubagentEventsCarryTheAgentID() throws {
        let e = try XCTUnwrap(HookEvent(jsonText: #"{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{},"tool_use_id":"t","agent_id":"a9","agent_type":"Explore"}"#))
        XCTAssertEqual(e.agentID, "a9")
    }

    func testUnknownEventNamesAreKeptNotDropped() throws {
        // Claude Code adds hook events over time; an unrecognised one must still refresh "last seen".
        let e = try XCTUnwrap(HookEvent(jsonText: #"{"session_id":"s1","hook_event_name":"SomethingNew"}"#))
        XCTAssertEqual(e.kind, .other)
        XCTAssertEqual(e.rawName, "SomethingNew")
    }

    func testPayloadWithoutSessionIDIsRejected() {
        XCTAssertNil(HookEvent(jsonText: #"{"hook_event_name":"Stop"}"#))
        XCTAssertNil(HookEvent(jsonText: "not json"))
    }

    func testStatusLinePayloadHasNoEventNameAndAnObjectModel() throws {
        let payload = try XCTUnwrap(JSONValue.parse(#"""
        {"session_id":"s2","transcript_path":"/t/s2.jsonl","cwd":"/x","model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},
         "context_window":{"context_window_size":200000,"used_percentage":42.5}}
        """#))
        let e = try XCTUnwrap(HookEvent(payload: payload, kind: .statusLine))
        XCTAssertEqual(e.kind, .statusLine)
        XCTAssertEqual(e.model, "claude-opus-5-5")
        XCTAssertEqual(e.contextWindowSize, 200_000)
    }
}
