import Foundation

/// A server-sent events stream read line by line (the HTML standard's
/// parsing, the parts a run's stream uses): `data:` lines joined, `id:` kept
/// (a stream picked up again sends it back as `Last-Event-ID`), comments such
/// as `: keepalive` skipped, a blank line ending each event.
public struct EventStream: Sendable {
    public struct Event: Equatable, Sendable {
        /// the event's id, or the last one sent before it: the standard keeps
        /// it across events
        public var id: String?
        public var data: String
    }

    private var data: [String] = []
    private var lastId: String?

    public init(lastId: String? = nil) {
        self.lastId = lastId
    }

    /// Takes one line, without its line break; gives the event it ended, if any.
    public mutating func line(_ line: String) -> Event? {
        if line.isEmpty {
            defer { data = [] }
            guard !data.isEmpty else { return nil }
            return Event(id: lastId, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "data": data.append(String(value))
        // an id with a NUL is ignored, as the standard says
        case "id" where !value.contains("\0"): lastId = String(value)
        default: break
        }
        return nil
    }
}
