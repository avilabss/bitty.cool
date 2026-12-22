import Foundation

/// What's connected to the Bitty server this watch is paired with: the watch
/// offers only what's there. `known` is false until the server has said, when
/// nothing is ruled out yet. `assistant` says which assistant is connected
/// ("hermes" or "openclaw"), nil when none is.
public struct Connected: Equatable, Sendable, Codable {
    public var assistant: String?
    /// OpenChamber, or a computer's Claude Code and Codex: the Agents page
    public var agents = false
    public var homeAssistant = false
    public var worker = false
    public var listening = false
    public var known = false

    public init(
        assistant: String? = nil, agents: Bool = false, homeAssistant: Bool = false,
        worker: Bool = false, listening: Bool = false, known: Bool = false
    ) {
        self.assistant = assistant
        self.agents = agents
        self.homeAssistant = homeAssistant
        self.worker = worker
        self.listening = listening
        self.known = known
    }

    /// Whether an assistant is connected, whichever it is.
    public var hasAssistant: Bool { assistant != nil }

    /// The assistant's name, as the user knows it.
    public var assistantName: String { assistant == "openclaw" ? "OpenClaw" : "Hermes" }
}

/// The server's hello: whether it speaks this app's protocol, which watch it
/// knows this one as, what's connected, and what it pushes with.
public struct Hello: Equatable, Sendable {
    /// The protocol this app speaks with Bitty's server (its `PROTOCOLS`).
    public static let protocolVersion = 1

    public var speaks: Bool
    public var watch: String?
    public var connected: Connected
    /// Whether the server can push to an Apple Watch: it has an APNs key.
    public var apns: Bool

    public static func parse(_ data: Data) throws -> Hello {
        let hello = try JSONObject(data)
        let connected = hello.object("connected") ?? JSONObject([:])
        let assistant = connected.text("assistant") ?? (connected.flag("hermes") ? "hermes" : nil)
        return Hello(
            speaks: hello.array("protocols")?.contains { ($0 as? Int) == protocolVersion } ?? false,
            watch: hello.text("watch"),
            connected: Connected(
                assistant: connected.flag("hermes") ? assistant : nil,
                // a server from before Claude Code and Codex says only OpenChamber
                agents: connected.flag("agents") || connected.flag("openchamber"),
                homeAssistant: connected.flag("home_assistant"),
                worker: connected.flag("worker"),
                listening: connected.flag("listening"),
                known: true
            ),
            apns: hello.object("push")?.flag("apns") ?? false
        )
    }
}
