import Foundation

/// The Bitty server this watch is paired with, and the key it made for it.
public struct Home: Equatable, Sendable {
    public var url: URL
    public var key: String

    public init(url: URL, key: String) {
        self.url = url
        self.key = key
    }
}

/// Bitty's server, as this watch talks to it: every call but pairing carries
/// the watch's key, and goes only to the server it was paired with.
public struct Server: Sendable {
    let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: Pairing

    /// Asks `server` to pair this watch, named `name`, with `key`.
    public func pair(_ server: URL, name: String, key: String, adbPass: String? = nil) async throws -> Pairing.Asked {
        var request = URLRequest(url: server.appending(path: "v1/pair"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonBody(["name": name, "key_sha256": Pairing.digest(key), "adb_pass": adbPass])
        let answer = try await call(request)
        let fields = try JSONObject(answer)
        if fields.flag("paired") { return .paired }
        guard let code = fields.text("code") else { throw BittyError.unexpected("no code") }
        return .code(code)
    }

    /// Whether the code was typed yet; gone when it expired or pairing was closed.
    public func pairStatus(_ server: URL, key: String) async throws -> Pairing.Status {
        var request = URLRequest(url: server.appending(path: "v1/pair/status"))
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            return try JSONObject(try await call(request)).flag("paired") ? .paired : .waiting
        } catch BittyError.refused(let status, _) where status == 404 {
            return .gone
        }
    }

    // MARK: Hello and settings

    public func hello(_ home: Home) async throws -> Hello {
        do {
            return try Hello.parse(try await call(get(home, "v1/hello")))
        } catch BittyError.refused(let status, _) where status == 401 {
            throw BittyError.unpaired
        }
    }

    public func settings(_ home: Home) async throws -> WatchSettings.Remote {
        try WatchSettings.parse(try await call(get(home, "v1/watch/settings")))
    }

    /// Sends the watch's own changes; gives the settings as they are now on the server.
    public func send(_ home: Home, changes: [String: SettingValue], knows: Set<String>?) async throws -> WatchSettings.Remote {
        try WatchSettings.parse(try await call(put(home, "v1/watch/settings", WatchSettings.body(changes, knows: knows))))
    }

    // MARK: Runs (Bitty's run contract)

    /// Starts a run in the conversation `conversation` and gives its id;
    /// `instructions` are for this run only.
    public func startRun(_ home: Home, input: String, conversation: String, instructions: String?) async throws -> String {
        var request = post(home, "v1/runs", jsonBody(["input": input, "instructions": instructions]))
        request.setValue(conversation, forHTTPHeaderField: "X-Hermes-Session-Key")
        guard let run = try JSONObject(try await call(request)).textOrNumber("run_id") else {
            throw BittyError.unexpected("not a run")
        }
        return run
    }

    /// Answers an approval: `choice` is once, session or deny (never always
    /// from the watch). With session authority the answer is exactly the
    /// request, its generation and the choice.
    public func approve(_ home: Home, run: String, approval: RunEvent.Approval, choice: String) async throws {
        var fields: [String: Any?] = ["request_id": approval.requestId, "choice": choice]
        fields["execution_generation"] = approval.generation
        _ = try await call(post(home, "v1/runs/\(run)/approval", jsonBody(fields)))
    }

    /// How a run ended, from its stored outcome; nil while it's still going.
    public func outcome(_ home: Home, run: String) async throws -> RunEvent? {
        try RunEvent.outcome(try await call(get(home, "v1/runs/\(run)")))
    }

    /// A run's events until it ends. The run goes on at home whatever the
    /// watch's network does, so a stream that drops (or never opened) is
    /// picked up again where it was (`Last-Event-ID`, the last event's, used
    /// or not), or the run's stored outcome is read, for up to `recover` of
    /// waiting between tries. Only a refusal (4xx but 404) ends it at once.
    public func events(
        _ home: Home, run: String, retry: Duration = .seconds(1), recover: Duration = .seconds(60)
    ) -> AsyncThrowingStream<RunEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var last: String?
                // an event reached the caller: a stream without ids can't be
                // picked up again without saying it twice, so then only the
                // outcome is read
                var shown = false
                var waited = Duration.zero
                var tries = 0
                while !Task.isCancelled {
                    var failure: Error = BittyError.unexpected("the run's stream ended before the run did")
                    if last != nil || !shown {
                        do {
                            for try await (id, event) in stream(home, run: run, after: last) {
                                if let id { last = id }
                                // flowing again: the next drop has the whole wait
                                waited = .zero
                                tries = 0
                                guard let event else { continue }
                                shown = true
                                continuation.yield(event)
                                if event.ends {
                                    continuation.finish()
                                    return
                                }
                            }
                        } catch BittyError.refused(let status, let reason) where status != 404 && status < 500 {
                            continuation.finish(throwing: BittyError.refused(status: status, reason: reason))
                            return
                        } catch {
                            failure = error
                        }
                    }
                    do {
                        if let ended = try await outcome(home, run: run) {
                            continuation.yield(ended)
                            continuation.finish()
                            return
                        }
                    } catch BittyError.refused(let status, let reason) where status != 404 && status < 500 {
                        continuation.finish(throwing: BittyError.refused(status: status, reason: reason))
                        return
                    } catch {}
                    // 1, 2, 4, 8, then 10 s between tries: the Android app's waits
                    let wait = min(retry * (1 << min(tries, 4)), .seconds(10))
                    tries += 1
                    if waited + wait > recover {
                        continuation.finish(throwing: failure)
                        return
                    }
                    waited += wait
                    try? await Task.sleep(for: wait)
                }
                continuation.finish(throwing: CancellationError())
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One connection to a run's events: each with its id, and the event
    /// itself unless it's one the watch doesn't use (its id still counts).
    func stream(_ home: Home, run: String, after: String?) -> AsyncThrowingStream<(String?, RunEvent?), Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var request = get(home, "v1/runs/\(run)/events")
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                if let after { request.setValue(after, forHTTPHeaderField: "Last-Event-ID") }
                // no total limit: a run's events stream as long as it works;
                // the server's keepalive comes every 10 s
                request.timeoutInterval = 60
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                        // a refusal says why in its body, a short one
                        var reason = Data()
                        for try await byte in bytes.prefix(300) { reason.append(byte) }
                        try checked(response, body: reason)
                    }
                    var parser = EventStream(lastId: after)
                    // URLSession's `lines` skips blank lines, which end events
                    var line: [UInt8] = []
                    for try await byte in bytes {
                        guard byte == UInt8(ascii: "\n") else {
                            line.append(byte)
                            continue
                        }
                        if line.last == UInt8(ascii: "\r") { line.removeLast() }
                        if let event = parser.line(String(decoding: line, as: UTF8.self)) {
                            continuation.yield((event.id, RunEvent.parse(event.data)))
                        }
                        line.removeAll(keepingCapacity: true)
                    }
                    continuation.finish(throwing: BittyError.unexpected("the run's stream ended before the run did"))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Voice (the worker, through the server)

    /// What was said in `pcm` (16 kHz, 16-bit, mono), and the language it was
    /// heard in. The worker is busy at night with the transcripts and answers
    /// late or never: `limit` is short (the Android app's 12 s, its 30 s of
    /// speech at most included), so the watch's own ears take over.
    public func hear(_ home: Home, pcm: Data, limit: TimeInterval = 12) async throws -> (text: String, language: String?) {
        var request = post(home, "v1/voice/hear", pcm)
        request.setValue("audio/L16; rate=16000", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = limit
        let answer = try JSONObject(try await call(request))
        guard let text = answer.text("text") else { throw BittyError.unexpected("nothing heard") }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), answer.text("language"))
    }

    /// The worker's speech for `text`: 24 kHz, 16-bit mono PCM (`sayRate`),
    /// within `limit` (the Android app's 8 s a sentence), else the watch's
    /// own voice says it before the silence is awkward.
    public func say(_ home: Home, text: String, voice: String?, limit: TimeInterval = 8) async throws -> Data {
        var request = post(home, "v1/voice/say", jsonBody(["text": text, "voice": voice]))
        request.timeoutInterval = limit
        let (data, response) = try await session.data(for: request)
        try checked(response, body: data)
        guard (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Sample-Rate") == String(Server.sayRate) else {
            throw BittyError.unexpected("not \(Server.sayRate) Hz")
        }
        return data
    }

    public static let sayRate = 24_000

    /// The worker's voices in `language`: (id, name, about).
    public func voices(_ home: Home, language: String) async throws -> [(id: String, name: String, about: String)] {
        let data = try await call(get(home, "v1/voice/voices"))
        guard let listed = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw BittyError.unexpected("not a list of voices")
        }
        return listed.map(JSONObject.init).filter { ($0.text("language") ?? "en") == language }.compactMap { voice in
            guard let id = voice.text("id") else { return nil }
            return (id, voice.text("name") ?? id, voice.text("about") ?? "")
        }
    }

    // MARK: Agents

    public func waiting(_ home: Home) async throws -> Waiting {
        try Waiting.parse(try await call(get(home, "v1/chamber")))
    }

    /// Answers `item` with `action` and the fields' `values`; gives what was
    /// done ("allowed", "sent", …). Answered elsewhere is `BittyError.gone`.
    public func answer(_ home: Home, item: ChamberItem, action: String, values: [String: ChamberValue]) async throws -> String {
        let body = jsonBody(["id": item.id, "ref": item.ref, "action": action, "values": values.mapValues(\.json)])
        do {
            return try JSONObject(try await call(post(home, "v1/chamber/answer", body))).text("done") ?? "answered"
        } catch BittyError.refused(let status, _) where status == 410 {
            throw BittyError.gone
        }
    }

    // MARK: Commands

    public func commands(_ home: Home) async throws -> Known {
        try Known.parse(try await call(get(home, "v1/commands")))
    }

    /// Runs command `id` and gives what Bitty says of it; nil when the server
    /// no longer has it (ask the assistant instead).
    public func runCommand(_ home: Home, id: String) async throws -> String? {
        try await command(home, "run", ["id": id]).flatMap { try JSONObject($0).text("reply") }
    }

    /// What Home Assistant's own assistant did or answered for `words`; nil
    /// when it didn't understand them (ask the assistant instead).
    public func askHome(_ home: Home, words: String) async throws -> String? {
        try await command(home, "home", ["text": Known.forHome(words)]).flatMap { try JSONObject($0).text("reply") }
    }

    public func approveCommand(_ home: Home, id: String) async throws { _ = try await command(home, "approve", ["id": id]) }
    public func removeCommand(_ home: Home, id: String) async throws { _ = try await command(home, "remove", ["id": id]) }
    public func enableCommand(_ home: Home, id: String, on: Bool) async throws {
        _ = try await command(home, "enable", ["id": id, "enabled": on])
    }

    /// Posts to commands/`route`; nil when the server has no such command (404).
    private func command(_ home: Home, _ route: String, _ fields: [String: Any?]) async throws -> Data? {
        do {
            return try await call(post(home, "v1/commands/\(route)", jsonBody(fields)))
        } catch BittyError.refused(let status, _) where status == 404 {
            return nil
        }
    }

    // MARK: Pushes

    /// Gives the server where APNs reaches this watch and the keys to seal
    /// for it, or nil to drop them.
    public func register(_ home: Home, push: PushRegistration?) async throws {
        let fields: [String: Any?] = if let push {
            ["apns": ["token": push.token, "environment": push.environment.rawValue, "topic": push.topic],
             "keys": ["p256dh": push.p256dh, "auth": push.auth]]
        } else {
            ["apns": NSNull()]
        }
        _ = try await call(post(home, "v1/push/register", jsonBody(fields)))
    }

    /// The messages the server kept for this watch that haven't expired:
    /// APNs keeps only the newest push while a watch is away.
    public func messages(_ home: Home, now: Date = .now) async throws -> [(id: String, pushed: Pushed)] {
        try Pushed.kept(try await call(get(home, "v1/messages")), now: now)
    }

    // MARK: Requests

    func get(_ home: Home, _ path: String) -> URLRequest {
        var request = URLRequest(url: home.url.appending(path: path))
        request.setValue("Bearer \(home.key)", forHTTPHeaderField: "Authorization")
        return request
    }

    func post(_ home: Home, _ path: String, _ body: Data) -> URLRequest {
        var request = get(home, path)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    func put(_ home: Home, _ path: String, _ body: Data) -> URLRequest {
        var request = post(home, path, body)
        request.httpMethod = "PUT"
        return request
    }

    func call(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try checked(response, body: data)
        return data
    }

    /// A refusal as `BittyError.refused`, with the server's reason: its
    /// first 300 bytes, as the Android app keeps (a reason is a line).
    func checked(_ response: URLResponse, body: Data?) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw BittyError.unexpected("not an HTTP answer")
        }
        guard (200..<300).contains(status) else {
            let reason = body.map { String(decoding: $0.prefix(300), as: UTF8.self) }
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            throw BittyError.refused(status: status, reason: reason ?? "Bitty's server answered \(status)")
        }
    }
}
