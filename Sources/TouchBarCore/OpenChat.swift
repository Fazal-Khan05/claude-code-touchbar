import Foundation

/// One chat in the Claude desktop app, read from the file the app keeps for it in
/// `~/Library/Application Support/Claude/claude-code-sessions/<org>/<user>/local_<id>.json`.
///
/// That file is the app's own and undocumented; only these fields are read, and anything that
/// does not look like a chat is ignored. If the format changes, the bar falls back to picking the
/// busiest session, as it did before it knew about chats.
public struct DesktopChat: Equatable {
    public let id: String
    public let title: String
    /// The Claude Code session ids this chat has run under, newest first. Hooks report these;
    /// a chat that was rewound or restarted keeps answering to its earlier ones.
    public let sessionIDs: [String]
    /// When the chat was last brought to the front in the app.
    public let lastFocusedAt: Date?
    public let cwd: String?
    public let isArchived: Bool

    public init?(json: Data) {
        guard let value = JSONValue.parse(json), case .object = value,
              let current = value["cliSessionId"]?.string, !current.isEmpty
        else { return nil }
        let prior = (value["priorCliSessionIds"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty && $0 != current }
        let cwd = value["cwd"]?.string
        let title = Format.oneLine(value["title"]?.string ?? "")
        self.id = value["sessionId"]?.string ?? current
        self.title = title.isEmpty ? Format.projectName(cwd: cwd) : title
        self.sessionIDs = [current] + prior
        self.lastFocusedAt = value["lastFocusedAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1_000) }
        self.cwd = cwd
        self.isArchived = value["isArchived"]?.bool ?? false
    }
}

public enum DesktopChats {
    /// The chat you have open: the one brought to the front most recently.
    public static func open(in chats: [DesktopChat]) -> DesktopChat? {
        chats.filter { !$0.isArchived && $0.lastFocusedAt != nil }
            .max { ($0.lastFocusedAt ?? .distantPast) < ($1.lastFocusedAt ?? .distantPast) }
    }

    public static func title(forSession id: String, in chats: [DesktopChat]) -> String? {
        chats.first { $0.sessionIDs.contains(id) }?.title
    }
}

/// Reads the desktop app's chat files, re-reading only the ones that changed since the last scan.
public final class DesktopChatScanner {
    private let root: URL
    private var cache: [String: (modified: Date, chat: DesktopChat?)] = [:]

    public init(root: URL) {
        self.root = root
    }

    public func scan() -> [DesktopChat] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
            cache = [:]
            return []
        }
        var seen: [String: (modified: Date, chat: DesktopChat?)] = [:]
        for case let url as URL in enumerator where url.pathExtension == "json" && url.lastPathComponent.hasPrefix("local_") {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let modified = values.contentModificationDate ?? .distantPast
            if let cached = cache[url.path], cached.modified == modified {
                seen[url.path] = cached
                continue
            }
            let chat = (try? Data(contentsOf: url)).flatMap(DesktopChat.init(json:))
            seen[url.path] = (modified, chat)
        }
        cache = seen
        return seen.values.compactMap(\.chat)
    }
}

extension ActivityStore {
    /// The session the bar should show.
    ///
    /// A question from any chat comes first, because that chat cannot go on until it is answered.
    /// After that it is the chat open in the Claude app, busy or not. Without one (the app is not
    /// running, or only terminal sessions exist) the busiest session is shown, as `focused` does.
    public func current(openChat: DesktopChat?) -> SessionActivity? {
        let blocked = sessions.values.filter(\.isBlockedOnUser)
        if let chat = openChat, let own = blocked.first(where: { chat.sessionIDs.contains($0.sessionID) }) {
            return own
        }
        if let first = blocked.max(by: { $0.lastEventAt < $1.lastEventAt }) {
            return first
        }
        guard let chat = openChat else { return focused }
        // A rewound chat may still be reporting under an earlier id; use whichever was heard from last.
        let known = chat.sessionIDs.compactMap { sessions[$0] }
        if let latest = known.max(by: { $0.lastEventAt < $1.lastEventAt }) {
            return latest
        }
        var quiet = SessionActivity(sessionID: chat.sessionIDs[0], at: .distantPast)
        quiet.cwd = chat.cwd
        quiet.project = Format.projectName(cwd: chat.cwd)
        return quiet
    }

    /// How many sessions other than `id` are working.
    public func workingCount(excluding id: String?) -> Int {
        sessions.values.filter { $0.isWorking && $0.sessionID != id }.count
    }
}

/// Claude Code's pixel mascot, as it sits on the prompt box in the Claude app: an orange body with
/// two eyes, two arms and four legs. `#` is body, `o` an eye, `.` empty. Frames after the first are
/// a walking step, used while Claude is working.
public enum Mascot {
    public struct Cell: Equatable {
        public let column: Int
        public let row: Int
        public let isEye: Bool
    }

    public static let columns = 12
    public static let rows = 8

    public static let frames: [[String]] = [
        [
            "..########..",
            "..#o####o#..",
            "############",
            "############",
            "..########..",
            "..########..",
            "..#.#..#.#..",
            "..#.#..#.#..",
        ],
        [
            "..########..",
            "..#o####o#..",
            "############",
            "############",
            "..########..",
            "..########..",
            "...#.#..#.#.",
            "..#.#..#.#..",
        ],
    ]

    public static func cells(frame: Int) -> [Cell] {
        let count = frames.count
        let rows = frames[((frame % count) + count) % count]
        var out: [Cell] = []
        for (row, line) in rows.enumerated() {
            for (column, mark) in line.enumerated() where mark != "." {
                out.append(Cell(column: column, row: row, isEye: mark == "o"))
            }
        }
        return out
    }
}
