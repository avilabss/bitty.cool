import Foundation

/// What a run tells the watch while the assistant works on it: Bitty's run
/// contract (the server's README), which Hermes's API server speaks and the
/// server's OpenClaw adapter makes.
public enum RunEvent: Equatable, Sendable {
    case delta(String)
    /// A message the assistant finished before using a tool ("Let me
    /// check."): the deltas so far were it, and the answer comes after.
    case interim
    /// The assistant wants a yes or no before it goes on.
    case approval(Approval)
    /// Approval `requestId` was answered, somewhere, and the run goes on; nil
    /// when the event names none.
    case answered(requestId: String?)
    case completed(String)
    /// The run failed, was cancelled or was interrupted.
    case failed(String)

    public struct Approval: Equatable, Sendable {
        /// `request_id`, or a gateway with session authority's `prompt_id`
        public var requestId: String?
        /// a gateway with session authority's `execution_generation`, which
        /// the answer must carry back
        public var generation: Int?
        public var description: String
        public var command: String
        public var choices: [String]
        public var timeoutSeconds: Int?

        public init(
            requestId: String?, generation: Int?, description: String, command: String,
            choices: [String], timeoutSeconds: Int?
        ) {
            self.requestId = requestId
            self.generation = generation
            self.description = description
            self.command = command
            self.choices = choices
            self.timeoutSeconds = timeoutSeconds
        }

        /// What the watch offers: "always" never is.
        public var offered: [String] { choices.filter { $0 != "always" } }
    }

    /// Whether an `answered` event closes the approval shown (`shown` its
    /// request id): only the one it names, so the settling of an older one
    /// never dismisses a newer; one that names none closes whichever is shown.
    public func closes(shown: String?) -> Bool {
        guard case .answered(let requestId) = self else { return false }
        return requestId == nil || requestId == shown
    }

    public var ends: Bool {
        switch self {
        case .completed, .failed: true
        default: false
        }
    }

    /// An event from a run's stream, or nil for one the watch doesn't use.
    public static func parse(_ data: String) -> RunEvent? {
        guard let event = try? JSONObject(Data(data.utf8)) else { return nil }
        switch event.text("event") {
        case "message.delta":
            return event.text("delta").map(RunEvent.delta)
        case "message.interim":
            return .interim
        case "approval.request":
            return .approval(Approval(
                requestId: event.text("request_id") ?? event.text("prompt_id"),
                generation: event.int("execution_generation") ?? event.text("execution_generation").flatMap { Int($0) },
                description: event.text("description") ?? "",
                command: event.text("command") ?? "",
                choices: event.texts("choices") ?? [],
                timeoutSeconds: event.double("timeout_s").map { Int($0) }
            ))
        case "approval.responded", "approval.settled":
            return .answered(requestId: event.text("request_id") ?? event.text("prompt_id"))
        case "run.completed":
            return .completed(event.text("output") ?? "")
        case let name? where ["run.failed", "run.cancelled", "run.interrupted"].contains(name):
            return .failed(event.text("error") ?? String(name.dropFirst("run.".count)))
        default:
            return nil
        }
    }

    /// How a run ended, from its stored outcome (`GET /v1/runs/{id}`); nil
    /// while it's still going.
    public static func outcome(_ data: Data) throws -> RunEvent? {
        let found = try JSONObject(data)
        switch found.text("status") {
        case "completed": return .completed(found.text("output") ?? "")
        case let status? where ["failed", "cancelled", "interrupted"].contains(status):
            return .failed(found.text("error") ?? status)
        default: return nil
        }
    }
}

/// Which conversation on the assistant a question from the wrist goes to.
/// One goes on while the user keeps talking; after `idle` without a word, the
/// next question starts a new one: a long conversation makes every answer
/// slower to start, and what matters the assistant keeps in its memory.
public enum Conversation {
    public static let idle: TimeInterval = 30 * 60
    /// The Android app's prefix too: the server and the assistant see one
    /// kind of watch, whichever it is
    static let prefix = "bitty-watch-"

    /// The session key for a question asked at `now`, given the current key
    /// and when it was last asked into.
    public static func key(now: Date, current: String?, lastAskedAt: Date?) -> String {
        if let current, current.hasPrefix(prefix), let lastAskedAt,
           now >= lastAskedAt, now.timeIntervalSince(lastAskedAt) < idle {
            return current
        }
        // the time in base 36, as the Android app writes it: one kind of key
        let millis = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        return prefix + String(millis, radix: 36)
    }
}
