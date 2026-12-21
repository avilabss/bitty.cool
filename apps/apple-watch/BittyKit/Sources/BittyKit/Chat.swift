import Foundation

/// A line of the chat: who said it, and what.
public struct Line: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var mine: Bool
    public var text: String

    public init(mine: Bool, text: String) {
        self.mine = mine
        self.text = text
    }
}

/// The chat (its last `kept` lines) and the ids of the pushes seen, in one
/// file two processes write: the app, and its notification extension adding
/// a message it opened. Each change reads, changes and writes the file under
/// a lock both take (`flock`), so neither loses the other's lines, and a
/// message is noted seen only with its line.
public final class ChatFile: Sendable {
    public let url: URL
    public let kept: Int

    private struct Stored: Codable {
        var lines: [Line] = []
        var seen: [String] = []
    }

    public init(url: URL, kept: Int = 100) {
        self.url = url
        self.kept = kept
    }

    public func lines() -> [Line] {
        locked(writing: false) { $0.lines }
    }

    /// Adds `line`; gives the chat as it is now.
    @discardableResult
    public func append(_ line: Line) -> [Line] {
        locked { stored in
            stored.lines = Array((stored.lines + [line]).suffix(kept))
            return stored.lines
        }
    }

    /// A message from Bitty, into the chat once: one delivered twice, or
    /// both pushed and fetched, shows once. False when it was there already.
    public func add(message id: String, title: String, text: String) -> Bool {
        locked { stored in
            guard let seen = Pushed.remember(stored.seen, id: id) else { return false }
            stored.seen = seen
            stored.lines = Array((stored.lines + [Line(mine: false, text: title == "Bitty" ? text : "\(title)\n\n\(text)")]).suffix(kept))
            return true
        }
    }

    /// The lines go; the ids seen stay, so a message fetched again doesn't return.
    public func clear() {
        locked { $0.lines = [] }
    }

    /// Runs `change` on what's stored, holding the lock, and writes it back
    /// whole (a rename, so a reader never sees half a file). Unreadable is
    /// taken as empty: the chat is a convenience, never the record.
    private func locked<T>(writing: Bool = true, _ change: (inout Stored) -> T) -> T {
        let lock = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        if lock >= 0 { flock(lock, LOCK_EX) }
        defer {
            if lock >= 0 {
                flock(lock, LOCK_UN)
                close(lock)
            }
        }
        var stored = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
        let given = change(&stored)
        if writing { try? JSONEncoder().encode(stored).write(to: url, options: .atomic) }
        return given
    }
}
