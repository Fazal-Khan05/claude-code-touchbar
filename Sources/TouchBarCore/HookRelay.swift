import Foundation

public enum HookPayload {
    static let maxStringLength = 2_000
    /// Set on a payload when something in it was shortened. The app uses it to withhold the
    /// Yes button: a command that cannot be read in full must be decided in Claude itself.
    public static let shortenedKey = "ctb_shortened"

    /// Trims a hook payload to what the app needs before it goes over the socket: tool results are
    /// dropped and very long top-level tool arguments (file contents, giant commands) are shortened.
    ///
    /// The shortening depends only on the argument itself, so the same call slims to the same value
    /// every time. Nested values — such as a question list — are never altered.
    public static func slimmed(_ payload: JSONValue) -> JSONValue {
        guard case .object(var root) = payload else { return payload }
        root["tool_response"] = nil
        root[shortenedKey] = nil // only this function may set it
        if case .object(var input)? = root["tool_input"] {
            for (key, value) in input {
                guard case .string(let text) = value, text.count > maxStringLength else { continue }
                input[key] = .string(String(text.prefix(maxStringLength)) + "…(+\(text.count - maxStringLength) more)")
                root[shortenedKey] = .bool(true)
            }
            root["tool_input"] = .object(input)
        }
        return .object(root)
    }
}

/// What the `ctb hook` helper does: pass the event to the app and, for a permission request only,
/// wait for the answer tapped on the Touch Bar.
public enum HookRelay {
    public struct Result: Equatable {
        /// Text to print for Claude Code, or nil to print nothing.
        public var output: String?
        /// Whether the app received the event.
        public var delivered: Bool
    }

    public static func relay(input: Data, socketPath: String, waitForAnswer: TimeInterval) -> Result {
        guard let payload = JSONValue.parse(input), HookEvent(payload: payload) != nil else {
            return Result(output: nil, delivered: false)
        }
        let message = ClientMessage.hook(HookPayload.slimmed(payload))
        guard let fd = UnixSocket.connect(path: socketPath) else {
            return Result(output: nil, delivered: false)
        }
        defer { UnixSocket.close(fd) }
        guard UnixSocket.writeLine(fd, message.wire()) else {
            return Result(output: nil, delivered: false)
        }
        guard message.expectsReply else {
            return Result(output: nil, delivered: true)
        }
        // No reply, a hang-up, a timeout or anything malformed all end in `.none`: nothing is
        // printed and Claude Code's own permission dialog decides.
        guard let reply = UnixSocket.readLine(fd, timeout: waitForAnswer) else {
            return Result(output: nil, delivered: true)
        }
        return Result(output: HookDecision(wire: reply).hookOutput(), delivered: true)
    }

    /// Sends a message that expects one line back (status queries, plan updates).
    public static func request(_ message: ClientMessage, socketPath: String, timeout: TimeInterval) -> String? {
        guard let fd = UnixSocket.connect(path: socketPath) else { return nil }
        defer { UnixSocket.close(fd) }
        guard UnixSocket.writeLine(fd, message.wire()) else { return nil }
        guard message.expectsReply else { return "" }
        return UnixSocket.readLine(fd, timeout: timeout)
    }
}

/// The text printed in the terminal status line (the app gets the full JSON separately).
public enum StatusLineText {
    public static func render(_ payload: JSONValue) -> String {
        var parts = [payload["model"]?["display_name"]?.string ?? "Claude"]
        if let context = payload["context_window"]?["used_percentage"]?.double {
            parts.append("ctx \(UsageSummary.percentText(context))")
        }
        if let session = payload["rate_limits"]?["five_hour"]?["used_percentage"]?.double {
            parts.append("5h \(UsageSummary.percentText(session))")
        }
        if let weekly = payload["rate_limits"]?["seven_day"]?["used_percentage"]?.double {
            parts.append("wk \(UsageSummary.percentText(weekly))")
        }
        return parts.joined(separator: " · ")
    }
}

/// Ignores taps that land in the instant a question appears: the bar can change under a finger
/// that was aiming at something else, and that must never count as an answer.
public enum TapGuard {
    public static let settleTime: TimeInterval = 0.7

    public static func accepts(tapAt: Date, shownAt: Date?) -> Bool {
        guard let shownAt else { return false }
        return tapAt.timeIntervalSince(shownAt) >= settleTime
    }
}

/// Careful edits to a JSON settings file: parse first, back up, then write atomically.
public enum SettingsFile {
    public enum Outcome: Equatable {
        case changed, unchanged
    }

    public enum Failure: Error, Equatable {
        /// The file exists but is not valid JSON; it was not touched.
        case unreadable
        /// The change could not be applied to these settings; the file was not touched.
        case rejected
        /// The file holds a value (such as a very large number) that would not come back
        /// identical after being rewritten; it was not touched.
        case wouldAlterValues
        /// Another program kept changing the file; it was not touched.
        case busy
    }

    /// True if every value in `data` survives this app's parse-and-rewrite unchanged.
    private static func survivesRewrite(_ data: Data, _ parsed: JSONValue) -> Bool {
        guard let before = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? NSObject,
              let after = try? JSONSerialization.jsonObject(with: Data(parsed.serialized().utf8), options: [.fragmentsAllowed]) as? NSObject
        else { return false }
        return before.isEqual(after)
    }

    @discardableResult
    public static func update(at url: URL, _ transform: (JSONValue) -> JSONValue?) throws -> Outcome {
        let fileManager = FileManager.default
        // A settings file kept in a dotfiles repo is a symlink. Write to what it points at;
        // an atomic write to the link itself would replace the link with a plain file.
        let isLink = (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
        let target = isLink ? url.resolvingSymlinksInPath() : url

        for _ in 0..<3 {
            let existing = fileManager.contents(atPath: target.path)
            let current: JSONValue
            if let existing, !String(decoding: existing, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsed = JSONValue.parse(existing) else { throw Failure.unreadable }
                guard survivesRewrite(existing, parsed) else { throw Failure.wouldAlterValues }
                current = parsed
            } else {
                current = .object([:])
            }

            guard let updated = transform(current) else { throw Failure.rejected }
            if updated == current, existing != nil { return .unchanged }

            // Claude Code writes this file too. If it changed while the edit was being worked
            // out, start again from the new contents rather than overwrite them.
            guard fileManager.contents(atPath: target.path) == existing else { continue }

            if let existing {
                let stamp = DateFormatter()
                stamp.dateFormat = "yyyyMMdd-HHmmss"
                stamp.locale = Locale(identifier: "en_US_POSIX")
                let backup = url.deletingLastPathComponent()
                    .appendingPathComponent("\(url.lastPathComponent).bak-touchbar-\(stamp.string(from: Date()))")
                try existing.write(to: backup)
            } else {
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try Data((updated.serialized(pretty: true) + "\n").utf8).write(to: target, options: .atomic)
            return .changed
        }
        throw Failure.busy
    }
}
