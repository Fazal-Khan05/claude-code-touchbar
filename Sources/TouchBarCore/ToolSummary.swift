import Foundation

/// A short, glanceable description of a tool call: "Running — Run the test suite".
public struct ToolDescription: Equatable {
    public var verb: String
    public var detail: String
    /// SF Symbol name.
    public var symbol: String

    public init(verb: String, detail: String, symbol: String) {
        self.verb = verb
        self.detail = detail
        self.symbol = symbol
    }
}

/// Splits `mcp__server__tool_name` into its parts.
struct MCPToolName {
    let server: String
    let tool: String

    init?(_ name: String) {
        guard name.hasPrefix("mcp__") else { return nil }
        let rest = name.dropFirst(5)
        guard let split = rest.range(of: "__") else { return nil }
        server = String(rest[..<split.lowerBound])
        tool = String(rest[split.upperBound...])
        guard !server.isEmpty, !tool.isEmpty else { return nil }
    }

    /// "update_plan" → "update plan"
    var readableTool: String {
        tool.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
    }

    /// Connector servers are sometimes named by a UUID, which tells the reader nothing.
    var readableServer: String {
        UUID(uuidString: server) == nil ? server : ""
    }
}

/// What to show while a tool runs. Written for a glance, so it favours Claude's own
/// one-line description over raw arguments. (Permission prompts use `PermissionSummary` instead.)
public enum ToolSummary {
    public static func describe(toolName: String, input: JSONValue?) -> ToolDescription {
        func text(_ key: String) -> String { Format.oneLine(input?[key]?.string ?? "") }

        switch toolName {
        case "Bash":
            let described = text("description")
            return ToolDescription(verb: "Running", detail: described.isEmpty ? text("command") : described, symbol: "terminal")
        case "BashOutput", "TaskOutput":
            return ToolDescription(verb: "Reading output", detail: "", symbol: "terminal")
        case "Read":
            return ToolDescription(verb: "Reading", detail: Format.fileName(input?["file_path"]?.string), symbol: "doc.text")
        case "Edit", "MultiEdit":
            return ToolDescription(verb: "Editing", detail: Format.fileName(input?["file_path"]?.string), symbol: "pencil")
        case "Write":
            return ToolDescription(verb: "Writing", detail: Format.fileName(input?["file_path"]?.string), symbol: "square.and.pencil")
        case "NotebookEdit":
            return ToolDescription(verb: "Editing", detail: Format.fileName(input?["notebook_path"]?.string), symbol: "pencil")
        case "Grep":
            return ToolDescription(verb: "Searching", detail: text("pattern"), symbol: "magnifyingglass")
        case "Glob":
            return ToolDescription(verb: "Finding", detail: text("pattern"), symbol: "magnifyingglass")
        case "ToolSearch":
            return ToolDescription(verb: "Finding tools", detail: text("query"), symbol: "magnifyingglass")
        case "WebFetch":
            let url = text("url")
            return ToolDescription(verb: "Fetching", detail: URL(string: url)?.host ?? url, symbol: "globe")
        case "WebSearch":
            return ToolDescription(verb: "Searching web", detail: text("query"), symbol: "globe")
        case "Agent", "Task":
            let described = text("description")
            return ToolDescription(verb: "Agent", detail: described.isEmpty ? text("subagent_type") : described, symbol: "person.2")
        case "Skill":
            return ToolDescription(verb: "Skill", detail: text("skill"), symbol: "sparkles")
        case "TodoWrite":
            return ToolDescription(verb: "Planning", detail: "", symbol: "checklist")
        case "AskUserQuestion":
            let question = Format.oneLine(input?["questions"]?[0]?["question"]?.string ?? "")
            return ToolDescription(verb: "Asking", detail: question, symbol: "questionmark.bubble")
        case "ExitPlanMode":
            return ToolDescription(verb: "Plan ready", detail: "", symbol: "list.bullet.rectangle")
        default:
            if let mcp = MCPToolName(toolName) {
                let readable = mcp.readableTool
                let verb = readable.prefix(1).uppercased() + readable.dropFirst()
                return ToolDescription(verb: verb, detail: mcp.readableServer, symbol: "puzzlepiece.extension")
            }
            return ToolDescription(verb: toolName, detail: "", symbol: "wrench.and.screwdriver")
        }
    }
}

/// What to show when Claude asks permission. Unlike `ToolSummary` this shows what will actually
/// happen (the real command, the full path), never the model's own description of it.
public enum PermissionSummary {
    public static func describe(toolName: String, input: JSONValue?) -> (title: String, detail: String, symbol: String) {
        func text(_ key: String) -> String { Format.oneLine(input?[key]?.string ?? "") }
        var arguments: String {
            guard let input, input != .object([:]), input != .null else { return "" }
            return input.serialized()
        }

        switch toolName {
        case "Bash":
            return ("Bash", text("command"), "terminal")
        case "Read":
            return ("Read", text("file_path"), "doc.text")
        case "Edit", "MultiEdit":
            return (toolName, text("file_path"), "pencil")
        case "Write":
            return ("Write", text("file_path"), "square.and.pencil")
        case "NotebookEdit":
            return ("NotebookEdit", text("notebook_path"), "pencil")
        case "WebFetch":
            return ("WebFetch", text("url"), "globe")
        case "WebSearch":
            return ("WebSearch", text("query"), "globe")
        case "Agent", "Task":
            return ("Agent", text("description"), "person.2")
        case "Skill":
            return ("Skill", text("skill"), "sparkles")
        default:
            if let mcp = MCPToolName(toolName) {
                let server = mcp.readableServer
                let title = server.isEmpty ? mcp.readableTool : "\(server) · \(mcp.readableTool)"
                return (title, arguments, "puzzlepiece.extension")
            }
            return (toolName, arguments, "wrench.and.screwdriver")
        }
    }
}
