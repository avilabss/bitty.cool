import Foundation

/// One setting's value as the server keeps it.
public enum SettingValue: Equatable, Sendable {
    case flag(Bool)
    case text(String?)
    case list([String])

    var json: Any {
        switch self {
        case .flag(let on): on
        case .text(let text): text ?? NSNull()
        case .list(let items): items
        }
    }
}

/// The settings shared with Bitty's console, those this app uses, by the
/// server's names. They're the server's one set for every watch paired with
/// it; this app never sends those it has no use for (listening all day, her
/// name, Only my voice, the Android app's own voices), so an Android watch's
/// stay as they are.
public struct WatchSettings: Equatable, Sendable, Codable {
    public static let worker = "worker"
    public static let watch = "watch"

    /// say replies aloud, or only show them
    public var speak = true
    /// listen again after an answer, while the wrist is up
    public var followUps = false
    /// where she hears and speaks: the worker, or the watch's own
    public var hearing = worker
    public var speaking = worker
    public var workerVoice: String?
    /// a language the user speaks to her besides English, or none
    public var secondLanguage: String?
    public var workerVoiceSecond: String?
    /// the pages between her face and settings, in order; the rest are off
    public var pages = Pages.defaultOrder
    /// paused for privacy: no microphone and no voice, the rest kept as it is
    public var paused = false

    public init() {}

    /// The server's settings and when they last changed; `knows`, the
    /// settings it has (an older server refuses any it doesn't).
    public struct Remote: Equatable, Sendable {
        public var settings: WatchSettings
        public var changedAt: String?
        public var knows: Set<String>
    }

    public static func parse(_ data: Data) throws -> Remote {
        let answer = try JSONObject(data)
        guard let watch = answer.object("watch") else { throw BittyError.unexpected("no watch settings") }
        var settings = WatchSettings()
        settings.speak = watch.bool("speak") ?? settings.speak
        settings.followUps = watch.bool("follow_ups") ?? settings.followUps
        settings.hearing = watch.text("hearing") ?? settings.hearing
        settings.speaking = watch.text("speaking") ?? settings.speaking
        settings.workerVoice = watch.text("worker_voice")
        settings.secondLanguage = watch.text("second_language")
        settings.workerVoiceSecond = watch.text("worker_voice_second")
        settings.pages = watch.texts("pages").map(Pages.current) ?? settings.pages
        settings.paused = watch.bool("paused") ?? settings.paused
        return Remote(settings: settings, changedAt: answer.text("changed_at"), knows: watch.keys)
    }

    /// These settings with `changes` (the server's names) made: the watch's
    /// own, not yet home, win over the server's.
    public func with(_ changes: [String: SettingValue]) -> WatchSettings {
        var settings = self
        for (name, value) in changes {
            switch (name, value) {
            case ("speak", .flag(let on)): settings.speak = on
            case ("follow_ups", .flag(let on)): settings.followUps = on
            case ("hearing", .text(let place?)): settings.hearing = place
            case ("speaking", .text(let place?)): settings.speaking = place
            case ("worker_voice", .text(let voice)): settings.workerVoice = voice
            case ("second_language", .text(let language)): settings.secondLanguage = language
            case ("worker_voice_second", .text(let voice)): settings.workerVoiceSecond = voice
            case ("pages", .list(let pages)): settings.pages = pages
            case ("paused", .flag(let on)): settings.paused = on
            default: break
            }
        }
        return settings
    }

    /// The body that sends the watch's own changes, those the server knows.
    public static func body(_ changes: [String: SettingValue], knows: Set<String>? = nil) -> Data {
        let sent = changes.filter { knows?.contains($0.key) ?? true }
        return jsonBody(["watch": sent.mapValues(\.json)])
    }

    /// The changes still to send once `sent` is home: any changed again meanwhile.
    public static func unsent(_ pending: [String: SettingValue], after sent: [String: SettingValue]) -> [String: SettingValue] {
        pending.filter { sent[$0.key] != $0.value }
    }
}

/// The watch's pages: her face first, settings last, and between them those
/// the user turned on, in their order (shared with the console). A page for
/// something not connected isn't shown, but keeps its place for when it is.
public enum Pages {
    public static let chat = "chat"
    public static let agents = "agents"
    /// the Agents page's id before Claude Code and Codex joined OpenChamber there
    static let openchamber = "openchamber"

    /// each page that may be turned on, with its name
    public static let all: KeyValuePairs<String, String> = [chat: "Chat", agents: "Agents"]
    public static let defaultOrder = [chat, agents]

    static func known(_ page: String) -> Bool { all.contains { $0.key == page } }

    public static func name(_ page: String) -> String { all.first { $0.key == page }?.value ?? page }

    /// An order as kept or sent before, in today's ids.
    public static func current(_ order: [String]) -> [String] {
        guard order.contains(openchamber) else { return order }
        var seen = Set<String>()
        return order.map { $0 == openchamber ? agents : $0 }.filter { seen.insert($0).inserted }
    }

    /// The pages shown between her face and settings, in the user's order.
    public static func shown(_ order: [String], connected: Connected) -> [String] {
        order.filter { known($0) && ($0 != agents || connected.agents) }
    }

    /// Settings' list: the pages this watch knows, those on first in their
    /// order, then those off.
    public static func rows(_ order: [String]) -> [(page: String, on: Bool)] {
        order.filter(known).map { ($0, true) } + all.map(\.key).filter { !order.contains($0) }.map { ($0, false) }
    }

    /// `order` with `page` on (at the end) or off.
    public static func turned(_ order: [String], page: String, on: Bool) -> [String] {
        let without = order.filter { $0 != page }
        return on ? without + [page] : without
    }

    /// `order` with `page` moved one place earlier among the pages this watch
    /// knows; one it doesn't know keeps its place.
    public static func earlier(_ order: [String], page: String) -> [String] {
        let knownOrder = order.filter(known)
        guard let at = knownOrder.firstIndex(of: page), at > 0 else { return order }
        let before = knownOrder[at - 1]
        return order.map { $0 == page ? before : ($0 == before ? page : $0) }
    }
}
