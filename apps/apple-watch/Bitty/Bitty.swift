import BittyKit
import Foundation
import NaturalLanguage
import Observation
import UserNotifications
import WatchKit

/// Bitty on the wrist: one exchange at a time (heard, run, answered), what
/// the agents wait on, the settings shared with the console, and the chat.
/// It talks only to the server it's paired with.
@MainActor @Observable
final class Bitty {
    enum Stage { case idle, listening, thinking, speaking }

    enum PairingState: Equatable {
        case address
        case asking
        case code(String)
        case failed(String)
    }

    // MARK: What the screens show

    private(set) var home: Home?
    private(set) var pairing = PairingState.address
    private(set) var stage = Stage.idle
    /// her mood now, and the one she rests in after it
    private(set) var mood = Mood.idle
    private(set) var then: Mood?
    /// a line under her eyes: what she heard, then what she says
    private(set) var caption = ""
    private(set) var chat = Inbox.lines()
    /// what's being heard and answered, before it's in the chat
    private(set) var replying = ""
    private(set) var approval: RunEvent.Approval?
    private(set) var connected = Connected()
    private(set) var settings = WatchSettings()
    private(set) var waiting = Waiting()
    private(set) var known = Known()
    /// the server no longer speaks this app's protocol: the app is too old
    private(set) var outdated = false
    /// her own ears were asked for (the watch's dictation): the chat's input opens
    var dictating = false
    /// a page to open, by its id (a notification's item: "agents")
    var opening: String?

    var busy: Bool { stage != .idle }

    // MARK: Parts

    let server = Server()
    let ears = Ears()
    let voice = Voice()
    private var exchange: Task<Void, Never>?
    private var run: String?
    private var saying = Saying()
    /// the settings changed here and not yet home, by the server's names
    private var pending: [String: SettingValue]
    private var serverKnows: Set<String>?
    private let defaults = UserDefaults.standard

    init() {
        home = Credentials.load()
        pending = Self.decodePending(defaults.data(forKey: "pending"))
        if let kept = defaults.data(forKey: "settings"), let decoded = try? JSONDecoder().decode(WatchSettings.self, from: kept) {
            settings = decoded.with(pending)
        }
        if let kept = defaults.data(forKey: "connected"), let decoded = try? JSONDecoder().decode(Connected.self, from: kept) {
            connected = decoded
        }
    }

    // MARK: Pairing

    /// Pairs with the server at `typed`: a key made here, only its digest sent.
    func pair(_ typed: String) {
        guard let url = Pairing.address(typed, allowingTestServer: Self.testServer) else {
            pairing = .failed("That isn't an https address.")
            return
        }
        let key = Pairing.newKey()
        pairing = .asking
        Task {
            do {
                switch try await server.pair(url, name: WKInterfaceDevice.current().name, key: key) {
                case .paired:
                    paired(Home(url: url, key: key))
                case .code(let code):
                    pairing = .code(code)
                    await waitForCode(url: url, key: key)
                }
            } catch {
                pairing = .failed(error.localizedDescription)
            }
        }
    }

    /// Asks with the key, every few seconds, whether the code was typed.
    private func waitForCode(url: URL, key: String) async {
        while case .code = pairing {
            try? await Task.sleep(for: .seconds(3))
            switch try? await server.pairStatus(url, key: key) {
            case .paired: return paired(Home(url: url, key: key))
            case .gone: pairing = .failed("The code expired, or pairing was closed. Open pairing in the console and try again.")
            default: continue
            }
        }
    }

    func cancelPairing() {
        pairing = .address
    }

    private func paired(_ found: Home) {
        Credentials.save(found)
        home = found
        pairing = .address
        Task { await opened() }
    }

    /// Forgets the server: its key and the push keys go, and she asks to be
    /// paired again.
    func unpair() {
        if let home { Task { [server] in try? await server.register(home, push: nil) } }
        forget()
    }

    /// The server is forgotten here: by the user, or because it no longer
    /// knows this watch (unpaired in the console).
    private func forget() {
        exchange?.cancel()
        Credentials.clear()
        PushKeyStore.clear()
        home = nil
        connected = Connected()
        defaults.removeObject(forKey: "connected")
        defaults.removeObject(forKey: "run")
    }

    // MARK: Opening

    /// She's on screen: what's connected, the settings, the messages kept
    /// for her and what the agents wait on, all asked again (pushes to an
    /// Apple Watch are best effort), and a run under way picked up again.
    func opened() async {
        guard let home else { return }
        do {
            let hello = try await server.hello(home)
            outdated = !hello.speaks
            connected = hello.connected
            defaults.set(try? JSONEncoder().encode(hello.connected), forKey: "connected")
            if hello.apns { await askForNotifications() }
        } catch BittyError.unpaired {
            return forget()
        } catch {
            show(.offline, "I can't reach home.")
        }
        await syncSettings()
        await refreshAgents()
        await fetchMessages()
        if let kept = try? await server.commands(home) { known = kept }
        if let run = defaults.string(forKey: "run"), self.run == nil { resume(run) }
    }

    // MARK: Talking

    /// A tap on her face: stops whatever she's doing, or listens.
    func tap() {
        if busy {
            stop()
        } else {
            listen()
        }
    }

    func stop() {
        exchange?.cancel()
        ears.stop()
        voice.stop()
        rest()
    }

    /// Listens and answers what's heard: with the worker's ears when it hears
    /// for her, else the watch's own dictation.
    func listen(followUp: Bool = false) {
        guard home != nil, !busy else { return }
        guard !settings.paused else { return show(.sleepy, "I'm paused.") }
        guard settings.hearing == WatchSettings.worker, connected.worker else {
            dictating = true
            return
        }
        exchange = Task {
            stage = .listening
            mood = .listening
            caption = followUp ? "" : "Listening…"
            guard let pcm = await ears.listen(waitForSpeech: followUp ? 4 : 7) else {
                if followUp { return rest() }
                return show(.sleepy, "I didn't hear anything. Tap me to try again.")
            }
            guard let home else { return rest() }
            stage = .thinking
            mood = .thinking
            do {
                let heard = try await server.hear(home, pcm: pcm)
                guard !heard.text.isEmpty else {
                    if followUp { return rest() }
                    return show(.sleepy, "I didn't hear anything. Tap me to try again.")
                }
                await answer(heard.text, heardAs: heard.language, followUp: followUp)
            } catch {
                // the worker didn't answer: the watch's own ears instead
                rest()
                if !followUp { dictating = true }
            }
        }
    }

    /// Something typed or dictated.
    func ask(_ words: String) {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, home != nil, !busy else { return }
        exchange = Task { await answer(trimmed, heardAs: nil, followUp: false) }
    }

    /// What was said, answered: one of her commands, Home Assistant's, or the
    /// assistant's run. A follow-up goes only to the assistant, as overheard.
    private func answer(_ words: String, heardAs: String?, followUp: Bool) async {
        guard let home else { return }
        stage = .thinking
        mood = .thinking
        caption = words
        if !followUp { add(Line(mine: true, text: words)) }
        let language = Languages.of(text: words, heardAs: heardAs, second: settings.secondLanguage, detect: Self.detect)
        let thanked = Thanks.said(words)
        if !followUp, let command = known.match(words) {
            if let reply = try? await server.runCommand(home, id: command) {
                return await finish(reply, language: language, thanked: thanked)
            }
        }
        if !followUp, connected.homeAssistant, known.mightBeHome(words),
           let reply = try? await server.askHome(home, words: words) {
            return await finish(reply, language: language, thanked: thanked)
        }
        guard connected.hasAssistant else {
            return show(.surprised, "No assistant is connected to this Bitty, so I can only run its commands.")
        }
        if followUp { add(Line(mine: true, text: words)) }
        do {
            let conversation = conversationKey()
            let instructions = [followUp ? Overheard.instructions : nil, Languages.instructions(second: settings.secondLanguage)]
                .compactMap { $0 }.joined(separator: "\n\n")
            let started = try await server.startRun(
                home, input: words, conversation: conversation, instructions: instructions.isEmpty ? nil : instructions
            )
            run = started
            defaults.set(started, forKey: "run")
            try await follow(started, language: language, thanked: thanked, followUp: followUp)
        } catch is CancellationError {
            rest()
        } catch {
            show(.surprised, "That didn't work: \(error.localizedDescription)")
        }
    }

    /// A run's events, to its end: said as it streams in, the approval it
    /// asks for shown, the answer into the chat.
    private func follow(_ run: String, language: String, thanked: Bool, followUp: Bool) async throws {
        guard let home else { return }
        saying = Saying()
        replying = ""
        for try await event in server.events(home, run: run) {
            switch event {
            case .delta(let text):
                replying += text
                let part = saying.add(text)
                // the assistant may be letting an overheard one pass: nothing shows yet
                if followUp, Overheard.mayBeQuiet(replying) { continue }
                stage = .speaking
                mood = .speaking
                caption = spokenPart(replying)
                if let part { say(part, language: language) }
            case .interim:
                if let part = saying.endMessage() { say(part, language: language) }
                if !replying.isEmpty { add(Line(mine: false, text: replying)) }
                replying = ""
            case .approval(let asked):
                approval = asked
                WKInterfaceDevice.current().play(.notification)
            case .answered:
                if event.closes(shown: approval?.requestId) { approval = nil }
            case .completed(let output):
                let reply = output.isEmpty ? replying : output
                ended()
                if followUp, Overheard.isQuiet(reply) { return rest() }
                if let part = saying.finish(reply) { say(part, language: language) }
                return await finish(reply, language: language, thanked: thanked, spoken: true)
            case .failed(let error):
                ended()
                return show(.surprised, "That didn't work: \(error)")
            }
        }
    }

    private func ended() {
        run = nil
        approval = nil
        defaults.removeObject(forKey: "run")
    }

    /// A run that was under way when she was closed, picked up where it was,
    /// or its stored outcome read.
    private func resume(_ run: String) {
        self.run = run
        exchange = Task {
            stage = .thinking
            mood = .thinking
            do {
                try await follow(run, language: "en", thanked: false, followUp: false)
            } catch {
                ended()
                rest()
            }
        }
    }

    /// The answer: into the chat, its first paragraph said (unless the
    /// stream said it already), her face as it ends.
    private func finish(_ reply: String, language: String, thanked: Bool, spoken: Bool = false) async {
        add(Line(mine: false, text: reply))
        replying = ""
        caption = spokenPart(reply)
        if !spoken { say(spokenPart(reply), language: language) }
        stage = .speaking
        mood = .speaking
        await voice.finished()
        then = nil
        show(thanked ? .love : .happy, caption, inChat: false)
        if settings.followUps, connected.hasAssistant, WKApplication.shared().applicationState == .active {
            stage = .idle
            listen(followUp: true)
        }
    }

    private func say(_ text: String, language: String) {
        guard settings.speak, !settings.paused else { return }
        let worker = settings.speaking == WatchSettings.worker && connected.worker
        let workerVoice = language == "en" ? settings.workerVoice : (settings.workerVoiceSecond ?? Languages.of(language)?.workerVoice)
        voice.say(text, language: language, worker: worker ? home.map { (server, $0, workerVoice) } : nil)
    }

    /// Her face says it, and the chat keeps it; she rests after.
    private func show(_ shown: Mood, _ text: String, inChat: Bool = true) {
        stage = .idle
        mood = shown
        then = .idle
        caption = text
        if inChat { add(Line(mine: false, text: text)) }
    }

    private func rest() {
        stage = .idle
        mood = .idle
        then = nil
        caption = ""
        replying = ""
    }

    private func add(_ line: Line) {
        chat = Array((Inbox.lines() + [line]).suffix(Inbox.kept))
        Inbox.save(chat)
    }

    func clearChat() {
        Inbox.clear()
        chat = []
    }

    /// The conversation a question goes to: the same one while the user
    /// keeps talking, a new one after half an hour without a word.
    private func conversationKey() -> String {
        let now = Date.now
        let key = Conversation.key(
            now: now, current: defaults.string(forKey: "conversation"),
            lastAskedAt: defaults.object(forKey: "askedAt") as? Date
        )
        defaults.set(key, forKey: "conversation")
        defaults.set(now, forKey: "askedAt")
        return key
    }

    /// The language Apple's recognizer finds in typed words, when it's sure enough.
    nonisolated private static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.5 else {
            return nil
        }
        return language.rawValue
    }

    // MARK: Approvals

    /// The user's answer to what the assistant asked: once, this session or
    /// deny; never always from the watch.
    func approve(_ choice: String) {
        guard let home, let run, let asked = approval else { return }
        approval = nil
        Task {
            do {
                try await server.approve(home, run: run, approval: asked, choice: choice)
            } catch {
                show(.surprised, "That answer didn't reach home: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Agents

    func refreshAgents() async {
        guard let home, connected.agents, settings.pages.contains(Pages.agents) else { return }
        if let found = try? await server.waiting(home) { waiting = found }
    }

    /// Answers an item; gives what was done, or why it wasn't.
    func answer(_ item: ChamberItem, action: String, values: [String: ChamberValue]) async -> String {
        guard let home else { return "Not paired." }
        do {
            let done = try await server.answer(home, item: item, action: action, values: values)
            waiting.items.removeAll { $0.ref == item.ref }
            return done.prefix(1).uppercased() + done.dropFirst() + "."
        } catch BittyError.gone {
            waiting.items.removeAll { $0.ref == item.ref }
            return "That was answered already."
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Commands

    func refreshCommands() async {
        guard let home, let kept = try? await server.commands(home) else { return }
        known = kept
    }

    func approveCommand(_ id: String) async { await changeCommand { try await self.server.approveCommand($0, id: id) } }
    func removeCommand(_ id: String) async { await changeCommand { try await self.server.removeCommand($0, id: id) } }
    func enableCommand(_ id: String, on: Bool) async { await changeCommand { try await self.server.enableCommand($0, id: id, on: on) } }

    private func changeCommand(_ change: (Home) async throws -> Void) async {
        guard let home else { return }
        try? await change(home)
        await refreshCommands()
    }

    // MARK: Settings

    /// A setting changed here: kept until that very value is home, where it
    /// wins over the console's.
    func set(_ name: String, _ value: SettingValue) {
        pending[name] = value
        defaults.set(Self.encodePending(pending), forKey: "pending")
        settings = settings.with([name: value])
        if name == "paused", case .flag(true) = value { stop() }
        Task { await syncSettings() }
    }

    /// The settings home, the watch's own changes sent first.
    func syncSettings() async {
        guard let home else { return }
        do {
            let sent = pending
            let remote: WatchSettings.Remote
            if sent.isEmpty {
                remote = try await server.settings(home)
            } else {
                remote = try await server.send(home, changes: sent, knows: serverKnows)
            }
            serverKnows = remote.knows
            pending = WatchSettings.unsent(pending, after: sent)
            defaults.set(Self.encodePending(pending), forKey: "pending")
            settings = remote.settings.with(pending)
            defaults.set(try? JSONEncoder().encode(remote.settings), forKey: "settings")
        } catch {
            // home out of reach: the watch's own changes wait, and win when they go
        }
    }

    private static func encodePending(_ pending: [String: SettingValue]) -> Data? {
        let plain = pending.mapValues { value -> [String: Any] in
            switch value {
            case .flag(let on): ["flag": on]
            case .text(let text): ["text": text ?? NSNull()]
            case .list(let items): ["list": items]
            }
        }
        return try? JSONSerialization.data(withJSONObject: plain)
    }

    private static func decodePending(_ data: Data?) -> [String: SettingValue] {
        guard let data, let plain = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [:] }
        return plain.compactMapValues { kept in
            if let on = kept["flag"] as? Bool { return .flag(on) }
            if kept.keys.contains("text") { return .text(kept["text"] as? String) }
            if let items = kept["list"] as? [String] { return .list(items) }
            return nil
        }
    }

    // MARK: Pushes

    /// APNs gave this watch a token: the server is told where to reach it,
    /// with the keys it seals for this watch alone.
    func registered(token: Data) {
        guard let home else { return }
        let topic = Bundle.main.bundleIdentifier ?? ""
        let registration = PushRegistration(token: token, environment: Self.apnsEnvironment, topic: topic, keys: PushKeyStore.loadOrMake())
        Task { try? await server.register(home, push: registration) }
    }

    /// Notifications allowed (asked once), then APNs asked for this watch's token.
    private func askForNotifications() async {
        let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        if allowed == true { WKApplication.shared().registerForRemoteNotifications() }
    }

    /// A push in the app: still sealed (a background one, or one the
    /// extension didn't get to), or opened by the extension already, its
    /// message in the chat.
    func pushed(_ push: Arrived) async {
        if let sealed = push.sealed, let keys = PushKeyStore.load(),
           let plain = keys.open(sealed), let opened = Pushed.parse(plain, now: .now) {
            return receive(opened.id, opened.pushed)
        }
        if push.opened {
            chat = Inbox.lines()
            if push.chamber { await refreshAgents() }
            return
        }
        // a background push carries little: only the newest survives, so
        // everything it may say changed is fetched
        await syncSettings()
        await refreshAgents()
        await fetchMessages()
    }

    /// A message the extension opened while she was on screen: she says it.
    func announce(title: String, text: String) {
        chat = Inbox.lines()
        guard !busy else { return }
        caption = spokenPart(text)
        mood = .speaking
        then = .idle
        say(spokenPart(text), language: Languages.of(text: text, heardAs: nil, second: settings.secondLanguage, detect: Self.detect))
    }

    /// What a push said, acted on once.
    func receive(_ id: String, _ pushed: Pushed) {
        switch pushed {
        case .message(let title, let text):
            guard Inbox.add(message: id, title: title, text: text) else { return }
            announce(title: title, text: text)
        case .item, .listed:
            Task { await refreshAgents() }
        case .settings:
            Task { await syncSettings() }
        }
    }

    /// The messages the server kept for this watch: those a later push took
    /// the place of while it was away.
    private func fetchMessages() async {
        guard let home, let kept = try? await server.messages(home) else { return }
        for (id, pushed) in kept { receive(id, pushed) }
        chat = Inbox.lines()
    }

    /// Which APNs host this build's token belongs to: Info.plist's
    /// BittyAPNSEnvironment, set by the build configuration (a build run
    /// from Xcode is the sandbox's, an archive production's).
    static var apnsEnvironment: PushRegistration.Environment {
        (Bundle.main.object(forInfoDictionaryKey: "BittyAPNSEnvironment") as? String)
            .flatMap(PushRegistration.Environment.init(rawValue:)) ?? .production
    }

    /// A debug build may pair with a test server on this Mac over plain HTTP.
    static var testServer: Bool {
        #if DEBUG
            true
        #else
            false
        #endif
    }
}

/// What a push carried, read where it arrived: a notification's `userInfo`
/// can't cross to the main actor itself.
struct Arrived: Sendable {
    /// still sealed: a background push, or one the extension didn't open
    let sealed: Data?
    /// opened by the extension: its message is in the inbox
    let opened: Bool
    /// about one of OpenChamber's items
    let chamber: Bool

    init(_ userInfo: [AnyHashable: Any]) {
        sealed = Pushed.sealed(in: userInfo)
        opened = userInfo["msg"] != nil
        chamber = userInfo["chamber"] != nil
    }
}
