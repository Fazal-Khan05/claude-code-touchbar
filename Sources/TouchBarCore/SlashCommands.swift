import Foundation

/// What a tap on a command chip types into Claude.
public struct KeystrokePlan: Equatable {
    public var text: String
    /// Whether Return is pressed afterwards.
    public var submit: Bool

    public init(text: String, submit: Bool) {
        self.text = text
        self.submit = submit
    }
}

public struct SlashCommand: Equatable, Hashable {
    public enum Source: Equatable, Hashable {
        case builtin, user, project, skill
        case plugin(String)
    }

    public enum Arguments: Equatable, Hashable {
        case none, optional, required
    }

    /// Without the leading slash, e.g. "compact" or "superpowers:brainstorming".
    public var name: String
    public var summary: String
    public var source: Source
    public var arguments: Arguments

    public init(name: String, summary: String, source: Source, arguments: Arguments) {
        self.name = name
        self.summary = summary
        self.source = source
        self.arguments = arguments
    }

    public var display: String { "/" + name }

    /// Whether `name` is safe to type as keystrokes: letters, digits and `_ . : -`, starting with
    /// a letter or digit. Names are read from files, including a project's own `.claude` folder,
    /// and a tap types them into whatever has the keyboard, so nothing else is accepted.
    public static func isPlainName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, name.unicodeScalars.count <= 80 else { return false }
        func alphanumeric(_ s: Unicode.Scalar) -> Bool {
            (0x30...0x39).contains(s.value) || (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
        }
        guard alphanumeric(first) else { return false }
        return name.unicodeScalars.allSatisfy { alphanumeric($0) || $0 == "_" || $0 == "." || $0 == ":" || $0 == "-" }
    }

    /// Commands that end or wipe the session are typed for the user to confirm with Return,
    /// so one stray tap on a touch strip cannot throw work away.
    static let typeOnly: Set<String> = ["clear", "reset", "new", "exit", "quit", "logout", "rewind", "undo", "checkpoint", "restart", "stop"]

    public var tapPlan: KeystrokePlan {
        if arguments == .required { return KeystrokePlan(text: display + " ", submit: false) }
        if Self.typeOnly.contains(name) { return KeystrokePlan(text: display, submit: false) }
        return KeystrokePlan(text: display, submit: true)
    }
}

/// Reads the `---` block at the top of a command or skill file. Only the flat `key: value`
/// subset those files use is supported; this is not a YAML parser.
public enum Frontmatter {
    public static func parse(_ text: String) -> [String: String] {
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return [:] }

        var out: [String: String] = [:]
        var i = 1
        while i < end {
            let line = lines[i]
            i += 1
            guard let first = line.first, !first.isWhitespace, first != "#", let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.isEmpty || [">", "|", ">-", "|-", ">+", "|+"].contains(value) {
                // Folded or block value: the indented lines that follow.
                var parts: [String] = []
                while i < end, lines[i].first?.isWhitespace ?? true {
                    let part = lines[i].trimmingCharacters(in: .whitespaces)
                    if !part.isEmpty { parts.append(part) }
                    i += 1
                }
                value = parts.joined(separator: " ")
            }
            out[key] = unquote(value)
        }
        return out
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else { return value }
        return String(value.dropFirst().dropLast())
    }
}

/// Finds every slash command available to the user on disk.
public struct CommandDiscovery {
    private let home: URL
    private let fileManager = FileManager.default
    static let maxSummaryLength = 90

    /// `claudeHome` is normally `~/.claude`.
    public init(claudeHome: URL) {
        self.home = claudeHome
    }

    public func userCommands() -> [SlashCommand] {
        commands(in: home.appendingPathComponent("commands"), source: .user, prefix: "")
    }

    public func userSkills() -> [SlashCommand] {
        skills(in: home.appendingPathComponent("skills"), source: .skill, prefix: "")
    }

    public func projectCommands(projectDirectory: URL) -> [SlashCommand] {
        let base = projectDirectory.appendingPathComponent(".claude")
        // A session started in the home folder would otherwise list the user's commands twice.
        guard base.standardizedFileURL.path != home.standardizedFileURL.path else { return [] }
        let found = commands(in: base.appendingPathComponent("commands"), source: .project, prefix: "")
            + skills(in: base.appendingPathComponent("skills"), source: .project, prefix: "")
        return found.sorted { $0.name < $1.name }
    }

    /// Commands and skills of plugins that are both installed and enabled.
    public func pluginCommands() -> [SlashCommand] {
        guard let installed = json(home.appendingPathComponent("plugins/installed_plugins.json"))?["plugins"]?.object else { return [] }
        let enabled = json(home.appendingPathComponent("settings.json"))?["enabledPlugins"]?.object ?? [:]
        var out: [SlashCommand] = []
        for (key, installs) in installed where enabled[key] == .bool(true) {
            let plugin = key.split(separator: "@").first.map(String.init) ?? key
            guard let path = (installs.array ?? []).compactMap({ $0["installPath"]?.string }).first(where: { fileManager.fileExists(atPath: $0) })
            else { continue }
            let root = URL(fileURLWithPath: path)
            out += commands(in: root.appendingPathComponent("commands"), source: .plugin(plugin), prefix: plugin + ":")
            out += skills(in: root.appendingPathComponent("skills"), source: .plugin(plugin), prefix: plugin + ":")
        }
        return out.sorted { $0.name < $1.name }
    }

    /// Everything, one entry per name. The user's own definition wins over a built-in of the same name.
    public func all(projectDirectory: URL?) -> [SlashCommand] {
        var seen = Set<String>()
        var out: [SlashCommand] = []
        let project = projectDirectory.map { projectCommands(projectDirectory: $0) } ?? []
        for command in userCommands() + project + userSkills() + pluginCommands() + BuiltinCommands.all
        where seen.insert(command.name).inserted {
            out.append(command)
        }
        return out
    }

    // MARK: Reading files

    private func commands(in directory: URL, source: SlashCommand.Source, prefix: String) -> [SlashCommand] {
        guard let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        var out: [SlashCommand] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "md" {
            let name = url.deletingPathExtension().lastPathComponent
            if let command = command(file: url, name: prefix + name, source: source) { out.append(command) }
        }
        return out.sorted { $0.name < $1.name }
    }

    private func skills(in directory: URL, source: SlashCommand.Source, prefix: String) -> [SlashCommand] {
        guard let entries = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        var out: [SlashCommand] = []
        for entry in entries {
            let file = entry.appendingPathComponent("SKILL.md")
            guard let text = read(file) else { continue }
            let declared = Frontmatter.parse(text)["name"] ?? ""
            let name = declared.isEmpty ? entry.lastPathComponent : declared
            if let command = command(text: text, name: prefix + name, source: source) { out.append(command) }
        }
        return out.sorted { $0.name < $1.name }
    }

    private func command(file: URL, name: String, source: SlashCommand.Source) -> SlashCommand? {
        guard let text = read(file) else { return nil }
        return command(text: text, name: name, source: source)
    }

    private func command(text: String, name: String, source: SlashCommand.Source) -> SlashCommand? {
        guard SlashCommand.isPlainName(name) else { return nil }
        let meta = Frontmatter.parse(text)
        if meta["user-invocable"]?.lowercased() == "false" { return nil }

        let body = Self.body(of: text)
        var summary = meta["description"] ?? ""
        if summary.isEmpty {
            summary = body.split(separator: "\n").lazy
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t")) }
                .first { !$0.isEmpty } ?? ""
        }

        let hint = meta["argument-hint"] ?? ""
        let arguments: SlashCommand.Arguments
        if !hint.isEmpty {
            arguments = hint.hasPrefix("[") ? .optional : .required
        } else if body.contains("$ARGUMENTS") || body.range(of: #"\$[1-9]"#, options: .regularExpression) != nil {
            arguments = .optional
        } else {
            arguments = .none
        }
        return SlashCommand(name: name, summary: Format.truncateEnd(Format.oneLine(summary), max: Self.maxSummaryLength), source: source, arguments: arguments)
    }

    private static func body(of text: String) -> String {
        guard text.hasPrefix("---") else { return text }
        let lines = text.components(separatedBy: "\n")
        guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "---" }) else { return text }
        return lines[(end + 1)...].joined(separator: "\n")
    }

    /// Only the head of the file is needed, and skill files can be long.
    private func read(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return String(decoding: handle.readData(ofLength: 32 * 1024), as: UTF8.self)
    }

    private func json(_ url: URL) -> JSONValue? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return JSONValue.parse(data)
    }
}

public enum CommandRanking {
    /// Built-ins people reach for most, shown first.
    static let everyday = ["compact", "usage", "context", "clear", "model", "plan", "code-review", "resume", "rewind",
                           "effort", "fast", "init", "memory", "mcp", "diff", "recap", "export", "help"]

    /// Recently tapped first, then everyday built-ins, then the user's own commands, then everything else.
    public static func ordered(_ commands: [SlashCommand], recent: [String]) -> [SlashCommand] {
        var byName: [String: SlashCommand] = [:]
        for command in commands where byName[command.name] == nil { byName[command.name] = command }

        var out: [SlashCommand] = []
        func take(_ name: String) {
            if let command = byName.removeValue(forKey: name) { out.append(command) }
        }
        recent.forEach(take)
        everyday.forEach(take)

        func group(_ command: SlashCommand) -> Int {
            switch command.source {
            case .user: return 0
            case .project: return 1
            case .skill: return 2
            case .plugin: return 3
            case .builtin: return 4
            }
        }
        out += byName.values.sorted { a, b in
            group(a) != group(b) ? group(a) < group(b) : a.name < b.name
        }
        return out
    }

    public static func remember(_ name: String, in recent: [String], limit: Int = 12) -> [String] {
        Array(([name] + recent.filter { $0 != name }).prefix(limit))
    }
}
