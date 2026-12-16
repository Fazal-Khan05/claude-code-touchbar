import Foundation

/// One event from Claude Code: the JSON a hook receives on stdin, reduced to the fields this app uses.
public struct HookEvent: Equatable {
    public enum Kind: Equatable {
        case sessionStart, sessionEnd, userPromptSubmit
        case preToolUse, postToolUse, postToolUseFailure
        case stop, stopFailure, subagentStart, subagentStop
        case notification, preCompact, postCompact
        case permissionRequest, permissionDenied
        /// Not a hook: the JSON Claude Code feeds a status line command (terminal sessions only).
        case statusLine
        /// An event name this version does not know. Kept so the session still counts as alive.
        case other

        init(name: String) {
            switch name {
            case "SessionStart": self = .sessionStart
            case "SessionEnd": self = .sessionEnd
            case "UserPromptSubmit": self = .userPromptSubmit
            case "PreToolUse": self = .preToolUse
            case "PostToolUse": self = .postToolUse
            case "PostToolUseFailure": self = .postToolUseFailure
            case "Stop": self = .stop
            case "StopFailure": self = .stopFailure
            case "SubagentStart": self = .subagentStart
            case "SubagentStop": self = .subagentStop
            case "Notification": self = .notification
            case "PreCompact": self = .preCompact
            case "PostCompact": self = .postCompact
            case "PermissionRequest": self = .permissionRequest
            case "PermissionDenied": self = .permissionDenied
            default: self = .other
            }
        }
    }

    public var kind: Kind
    public var rawName: String
    public var sessionID: String
    public var cwd: String?
    public var transcriptPath: String?
    public var toolName: String?
    public var toolInput: JSONValue?
    public var toolUseID: String?
    /// Set when the event came from inside a subagent.
    public var agentID: String?
    public var prompt: String?
    public var message: String?
    public var notificationType: String?
    public var contextWindowSize: Int?
    public var model: String?
    public var permissionMode: String?
    /// The complete payload, for fields read elsewhere (for example status line rate limits).
    public var payload: JSONValue

    public init?(jsonText: String) {
        guard let payload = JSONValue.parse(jsonText) else { return nil }
        self.init(payload: payload)
    }

    public init?(payload: JSONValue, kind: Kind? = nil) {
        guard case .object = payload,
              let sessionID = payload["session_id"]?.string, !sessionID.isEmpty
        else { return nil }
        let name = payload["hook_event_name"]?.string ?? ""
        self.kind = kind ?? Kind(name: name)
        self.rawName = kind == .statusLine ? "StatusLine" : name
        self.sessionID = sessionID
        self.cwd = payload["cwd"]?.string
        self.transcriptPath = payload["transcript_path"]?.string
        self.toolName = payload["tool_name"]?.string
        self.toolInput = payload["tool_input"]
        self.toolUseID = payload["tool_use_id"]?.string
        self.agentID = payload["agent_id"]?.string
        self.prompt = payload["prompt"]?.string
        self.message = payload["message"]?.string
        self.notificationType = payload["notification_type"]?.string
        self.contextWindowSize = payload["context_window"]?["context_window_size"]?.int
        // Hooks send the model as a string; the status line sends an object.
        self.model = payload["model"]?.string ?? payload["model"]?["id"]?.string
        self.permissionMode = payload["permission_mode"]?.string
        self.payload = payload
    }
}
