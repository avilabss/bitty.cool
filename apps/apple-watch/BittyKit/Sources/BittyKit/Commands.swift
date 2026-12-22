import Foundation

/// One of the commands Bitty proposed: what it does, what to say for it, the
/// command it runs and whether it's switched on.
public struct Proposed: Equatable, Sendable, Identifiable {
    public var id: String
    public var description: String
    public var saidAs: [String]
    public var command: String
    public var enabled: Bool
}

/// What Bitty's server does at once, without asking the assistant: command
/// ids by the phrase that runs them, Bitty's approved commands and her
/// proposals waiting for the user, and how a home command starts (for Home
/// Assistant's own assistant).
public struct Known: Equatable, Sendable {
    public var phrases: [String: String] = [:]
    public var approved: [Proposed] = []
    public var proposals: [Proposed] = []
    public var homeStarts: [String] = []

    public init() {}

    /// The command `words` run, if they are exactly one of its phrases.
    public func match(_ words: String) -> String? { phrases[Known.said(words)] }

    /// Whether `words` start like a home command: worth asking Home Assistant
    /// before the assistant. The server sends the starts as `said` writes them.
    public func mightBeHome(_ words: String) -> Bool {
        let phrase = Known.said(words)
        return homeStarts.contains { phrase.hasPrefix($0) }
    }

    /// `{"commands": [{"id", "phrases", …}], "proposals": […], "home": […]}`.
    public static func parse(_ data: Data) throws -> Known {
        let listed = try JSONObject(data)
        func shown(_ entry: JSONObject) -> Proposed? {
            guard let id = entry.text("id") else { return nil }
            return Proposed(
                id: id,
                description: entry.text("description") ?? "",
                saidAs: entry.texts("said_as") ?? [],
                command: entry.text("command") ?? "",
                enabled: entry.bool("enabled") ?? true
            )
        }
        let commands = listed.objects("commands")
        var known = Known()
        for entry in commands {
            guard let id = entry.text("id") else { continue }
            for phrase in entry.texts("phrases") ?? [] { known.phrases[phrase] = id }
        }
        known.approved = (commands.filter { $0.text("command") != nil } + listed.objects("disabled"))
            .compactMap(shown).sorted { $0.description < $1.description }
        known.proposals = listed.objects("proposals").compactMap(shown)
        known.homeStarts = listed.texts("home") ?? []
        return known
    }

    /// A phrase as compared, exactly as the server compares them (`said` in
    /// apps/server's commands.py): lower case, letters and digits only, no
    /// spaces (speech recognition writes "PC 2" for pc2); without "Bitty"
    /// before it or "please".
    public static func said(_ words: String) -> String {
        var phrase = words.lowercased().replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: "", options: .regularExpression)
        for before in ["heybitty", "okbitty", "bitty", "please"] where phrase.hasPrefix(before) {
            phrase.removeFirst(before.count)
        }
        if phrase.hasSuffix("please") { phrase.removeLast("please".count) }
        return phrase
    }

    /// What Home Assistant is told: the words without "Bitty" before them or
    /// "please", as `said` drops them for matching.
    public static func forHome(_ words: String) -> String {
        words.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:(?:hey|ok|okay)\s+)?bitty\b[\s,.!]*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"^please\b[\s,]*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"[\s,]*\bplease[.!?]*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
