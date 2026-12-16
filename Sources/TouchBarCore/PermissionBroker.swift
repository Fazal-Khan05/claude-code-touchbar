import Foundation

/// Something Claude is waiting on the user for, as shown on the Touch Bar.
public struct PendingQuestion: Equatable {
    public enum Kind: Equatable {
        /// A permission prompt: answered with Yes or No.
        case permission
        /// One single-choice question with a few options: answered by tapping an option.
        case choice(question: String, options: [String])
        /// Shown for awareness only; it has to be answered in Claude itself.
        case info
    }

    public let id: Int
    public let sessionID: String
    public let agentID: String?
    public let project: String
    public let toolName: String
    public let title: String
    public let detail: String
    public let symbol: String
    public let kind: Kind
    public let receivedAt: Date
    public let toolInput: JSONValue?
}

/// What the user tapped.
public enum QuestionAnswer: Equatable {
    case yes
    case no
    case choose(String)
}

/// The outcome handed back to Claude Code for a PermissionRequest hook.
public enum HookDecision: Equatable {
    case allow(updatedInput: JSONValue?)
    case deny(message: String)
    /// No decision: Claude Code carries on with its normal permission dialog.
    case none

    static let defaultDenyMessage = "Denied from the Touch Bar"

    /// One-line form sent from the app to the hook helper over the socket.
    public func wire() -> String {
        switch self {
        case .none:
            return JSONValue.object(["decision": .string("none")]).serialized()
        case .allow(let updatedInput):
            var fields: [String: JSONValue] = ["decision": .string("allow")]
            if let updatedInput { fields["updatedInput"] = updatedInput }
            return JSONValue.object(fields).serialized()
        case .deny(let message):
            return JSONValue.object(["decision": .string("deny"), "message": .string(message)]).serialized()
        }
    }

    /// Reads the socket reply. Anything that is not an exact, well-formed decision is `.none`,
    /// so a truncated or corrupted reply can never turn into an approval.
    public init(wire: String) {
        guard let value = JSONValue.parse(wire), case .object(let fields) = value,
              let decision = fields["decision"]?.string
        else { self = .none; return }
        switch decision {
        case "allow":
            if let updated = fields["updatedInput"] {
                guard case .object = updated else { self = .none; return }
                self = .allow(updatedInput: updated)
            } else {
                self = .allow(updatedInput: nil)
            }
        case "deny":
            self = .deny(message: fields["message"]?.string ?? Self.defaultDenyMessage)
        default:
            self = .none
        }
    }

    /// The JSON a PermissionRequest hook prints for Claude Code, or nil to print nothing.
    public func hookOutput() -> String? {
        let decision: JSONValue
        switch self {
        case .none:
            return nil
        case .allow(let updatedInput):
            var fields: [String: JSONValue] = ["behavior": .string("allow")]
            if let updatedInput { fields["updatedInput"] = updatedInput }
            decision = .object(fields)
        case .deny(let message):
            decision = .object(["behavior": .string("deny"), "message": .string(message)])
        }
        return JSONValue.object([
            "hookSpecificOutput": .object([
                "hookEventName": .string("PermissionRequest"),
                "decision": decision,
            ]),
        ]).serialized()
    }
}

/// Holds the questions waiting for an answer and turns taps into decisions.
///
/// The only way a decision is produced is `answer(id:with:)`, and it only accepts an answer
/// that is valid for that exact question.
public struct PermissionBroker {
    public private(set) var pending: [PendingQuestion] = []
    private var nextID = 1

    /// The most options that fit on the bar next to the question text.
    static let maxChoices = 4
    /// A button must show its whole label; a shortened one could be mistaken for another option.
    static let maxChoiceLabelLength = 22
    /// All the buttons together must leave room for the question itself.
    static let maxChoiceLabelTotal = 48

    public init() {}

    /// The question to show: oldest first.
    public var current: PendingQuestion? { pending.first }

    @discardableResult
    public mutating func add(_ event: HookEvent, at now: Date) -> PendingQuestion {
        let toolName = event.toolName ?? "Tool"
        let shortened = event.payload[HookPayload.shortenedKey]?.bool == true
        let (title, detail, symbol, kind) = Self.present(toolName: toolName, input: event.toolInput, shortened: shortened)
        let question = PendingQuestion(
            id: nextID,
            sessionID: event.sessionID,
            agentID: event.agentID,
            project: Format.projectName(cwd: event.cwd),
            toolName: toolName,
            title: title,
            detail: detail,
            symbol: symbol,
            kind: kind,
            receivedAt: now,
            toolInput: event.toolInput
        )
        nextID += 1
        pending.append(question)
        return question
    }

    /// Applies a tap. Returns nil (and changes nothing) if the question is gone or the answer does not fit it.
    public mutating func answer(id: Int, with answer: QuestionAnswer) -> HookDecision? {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
        let question = pending[index]
        let decision: HookDecision
        switch (question.kind, answer) {
        case (.permission, .yes):
            decision = .allow(updatedInput: nil)
        case (.permission, .no):
            decision = .deny(message: HookDecision.defaultDenyMessage)
        case (.choice(let text, let options), .choose(let label)) where options.contains(label):
            // Claude Code expects the original questions back, plus the chosen label keyed by question text.
            decision = .allow(updatedInput: .object([
                "questions": question.toolInput?["questions"] ?? .array([]),
                "answers": .object([text: .string(label)]),
            ]))
        default:
            return nil
        }
        pending.remove(at: index)
        return decision
    }

    /// Drops a question without deciding it (dismissed on the bar, or the hook went away).
    @discardableResult
    public mutating func remove(id: Int) -> Bool {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return false }
        pending.remove(at: index)
        return true
    }

    /// Looks at later events for signs that a question was answered in Claude itself.
    /// Returns the ids that were dropped.
    public mutating func observe(_ event: HookEvent, at now: Date) -> [Int] {
        let resolved: [PendingQuestion]
        switch event.kind {
        case .postToolUse, .postToolUseFailure, .permissionDenied:
            resolved = pending.filter {
                $0.sessionID == event.sessionID && $0.toolName == event.toolName
                    && Self.sameCall($0.toolName, asked: $0.toolInput, finished: event.toolInput)
            }
        case .stop, .stopFailure, .userPromptSubmit, .sessionEnd:
            resolved = pending.filter { $0.sessionID == event.sessionID }
        case .preToolUse:
            // The same agent starting another tool means it is no longer waiting. Tools launched in
            // the same batch as the question arrive within moments, so give those a grace period.
            resolved = pending.filter {
                $0.sessionID == event.sessionID && $0.agentID == event.agentID
                    && now.timeIntervalSince($0.receivedAt) >= 2
            }
        default:
            resolved = []
        }
        let ids = resolved.map(\.id)
        pending.removeAll { ids.contains($0.id) }
        return ids
    }

    /// Whether a finished tool call is the one a question was about. An answered question comes
    /// back with the chosen answers added to its input, so only the questions are compared.
    private static func sameCall(_ toolName: String, asked: JSONValue?, finished: JSONValue?) -> Bool {
        if toolName == "AskUserQuestion", let questions = asked?["questions"] {
            return questions == finished?["questions"]
        }
        return asked == finished
    }

    private static func present(toolName: String, input: JSONValue?, shortened: Bool) -> (String, String, String, PendingQuestion.Kind) {
        switch toolName {
        case "AskUserQuestion":
            let questions = input?["questions"]?.array ?? []
            let first = questions.first
            let text = Format.oneLine(first?["question"]?.string ?? "")
            let header = Format.oneLine(first?["header"]?.string ?? "")
            let title = header.isEmpty ? "Question" : header
            let labels = (first?["options"]?.array ?? []).compactMap { $0["label"]?.string }.filter { !$0.isEmpty }
            let answerable = questions.count == 1
                && first?["multiSelect"]?.bool != true
                && !text.isEmpty
                && (2...maxChoices).contains(labels.count)
                && Set(labels).count == labels.count
                && labels.count == (first?["options"]?.array ?? []).count
                && labels.allSatisfy { $0.count <= maxChoiceLabelLength && Format.oneLine($0) == $0 }
                && labels.map(\.count).reduce(0, +) <= maxChoiceLabelTotal
            if answerable {
                return (title, text, "questionmark.bubble", .choice(question: first?["question"]?.string ?? text, options: labels))
            }
            let more = questions.count > 1 ? " (+\(questions.count - 1) more)" : ""
            return (title, text + more, "questionmark.bubble", .info)

        case "ExitPlanMode":
            return ("Plan ready", "Review it in Claude", "list.bullet.rectangle", .info)

        default:
            let summary = PermissionSummary.describe(toolName: toolName, input: input)
            if shortened {
                // Part of this call never reached the app, so it cannot all be shown. Whatever
                // gets a Yes button has to be readable in full; this one is decided in Claude.
                return (summary.title + " · too long to show here", summary.detail, summary.symbol, .info)
            }
            return (summary.title, summary.detail, summary.symbol, .permission)
        }
    }
}
