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
    private(set) var chat: [Line]
    /// the kept chat couldn't be read: shown empty, and Clear replaces it
    private(set) var chatUnreadable = false
    /// what's being heard and answered, before it's in the chat
    private(set) var replying = ""
    private(set) var approval: RunEvent.Approval?
    /// the answer to `approval` is on its way home
    private(set) var approving = false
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
    /// her last words, about to leave her face
    private var fading: Task<Void, Never>?
    private var pairingTask: Task<Void, Never>?
    private var run: String?
    /// the run `approval` belongs to
    private(set) var approvalRun: String?
    /// what was overheard (a follow-up) while the assistant may still let it
    /// pass: nothing of it is shown or kept until it's taken
    private var heldBack: String?
    /// the settings sync under way, and whether it's been asked for again meanwhile
    private var syncing: Task<Void, Never>?
    private var syncAgain = false
    private var saying = Saying()
    /// the settings changed here and not yet home, by the server's names
    private var pending: [String: SettingValue]
    private var serverKnows: Set<String>?
    private let defaults = UserDefaults.standard

    init() {
        do {
            chat = try Inbox.lines()
        } catch {
            chat = []
            chatUnreadable = true
        }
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
        pairingTask?.cancel()
        pairingTask = Task {
            do {
                let asked = try await server.pair(url, name: WKInterfaceDevice.current().name, key: key)
                // cancelled meanwhile: what the server says is no longer asked
                guard !Task.isCancelled else { return }
                switch asked {
                case .paired:
                    paired(Home(url: url, key: key))
                case .code(let code):
                    pairing = .code(code)
                    try await waitForCode(url: url, key: key)
                }
            } catch {
                if !Task.isCancelled { pairing = .failed(error.localizedDescription) }
            }
        }
    }

    /// Asks with the key, every 3 s (the Android app's pace), whether the
    /// code was typed. The code stands on the server while the watch's
    /// network comes and goes: only a minute without an answer, as time
    /// passes (asking included), gives up.
    private func waitForCode(url: URL, key: String) async throws {
        var unanswered: ContinuousClock.Instant?
        while true {
            try await Task.sleep(for: .seconds(3))
            let status: Pairing.Status
            let asked = ContinuousClock.now
            do {
                status = try await server.pairStatus(url, key: key)
            } catch BittyError.refused(let code, let reason) {
                // turned down: asking again won't change that
                throw BittyError.refused(status: code, reason: reason)
            } catch {
                let since = unanswered ?? asked
                unanswered = since
                if ContinuousClock.now - since >= .seconds(60) { throw error }
                continue
            }
            try Task.checkCancellation()
            unanswered = nil
            switch status {
            case .paired: return paired(Home(url: url, key: key))
            case .gone:
                pairing = .failed("The code expired, or pairing was closed. Open pairing in the console and try again.")
                return
            case .waiting: continue
            }
        }
    }

    func cancelPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        pairing = .address
    }

    private func paired(_ found: Home) {
        guard Credentials.save(found) else {
            pairing = .failed("This watch couldn't keep its key. Try again.")
            return
        }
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
    /// knows this watch (unpaired in the console). Whatever was under way
    /// with it stops, and nothing of it is kept for the next one: its
    /// settings, commands, what waits, a run.
    private func forget() {
        stop()
        pairingTask?.cancel()
        Credentials.clear()
        PushKeyStore.clear()
        home = nil
        run = nil
        approval = nil
        approvalRun = nil
        connected = Connected()
        settings = WatchSettings()
        pending = [:]
        serverKnows = nil
        waiting = Waiting()
        known = Known()
        outdated = false
        // the conversation too: the next server's session keys start afresh
        for key in ["connected", "settings", "pending", "run", "runLanguage", "runOverheard", "conversation", "askedAt"] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Whether `asked` is still the server she's paired with: an answer from
    /// one forgotten (or replaced) while it was asked is dropped.
    private func still(_ asked: Home) -> Bool {
        home == asked
    }

    // MARK: Opening

    /// She's on screen: what's connected, the settings, the messages kept
    /// for her and what the agents wait on, all asked again (pushes to an
    /// Apple Watch are best effort), and a run under way picked up again.
    func opened() async {
        guard let home else { return }
        do {
            let hello = try await server.hello(home)
            guard still(home) else { return }
            outdated = !hello.speaks
            learned(hello.connected)
            if hello.apns { await askForNotifications() }
        } catch BittyError.unpaired {
            if still(home) { forget() }
            return
        } catch {
            // said only while she's free: an exchange under way keeps its own
            // state; nobody asked, so it stays out of the chat
            if still(home), !busy { show(.offline, "I can't reach home.", inChat: false) }
        }
        await syncSettings()
        // only while she's free: a question asked meanwhile is the newer
        // exchange. Before the messages, which then only go into the chat
        if still(home), !busy, let run = defaults.string(forKey: "run"), self.run == nil { resume(run) }
        await refreshAgents()
        await fetchMessages()
        await refreshCommands()
    }

    private func learned(_ found: Connected) {
        connected = found
        defaults.set(try? JSONEncoder().encode(found), forKey: "connected")
    }

    // MARK: Talking

    /// A tap on her face: stops whatever she's doing, or listens. A message
    /// she's saying is only silenced: a run left from before may still be
    /// about to be picked up (`opened`).
    func tap() {
        if busy {
            stop()
        } else if voice.speaks {
            voice.stop()
            rest()
        } else {
            listen()
        }
    }

    /// Whatever she's hearing, saying or waiting on stops; a run under way
    /// is left to finish at home, unfollowed, and not picked up again, its
    /// approval with it.
    func stop() {
        exchange?.cancel()
        exchange = nil
        ears.stop()
        voice.stop()
        heldBack = nil
        ended()
        rest()
    }

    /// Listens and answers what's heard: with the worker's ears when it hears
    /// for her, else the watch's own dictation (only when asked: a follow-up
    /// never opens it unasked).
    func listen(followUp: Bool = false) {
        guard home != nil, !busy else { return }
        guard !settings.paused else { return show(.sleepy, "I'm paused.") }
        guard settings.hearing == WatchSettings.worker, connected.worker else {
            if !followUp { dictating = true }
            return
        }
        // a message she was saying gives way: the microphone would hear it
        voice.stop()
        // busy from now, not from when the task starts: nothing else starts meanwhile
        stage = .listening
        exchange = Task {
            mood = .listening
            caption = followUp ? "" : "Listening…"
            do {
                // a follow-up isn't asked for: a short wait, so silence after an
                // answer ends it soon; asked, the Android app's 7 s
                let pcm = try await ears.listen(waitForSpeech: followUp ? 4 : 7)
                // stopped or paused meanwhile: what was heard isn't sent
                guard !Task.isCancelled, !settings.paused else { return }
                guard let pcm else {
                    if followUp { return rest() }
                    return show(.sleepy, "I didn't hear anything. Tap me to try again.")
                }
                guard let home else { return rest() }
                stage = .thinking
                mood = .thinking
                let heard = try await server.hear(home, pcm: pcm)
                guard !Task.isCancelled else { return }
                guard !heard.text.isEmpty else {
                    if followUp { return rest() }
                    return show(.sleepy, "I didn't hear anything. Tap me to try again.")
                }
                await answer(heard.text, heardAs: heard.language, followUp: followUp)
            } catch {
                guard !Task.isCancelled else { return }
                // no microphone, or the worker didn't answer: the watch's own
                // ears instead
                rest()
                if !followUp { dictating = true }
            }
        }
    }

    /// Something typed or dictated.
    func ask(_ words: String) {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, home != nil, !busy else { return }
        voice.stop()
        // busy from now, not from when the task starts: nothing else starts meanwhile
        stage = .thinking
        exchange = Task { await answer(trimmed, heardAs: nil, followUp: false) }
    }

    /// What was said, answered: one of her commands, Home Assistant's, or the
    /// assistant's run. A follow-up goes only to the assistant, as overheard:
    /// nothing of it shows until the assistant takes it.
    private func answer(_ words: String, heardAs: String?, followUp: Bool) async {
        guard let home else { return }
        stage = .thinking
        mood = .thinking
        caption = followUp ? "" : words
        if !followUp { add(Line(mine: true, text: words)) }
        let language = Languages.of(text: words, heardAs: heardAs, second: settings.secondLanguage, detect: Self.detect)
        let thanked = Thanks.said(words)
        if !followUp, let command = known.match(words) {
            switch await done(by: { try await self.server.runCommand(home, id: command) }) {
            case .answered(let reply): return await finish(reply, language: language, thanked: thanked)
            case .unknown: return
            case .notTaken: break
            }
        }
        if !followUp, connected.homeAssistant, known.mightBeHome(words) {
            switch await done(by: { try await self.server.askHome(home, words: words) }) {
            case .answered(let reply): return await finish(reply, language: language, thanked: thanked)
            case .unknown: return
            case .notTaken: break
            }
        }
        guard connected.hasAssistant else {
            if followUp { return rest() }
            return show(.surprised, "No assistant is connected to this Bitty, so I can only run its commands.")
        }
        // held from the start: a run refused or out of reach shows nothing of it either
        heldBack = followUp ? words : nil
        var started: String?
        do {
            let conversation = conversationKey()
            let instructions = [followUp ? Overheard.instructions : nil, Languages.instructions(second: settings.secondLanguage)]
                .compactMap { $0 }.joined(separator: "\n\n")
            let run = try await server.startRun(
                home, input: words, conversation: conversation, instructions: instructions.isEmpty ? nil : instructions
            )
            try Task.checkCancellation()
            started = run
            self.run = run
            defaults.set(run, forKey: "run")
            defaults.set(language, forKey: "runLanguage")
            defaults.set(followUp, forKey: "runOverheard")
            try await follow(run, language: language, thanked: thanked, overheard: followUp ? words : nil)
        } catch {
            // stopped (stop() let it go), or this run left for another: a newer
            // exchange may be under way, and its state isn't this one's to reset
            guard !Task.isCancelled, self.run == nil || self.run == started else { return }
            // the stream and the stored outcome out of reach for its minute:
            // the run is let go, not picked up at the next opening
            if let started { ended(started) }
            // what was overheard isn't hers to report on
            if heldBack != nil {
                heldBack = nil
                return rest()
            }
            show(.surprised, "That didn't work: \(error.localizedDescription)")
        }
    }

    private enum Done {
        case answered(String)
        /// the server said it isn't one it does: the assistant is asked
        case notTaken
        /// no answer: it may have been done, so it isn't asked again elsewhere
        case unknown
    }

    /// One of the server's commands, or Home Assistant's: what came of it. A
    /// lost answer is told as such, never passed on to the assistant, which
    /// could do it a second time.
    private func done(by asking: () async throws -> String?) async -> Done {
        do {
            let reply = try await asking()
            // stopped meanwhile: whatever came of it isn't said
            if Task.isCancelled { return .unknown }
            guard let reply else { return .notTaken }
            return .answered(reply)
        } catch {
            // stopped: stop() has settled her already
            if !Task.isCancelled { show(.offline, "I can't reach home, so I don't know whether it was done.") }
            return .unknown
        }
    }

    /// A run's events, to its end: said as it streams in, the approval it
    /// asks for shown, the answer into the chat. `overheard` (a follow-up's
    /// words, "" for one picked up again) is held back, with the reply,
    /// while the assistant may still let it pass.
    private func follow(_ run: String, language: String, thanked: Bool, overheard: String?) async throws {
        guard let home else { return }
        saying = Saying()
        replying = ""
        heldBack = overheard
        var held = ""
        /// The assistant took what was overheard: it shows, and what was held of the reply follows.
        func taken() {
            guard let words = heldBack else { return }
            heldBack = nil
            if !words.isEmpty { add(Line(mine: true, text: words)) }
            replying = held
            if let part = saying.add(held) { say(part, language: language) }
            held = ""
        }
        for try await event in server.events(home, run: run) {
            // an event already on its way when she was stopped (or this run
            // left for another) changes nothing
            guard !Task.isCancelled, self.run == run else { throw CancellationError() }
            switch event {
            case .delta(let text):
                if heldBack != nil {
                    held += text
                    if Overheard.mayBeQuiet(held) { continue }
                    taken()
                } else {
                    replying += text
                    if let part = saying.add(text) { say(part, language: language) }
                }
                stage = .speaking
                mood = .speaking
                caption = spokenPart(replying)
            case .interim:
                taken()
                if let part = saying.endMessage() { say(part, language: language) }
                if !replying.isEmpty { add(Line(mine: false, text: replying)) }
                replying = ""
            case .approval(let asked):
                taken()
                approval = asked
                approvalRun = run
                approving = false
                WKInterfaceDevice.current().play(.notification)
            case .answered:
                if event.closes(shown: approval?.requestId) { approval = nil }
            case .completed(let output):
                let reply = output.isEmpty ? replying + held : output
                ended(run)
                // not meant for her: back to resting, as if nothing was heard
                if heldBack != nil, Overheard.isQuiet(reply) {
                    heldBack = nil
                    return rest()
                }
                taken()
                if let part = saying.finish(reply) { say(part, language: language) }
                return await finish(reply, language: language, thanked: thanked, spoken: true)
            case .failed(let error):
                ended(run)
                if heldBack != nil {
                    heldBack = nil
                    return rest()
                }
                return show(.surprised, "That didn't work: \(error)")
            }
        }
        // the stream ends early only when it's cancelled (stopped, paused,
        // the server forgotten): left to answer's cleanup
        throw CancellationError()
    }

    /// Run `which` is over here (or whichever is current): an older
    /// exchange ending late leaves a newer run as it is.
    private func ended(_ which: String? = nil) {
        if let which, which != run { return }
        run = nil
        approval = nil
        approvalRun = nil
        approving = false
        for key in ["run", "runLanguage", "runOverheard"] { defaults.removeObject(forKey: key) }
    }

    /// A run that was under way when she was closed, picked up where it was,
    /// or its stored outcome read, as what it was: an overheard one stays
    /// held back until the assistant takes it.
    private func resume(_ run: String) {
        self.run = run
        let language = defaults.string(forKey: "runLanguage") ?? "en"
        let overheard = defaults.bool(forKey: "runOverheard")
        // a message she was saying gives way, so a tap is the run's from here
        voice.stop()
        caption = ""
        // busy from now, as for a question
        stage = .thinking
        exchange = Task {
            mood = .thinking
            do {
                try await follow(run, language: language, thanked: false, overheard: overheard ? "" : nil)
            } catch {
                guard !Task.isCancelled, self.run == run else { return }
                heldBack = nil
                ended(run)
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
        // stopped while she spoke: she doesn't settle, or listen again, as if she'd finished
        guard !Task.isCancelled else { return }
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
        fade()
    }

    /// The last words leave her face after 5 s, as on the Android app (the
    /// chat keeps them); what the agents wait on can show there again.
    private func fade() {
        fading?.cancel()
        fading = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled, !busy, !voice.speaks { caption = "" }
        }
    }

    private func rest() {
        stage = .idle
        mood = .idle
        then = nil
        caption = ""
        replying = ""
    }

    /// A line into the chat; one that can't be kept still shows until she closes.
    private func add(_ line: Line) {
        chat = (try? Inbox.append(line)) ?? chat + [line]
    }

    /// The chat as kept, the extension's messages with it; as it was if it can't be read.
    private func reloadChat() {
        if let kept = try? Inbox.lines() {
            chat = kept
            chatUnreadable = false
        }
    }

    /// Empty only once it's gone from the watch.
    func clearChat() {
        do {
            try Inbox.clear()
            chat = []
            chatUnreadable = false
        } catch {
            // the chat stays as it was; said only while she's free
            if !busy { show(.surprised, "I couldn't clear the chat: \(error.localizedDescription)", inChat: false) }
        }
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

    /// The language Apple's recognizer finds in typed words, when it's sure
    /// enough: at least 0.5, the Android app's cut for its own detector.
    nonisolated private static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.5 else {
            return nil
        }
        return language.rawValue
    }

    // MARK: Approvals

    /// The user's answer to `asked`, the request on screen when it was
    /// tapped: once, this session or deny; never always from the watch. One
    /// answer at a time; a tap on a request since replaced is dropped; one
    /// that doesn't get through leaves the request up to try again.
    /// `asked` is the whole request as shown (its execution generation
    /// with it) and `run` the run it came from: what's sent is what the user
    /// read, and an answer is applied only while that same request is up.
    func approve(_ asked: RunEvent.Approval, run askedRun: String?, _ choice: String) {
        guard let home, let run = askedRun, approval == asked, approvalRun == run, !approving else { return }
        approving = true
        Task {
            do {
                try await server.approve(home, run: run, approval: asked, choice: choice)
                guard still(home), approval == asked, approvalRun == run else { return }
                approval = nil
                approvalRun = nil
                approving = false
            } catch {
                guard still(home), approval == asked, approvalRun == run else { return }
                approving = false
                add(Line(mine: false, text: "\(connected.assistantName) didn't take the answer (\(error.localizedDescription)). Try again."))
            }
        }
    }

    // MARK: Agents

    func refreshAgents() async {
        guard let home, connected.agents, settings.pages.contains(Pages.agents) else { return }
        if let found = try? await server.waiting(home), still(home) { waiting = found }
    }

    /// An agent's item pushed while the watch last heard no agent was
    /// connected (one connected in the console since): what's connected is
    /// asked again, so the Agents page shows now, not at the next opening.
    private func itemPushed() async {
        if !connected.agents, let home, let hello = try? await server.hello(home), still(home) {
            learned(hello.connected)
        }
        await refreshAgents()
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
        guard let home, let kept = try? await server.commands(home), still(home) else { return }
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
        let agentsOff = apply(settings.with([name: value]))
        Task {
            if agentsOff { await Self.clearAgentNotifications() }
            await syncSettings()
        }
    }

    /// The settings as they are now, from here or the console: Pause turned
    /// on stops whatever she's hearing or saying, and Agents turned off takes
    /// its notifications away.
    /// Gives whether Agents was turned off: the caller awaits clearing its
    /// notifications (a push's handler before watchOS suspends her).
    private func apply(_ now: WatchSettings) -> Bool {
        let before = settings
        settings = now
        if now.paused, !before.paused { stop() }
        return before.pages.contains(Pages.agents) && !now.pages.contains(Pages.agents)
    }

    private static func clearAgentNotifications() async {
        let center = UNUserNotificationCenter.current()
        let agents = await center.deliveredNotifications().filter { $0.request.content.categoryIdentifier == "chamber" }
        center.removeDeliveredNotifications(withIdentifiers: agents.map(\.request.identifier))
    }

    /// The settings home, the watch's own changes sent first. One sync at a
    /// time: asked during one, it runs again after, so an older answer never
    /// lands after a newer one.
    /// Returns once the settings are as home has them, a sync already under
    /// way included: a push's handler waits on it before watchOS suspends her.
    func syncSettings() async {
        if let running = syncing {
            syncAgain = true
            return await running.value
        }
        let running = Task {
            repeat {
                syncAgain = false
                await syncOnce()
            } while syncAgain
            // no wait between the last look at syncAgain and this: a sync
            // asked for later starts its own
            syncing = nil
        }
        syncing = running
        await running.value
    }

    private func syncOnce() async {
        guard let home else { return }
        do {
            let sent = pending
            let remote: WatchSettings.Remote
            if sent.isEmpty {
                remote = try await server.settings(home)
            } else {
                remote = try await server.send(home, changes: sent, knows: serverKnows)
            }
            guard still(home) else { return }
            serverKnows = remote.knows
            pending = WatchSettings.unsent(pending, after: sent)
            defaults.set(Self.encodePending(pending), forKey: "pending")
            let agentsOff = apply(remote.settings.with(pending))
            // kept before the wait below, while this server is still the one paired
            defaults.set(try? JSONEncoder().encode(remote.settings), forKey: "settings")
            if agentsOff { await Self.clearAgentNotifications() }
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
        guard let keys = PushKeyStore.loadOrMake() else { return }
        let registration = PushRegistration(token: token, environment: Self.apnsEnvironment, topic: topic, keys: keys)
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
            return await receive(opened.id, opened.pushed)
        }
        if push.opened {
            reloadChat()
            if push.chamber { await itemPushed() }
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
        reloadChat()
        guard !busy else { return }
        caption = spokenPart(text)
        mood = .speaking
        then = nil
        say(spokenPart(text), language: Languages.of(text: text, heardAs: nil, second: settings.secondLanguage, detect: Self.detect))
        let words = caption
        Task {
            await voice.finished()
            // unless she was stopped, or says something else, meanwhile
            if !busy, mood == .speaking, caption == words { show(.happy, caption, inChat: false) }
        }
    }

    /// What a push said, acted on once.
    /// Returns once it's done what the push asked: a background push's
    /// handler awaits it, as watchOS may suspend her after.
    func receive(_ id: String, _ pushed: Pushed) async {
        switch pushed {
        case .message(let title, let text):
            // one the chat can't keep is still said, and not noted seen
            guard (try? Inbox.add(message: id, title: title, text: text)) ?? true else { return }
            announce(title: title, text: text)
        case .item:
            await itemPushed()
        case .listed:
            await refreshAgents()
        case .settings:
            await syncSettings()
        }
    }

    /// The messages the server kept for this watch: those a later push took
    /// the place of while it was away.
    private func fetchMessages() async {
        guard let home, let kept = try? await server.messages(home), still(home) else { return }
        for (id, pushed) in kept { await receive(id, pushed) }
        reloadChat()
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
