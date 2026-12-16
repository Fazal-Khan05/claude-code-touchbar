import Foundation

/// What one Claude Code session is doing right now.
public struct SessionActivity: Equatable {
    public enum Phase: Equatable {
        case idle
        case thinking
        case tool
        /// Claude is blocked on a permission prompt.
        case waitingPermission
        /// Claude asked a question, or the turn is over and it is the user's move.
        case waitingInput
        case compacting
        case done
        case error
    }

    struct ActiveTool: Equatable {
        let id: String
        let description: ToolDescription
    }

    public let sessionID: String
    public var project = "Claude"
    public var cwd: String?
    public var transcriptPath: String?
    public var phase: Phase = .idle
    public var headline = "Ready"
    public var detail = ""
    public var symbol = "sparkle"
    public var turnStartedAt: Date?
    public var turnEndedAt: Date?
    public var lastEventAt: Date
    /// Tools started in the current turn.
    public var toolCount = 0
    public var contextWindowSize: Int?
    public var model: String?

    var activeTools: [ActiveTool] = []
    /// Tool calls whose result has been seen, so a late "started" event can be recognised.
    var finishedToolIDs: [String] = []

    init(sessionID: String, at now: Date) {
        self.sessionID = sessionID
        self.lastEventAt = now
    }

    public var isWorking: Bool {
        phase == .thinking || phase == .tool || phase == .compacting
    }

    var turnInProgress: Bool {
        turnStartedAt != nil && turnEndedAt == nil
    }

    /// Claude cannot continue until the user does something.
    public var isBlockedOnUser: Bool {
        phase == .waitingPermission || (phase == .waitingInput && turnInProgress)
    }

    // MARK: Transitions

    mutating func beginTurn(at now: Date) {
        turnStartedAt = now
        turnEndedAt = nil
        toolCount = 0
        activeTools = []
        finishedToolIDs = []
    }

    mutating func showThinking() {
        phase = .thinking
        headline = "Thinking"
        detail = ""
        symbol = "sparkle"
    }

    mutating func showReady() {
        phase = .idle
        headline = "Ready"
        detail = ""
        symbol = "sparkle"
        activeTools = []
    }

    mutating func show(_ tool: ToolDescription, toolName: String? = nil) {
        if toolName == "AskUserQuestion" {
            phase = .waitingInput
            headline = "Asking you"
        } else {
            phase = .tool
            headline = tool.verb
        }
        detail = tool.detail
        symbol = tool.symbol
    }

    /// Back to whatever is still running, or to thinking when nothing is.
    mutating func showCurrentWork() {
        if let tool = activeTools.last {
            show(tool.description, toolName: tool.description.verb == "Asking" ? "AskUserQuestion" : nil)
        } else if turnInProgress {
            showThinking()
        } else {
            showReady()
        }
    }

    mutating func endTurn(at now: Date, phase: Phase, headline: String, symbol: String) {
        var parts: [String] = []
        if let started = turnStartedAt { parts.append(Format.elapsed(now.timeIntervalSince(started))) }
        if toolCount == 1 { parts.append("1 tool") }
        if toolCount > 1 { parts.append("\(toolCount) tools") }
        self.phase = phase
        self.headline = headline
        self.detail = parts.joined(separator: " · ")
        self.symbol = symbol
        turnEndedAt = now
        activeTools = []
    }
}

/// Turns the stream of hook events into "what is each session doing", and picks which one to show.
public struct ActivityStore {
    public private(set) var sessions: [String: SessionActivity] = [:]

    public init() {}

    public mutating func apply(_ event: HookEvent, at now: Date) {
        if event.kind == .sessionEnd {
            sessions[event.sessionID] = nil
            return
        }

        var s = sessions[event.sessionID] ?? SessionActivity(sessionID: event.sessionID, at: now)
        s.lastEventAt = now
        if let cwd = event.cwd {
            s.cwd = cwd
            s.project = Format.projectName(cwd: cwd)
        }
        if let path = event.transcriptPath { s.transcriptPath = path }
        if let size = event.contextWindowSize { s.contextWindowSize = size }
        if let model = event.model { s.model = model }

        switch event.kind {
        case .userPromptSubmit:
            s.beginTurn(at: now)
            s.showThinking()

        case .preToolUse:
            if !s.turnInProgress { s.beginTurn(at: now) }
            let toolName = event.toolName ?? "Tool"
            let description = ToolSummary.describe(toolName: toolName, input: event.toolInput)
            s.toolCount += 1
            if let id = event.toolUseID, s.finishedToolIDs.contains(id) {
                // Its result already arrived (background hooks can overtake each other).
                break
            }
            s.activeTools.append(.init(id: event.toolUseID ?? "tool-\(s.toolCount)", description: description))
            s.show(description, toolName: toolName)

        case .postToolUse, .postToolUseFailure:
            if let id = event.toolUseID {
                s.finishedToolIDs.append(id)
                if s.finishedToolIDs.count > 64 { s.finishedToolIDs.removeFirst(s.finishedToolIDs.count - 64) }
                s.activeTools.removeAll { $0.id == id }
            } else if !s.activeTools.isEmpty {
                s.activeTools.removeLast()
            }
            if s.turnInProgress { s.showCurrentWork() }

        case .permissionRequest:
            let summary = PermissionSummary.describe(toolName: event.toolName ?? "Tool", input: event.toolInput)
            if event.toolName == "AskUserQuestion" {
                // Already shown as "Asking you" by the tool-start event.
                break
            }
            s.phase = .waitingPermission
            s.headline = "Needs permission"
            s.detail = summary.detail.isEmpty ? summary.title : summary.detail
            s.symbol = "hand.raised"

        case .notification:
            switch event.notificationType {
            case "permission_prompt":
                if s.phase != .waitingPermission, s.phase != .waitingInput {
                    s.phase = .waitingPermission
                    s.headline = "Needs permission"
                    s.detail = ""
                    s.symbol = "hand.raised"
                }
            case "idle_prompt":
                s.phase = .waitingInput
                s.headline = "Waiting for you"
                s.detail = ""
                s.symbol = "ellipsis.bubble"
            default:
                break
            }

        case .preCompact:
            s.phase = .compacting
            s.headline = "Compacting"
            s.detail = ""
            s.symbol = "arrow.triangle.2.circlepath"

        case .postCompact:
            s.showCurrentWork()

        case .stop:
            s.endTurn(at: now, phase: .done, headline: "Done", symbol: "checkmark.circle")

        case .stopFailure:
            s.endTurn(at: now, phase: .error, headline: "Stopped", symbol: "exclamationmark.triangle")

        case .sessionStart, .sessionEnd, .subagentStart, .subagentStop, .permissionDenied, .statusLine, .other:
            break
        }

        sessions[event.sessionID] = s
    }

    /// Called when a permission question was answered on the Touch Bar: Claude is working again.
    public mutating func permissionAnswered(sessionID: String, at now: Date) {
        guard var s = sessions[sessionID], s.phase == .waitingPermission else { return }
        s.lastEventAt = now
        s.showCurrentWork()
        sessions[sessionID] = s
    }

    /// Ages out states that would otherwise be shown forever. Call periodically.
    public mutating func expire(at now: Date) {
        for (id, var s) in sessions {
            let silence = now.timeIntervalSince(s.lastEventAt)
            if silence > 12 * 3_600 {
                sessions[id] = nil
                continue
            }
            switch s.phase {
            case .done, .error:
                if let ended = s.turnEndedAt, now.timeIntervalSince(ended) > 120 { s.showReady() }
            case .thinking, .compacting:
                // No Stop event arrives if Claude Code is killed mid-turn.
                if silence > 15 * 60 { s.turnEndedAt = now; s.showReady() }
            case .tool:
                if silence > 60 * 60 { s.turnEndedAt = now; s.showReady() }
            case .waitingInput:
                if !s.turnInProgress, silence > 10 * 60 { s.showReady() }
            case .idle, .waitingPermission:
                break
            }
            sessions[id] = s
        }
    }

    /// The session the Touch Bar should show: whoever needs the user first, then whoever is working.
    public var focused: SessionActivity? {
        sessions.values.max { a, b in
            let ra = Self.rank(a), rb = Self.rank(b)
            if ra != rb { return ra < rb }
            if a.lastEventAt != b.lastEventAt { return a.lastEventAt < b.lastEventAt }
            return a.sessionID < b.sessionID
        }
    }

    public var workingCount: Int {
        sessions.values.filter(\.isWorking).count
    }

    public var anyWorking: Bool { workingCount > 0 }

    public var anyBlockedOnUser: Bool {
        sessions.values.contains(where: \.isBlockedOnUser)
    }

    private static func rank(_ s: SessionActivity) -> Int {
        if s.isBlockedOnUser { return 3 }
        if s.isWorking { return 2 }
        switch s.phase {
        case .done, .error, .waitingInput: return 1
        default: return 0
        }
    }
}
