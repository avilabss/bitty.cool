import Foundation

/// Something a coding agent waits on the user for: OpenChamber's, or Claude
/// Code's or Codex's on one of their computers, as the server's board lists
/// them (`GET /v1/chamber`). Numbered by Bitty's server, across them all.
public struct ChamberItem: Equatable, Sendable, Identifiable {
    public struct Option: Equatable, Sendable {
        public var value: String
        public var label: String
        public var description: String
    }

    /// One thing to answer: `type` is "choice" (one option), "multi"
    /// (several), "text" or "number"; `custom` lets a choice be typed instead.
    public struct Field: Equatable, Sendable {
        public var key: String
        public var label: String
        public var type: String
        public var options: [Option]
        public var custom: Bool
        public var required: Bool
        public var placeholder: String
    }

    /// A button: its id is what's sent back ("send", "once", "button:0", …).
    public struct Action: Equatable, Sendable {
        public var id: String
        public var label: String

        /// Turns something down: drawn in the error colours.
        public var refuses: Bool { ["reject", "decline"].contains(id) }
        /// Decides nothing (Dismiss, On the computer): drawn outlined, never as
        /// an allow or a deny.
        public var neutral: Bool { ["dismiss", "laptop"].contains(id) }
    }

    public var id: Int
    /// The item itself: an answer carries it, so a card never answers a newer
    /// item that got the same number.
    public var ref: String
    public var kind: String
    /// Who asks: "OpenChamber", "Claude Code" or "Codex", and on which computer.
    public var harness: String
    public var computer: String
    public var project: String
    public var session: String
    public var title: String
    public var text: String
    public var fields: [Field]
    public var actions: [Action]

    /// What the card is headed with: a lone question rather than the generic
    /// "Questions" above it.
    public var heading: String { kind == "question" && fields.count == 1 ? fields[0].label : title }

    /// Who asks, where: "Claude Code on Studio".
    public var origin: String { [harness, computer].filter { !$0.isEmpty }.joined(separator: " on ") }

    /// A lone choice with nothing else to fill in: a tap on an option answers.
    public var oneTap: Bool {
        fields.count == 1 && fields[0].type == "choice"
            && actions.filter { !$0.refuses && !$0.neutral }.map(\.id) == ["send"]
    }
}

/// What the agents wait on; `reachable` is false while OpenChamber's computer
/// is away (nil without OpenChamber).
public struct Waiting: Equatable, Sendable {
    public var items: [ChamberItem] = []
    public var reachable: Bool?
    public var fetched = false

    public init(items: [ChamberItem] = [], reachable: Bool? = nil, fetched: Bool = false) {
        self.items = items
        self.reachable = reachable
        self.fetched = fetched
    }

    /// `{"items": [...], "reachable": true}`, as the server's board.py lists them.
    public static func parse(_ data: Data) throws -> Waiting {
        let listed = try JSONObject(data)
        let items = listed.objects("items").compactMap { item -> ChamberItem? in
            guard let id = item.int("id") else { return nil }
            let session = item.object("session")
            return ChamberItem(
                id: id,
                ref: item.text("ref") ?? "",
                kind: item.text("kind") ?? "",
                harness: item.text("harness") ?? "",
                computer: item.text("computer") ?? "",
                project: session?.text("project") ?? "",
                session: session?.text("title") ?? "",
                title: item.text("title") ?? "",
                text: item.text("text") ?? "",
                fields: item.objects("fields").map { field in
                    ChamberItem.Field(
                        key: field.text("key") ?? "",
                        label: field.text("label") ?? "",
                        type: field.text("type") ?? "",
                        options: field.objects("options").map {
                            ChamberItem.Option(
                                value: $0.text("value") ?? "", label: $0.text("label") ?? "",
                                description: $0.text("description") ?? ""
                            )
                        },
                        custom: field.flag("custom"),
                        required: field.flag("required"),
                        placeholder: field.text("placeholder") ?? ""
                    )
                },
                actions: item.objects("actions").map { ChamberItem.Action(id: $0.text("id") ?? "", label: $0.text("label") ?? "") }
            )
        }
        return Waiting(items: items, reachable: listed.bool("reachable"), fetched: true)
    }
}

/// An answer to a field, as `POST /v1/chamber/answer` takes it in `values`:
/// a choice's value, what was typed (numbers too), or a "multi" field's values.
public enum ChamberValue: Equatable, Sendable {
    case text(String)
    case choices([String])

    var json: Any {
        switch self {
        case .text(let text): text
        case .choices(let values): values
        }
    }
}
