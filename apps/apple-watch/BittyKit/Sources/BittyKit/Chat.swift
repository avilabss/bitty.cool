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
/// message is noted seen only with its line. Only a missing file is an empty
/// chat: one that can't be locked, read or written throws, so a failed read
/// never becomes a write that replaces the chat.
public final class ChatFile: Sendable {
    public let url: URL
    public let kept: Int

    private struct Stored: Codable, Equatable {
        var lines: [Line] = []
        var seen: [String] = []
    }

    public init(url: URL, kept: Int = 100) {
        self.url = url
        self.kept = kept
    }

    public func lines() throws -> [Line] {
        try locked { $0.lines }
    }

    /// Adds `line`; gives the chat as it is now.
    @discardableResult
    public func append(_ line: Line) throws -> [Line] {
        try locked { stored in
            stored.lines = Array((stored.lines + [line]).suffix(kept))
            return stored.lines
        }
    }

    /// A message from Bitty, into the chat once: one delivered twice, or
    /// both pushed and fetched, shows once. False when it was there already.
    public func add(message id: String, title: String, text: String) throws -> Bool {
        try locked { stored in
            guard let seen = Pushed.remember(stored.seen, id: id) else { return false }
            stored.seen = seen
            stored.lines = Array((stored.lines + [Line(mine: false, text: title == "Bitty" ? text : "\(title)\n\n\(text)")]).suffix(kept))
            return true
        }
    }

    /// The lines go; the ids seen stay, so a message fetched again doesn't
    /// return. A chat that can't be read is replaced by an empty one: what
    /// it held goes either way.
    public func clear() throws {
        try locked(unreadable: Stored()) { $0.lines = [] }
    }

    /// Runs `change` on what's stored, holding the lock, and writes it back
    /// whole when it changed (a rename, so a reader never sees half a file).
    private func locked<T>(unreadable: Stored? = nil, _ change: (inout Stored) -> T) throws -> T {
        let lock = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw CocoaError(.fileLocking) }
        defer { flock(lock, LOCK_UN) }
        // nil: what's on disk isn't a chat, and is replaced whatever the change
        let before: Stored?
        do {
            before = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            before = Stored()
        } catch {
            guard unreadable != nil else { throw error }
            before = nil
        }
        var stored = before ?? unreadable ?? Stored()
        let given = change(&stored)
        if stored != before { try JSONEncoder().encode(stored).write(to: url, options: .atomic) }
        return given
    }
}
