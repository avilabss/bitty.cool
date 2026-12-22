import XCTest

/// What a user can do, tapped through on the simulator against the real
/// server and the stand-ins around it (standins.py).
final class Scenarios: XCTestCase {
    let env = ProcessInfo.processInfo.environment
    var app: XCUIApplication!
    let server = "http://localhost:8660"
    let standins = "http://localhost:8655"
    lazy var shots = env["BITTY_SHOTS"]!
    lazy var audio = env["BITTY_AUDIO"]!

    // MARK: talking to the outside

    @discardableResult
    func http(_ method: String, _ url: String, _ body: Any? = nil, token: String? = nil) -> (Int, Any?) {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        request.timeoutInterval = 30
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue("1", forHTTPHeaderField: "X-Bitty-Console")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try! JSONSerialization.data(withJSONObject: body)
        }
        let done = expectation(description: url)
        var result: (Int, Any?) = (0, nil)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            result = ((response as? HTTPURLResponse)?.statusCode ?? 0, data.flatMap { try? JSONSerialization.jsonObject(with: $0) })
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 35)
        return result
    }

    var consoleToken: String { env["BITTY_TOKEN"]! }
    func console(_ path: String, _ body: Any) -> Any? { http("POST", "http://localhost:8650/v1/console/" + path, body, token: consoleToken).1 }
    func set(_ values: [String: Any]) { http("POST", standins + "/set", values) }
    func state() -> [String: Any] { http("GET", standins + "/state").1 as? [String: Any] ?? [:] }
    func settings(_ values: [String: Any]) { _ = console("watch", ["watch": values]) }
    func serverSettings() -> [String: Any] {
        ((http("GET", "http://localhost:8650/v1/console/watch", token: consoleToken).1 as? [String: Any])?["watch"] as? [String: Any]) ?? [:]
    }
    func said() -> [String] { state()["said"] as? [String] ?? [] }
    /// The newest push the server sent APNs, handed to the simulator as it was.
    @discardableResult
    func deliver(where wanted: (([String: Any]) -> Bool)? = nil) -> Bool {
        for _ in 0..<20 {
            let pushes = state()["pushes"] as? [[String: Any]] ?? []
            if let push = pushes.last(where: { wanted?($0) ?? true }) {
                let (code, _) = http("POST", standins + "/push", push["body"])
                return code == 200
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    // MARK: the watch

    func shot(_ name: String) {
        try! XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(shots)/\(name).png"))
    }

    /// Every wait is a limit, not a pace: some times what it takes on a Mac
    /// with nothing else to do.
    func until(_ seconds: Double, _ what: String, file: StaticString = #filePath, line: UInt = #line, _ check: () -> Bool) {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            if check() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        shot("FAIL-\(name.filter(\.isLetter))-\(line)")
        print("TREE-FAIL \(what)", app.debugDescription)
        XCTFail("never: \(what)", file: file, line: line)
    }

    func face() -> String {
        let found = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Bitty, '")).firstMatch
        return found.exists ? String(found.label.dropFirst("Bitty, ".count)) : ""
    }
    func text(_ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", part, part)).firstMatch
    }
    func count(_ part: String) -> Int {
        // the elements as VoiceOver meets them, one per bubble
        Set(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", part)).allElementsBoundByIndex.map(\.frame.minY)).count
    }
    func tapFace() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }

    func launch(audio file: String? = nil) {
        app = XCUIApplication()
        app.launchEnvironment["BITTY_CHECK_DIR"] = env["BITTY_CHECK_DIR"]
        app.launchEnvironment["BITTY_CHECK_AUDIO"] = "\(audio)/\(file ?? "quiet.wav")"
        app.launch()
        allow()
        until(10, "her face or pairing") { !face().isEmpty || app.textFields["Its address"].exists }
    }

    func allow() {
        let carousel = XCUIApplication(bundleIdentifier: "com.apple.Carousel")
        for _ in 0..<4 {
            for owner in [app!, carousel] where owner.buttons["Allow"].exists { owner.buttons["Allow"].tap(); return }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    enum Place { case chat, agents, settings }
    func go(_ place: Place, file: StaticString = #filePath, line: UInt = #line) {
        // eight swipes: four pages there and back
        for _ in 0..<8 {
            let there: XCUIElement = switch place {
            case .chat: app.textFields["Type"]
            case .agents: app.staticTexts["Agents"]
            case .settings: app.switches.firstMatch
            }
            // the Agents title is found on the page beside it too, off the
            // screen: on it, it starts in the left half (a screen is 162 points
            // wide at least)
            if there.exists, place == .agents ? app.navigationBars["Agents"].exists && (0..<81).contains(there.frame.minX) : there.isHittable { Thread.sleep(forTimeInterval: 0.6); return }
            // Settings is the last page
            if app.staticTexts["Settings"].exists, app.switches.firstMatch.isHittable { app.swipeRight() } else { app.swipeLeft() }
            Thread.sleep(forTimeInterval: 0.8)
        }
        shot("FAIL-go-\(place)")
        print("TREE-FAIL go", app.debugDescription)
        XCTFail("couldn't get to \(place)", file: file, line: line)
    }

    func ask(_ words: String) {
        go(.chat)
        let field = app.textFields["Type"]
        for _ in 0..<4 where !field.isHittable { app.swipeUp() }
        for _ in 0..<3 where !app.buttons["Done"].exists { field.tap(); Thread.sleep(forTimeInterval: 1) }
        app.typeText(words)
        app.buttons["Done"].tap()
        Thread.sleep(forTimeInterval: 0.7)
    }

    func scrollTo(_ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 0.3) }
    }

    func pairIfNeeded() {
        guard app.textFields["Its address"].exists else { return }
        _ = console("watches/pairing", ["open": true])
        app.textFields["Its address"].tap()
        Thread.sleep(forTimeInterval: 1)
        app.typeText(server)
        app.buttons["Done"].tap()
        let code = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^([0-9A-Z] )+[0-9A-Z]$'")).firstMatch
        until(15, "a pairing code") { code.exists }
        shot("pair-code")
        _ = console("watches/pairing", ["approve": code.label.replacingOccurrences(of: " ", with: "")])
        until(20, "paired: her face") { allow(); return !face().isEmpty }
        Thread.sleep(forTimeInterval: 3)
        allow()
        Thread.sleep(forTimeInterval: 2)
    }

    override func setUp() {
        continueAfterFailure = true
        http("POST", standins + "/line/on")
        http("POST", standins + "/dim/off")
        http("POST", standins + "/reset")
        set(["story": story])
        settings(["paused": false, "speak": true, "follow_ups": false, "hearing": "worker", "speaking": "worker",
                  "second_language": NSNull(), "pages": ["chat", "agents"]])
        launch()
        pairIfNeeded()
    }

    /// the story this test is told: the chat outlives the test, and has the others' too
    let story = Int.random(in: 1000...9999)
    var wholeStory: String { "Bitty: " + (1...30).map { "Sentence number \($0) of story \(story)." }.joined(separator: " ") }

    // MARK: the scenarios

    /// Asked, streamed, spoken in order; and her last words leave her face.
    func test01Ask() {
        ask("hello there")
        until(15, "the answer in the chat") { text("Bitty: Here is a short answer. And its second sentence.").exists }
        until(15, "both sentences spoken") { said().count >= 2 }
        XCTAssertEqual(said(), ["Here is a short answer.", "And its second sentence."])
        shot("01-answer")
        let asked = (state()["asked"] as? [[String: Any]])?.last
        XCTAssertTrue((asked?["session"] as? String ?? "").hasPrefix("bitty-watch-"))
        app.swipeRight()
        until(8, "her face at rest") { ["happy", "resting"].contains(face()) }
        Thread.sleep(forTimeInterval: 8)
        shot("01-face-later")
        XCTAssertFalse(text("short answer").exists && text("short answer").isHittable, "her last words never left her face")
    }

    var agentToken: String { env["BITTY_AGENT"]! }
    func agentAsk(_ body: [String: Any]) -> String {
        let ref = ((http("POST", "http://localhost:8650/v1/agent/ask", body, token: agentToken).1 as? [String: Any])?["ref"] as? String) ?? ""
        addTeardownBlock { [self] in _ = http("DELETE", "http://localhost:8650/v1/agent/ask/\(ref)", token: agentToken) }
        return ref
    }

    /// The hook's poll, as bitty-agent does it: called, it waits for the answer.
    func answer(to ref: String) -> () -> [String: Any] {
        let answered = expectation(description: "the hook's answer")
        var answer: [String: Any]?
        var poll = URLRequest(url: URL(string: "http://localhost:8650/v1/agent/ask/\(ref)?wait=50")!)
        poll.setValue("Bearer \(agentToken)", forHTTPHeaderField: "Authorization")
        poll.timeoutInterval = 60
        URLSession.shared.dataTask(with: poll) { data, _, _ in
            answer = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            answered.fulfill()
        }.resume()
        return { [self] in wait(for: [answered], timeout: 20); return answer ?? [:] }
    }

    func pick(_ options: [String]) {
        for option in options {
            // its label, or its label and description
            let button = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", option, option + ",")).firstMatch
            scrollTo(button)
            button.tap()
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    /// Claude Code waits: she asks for the user, it opens, the tap answers it.
    func test02Agents() {
        ask("hello there")
        until(15, "an answer first") { text("Bitty: Here is a short answer").exists }
        let ref = agentAsk(["harness": "claude-code", "kind": "permission", "session": ["id": "s-1", "cwd": "/home/user/code/website"],
                            "tool": "Bash", "input": ["command": "rm -rf build", "description": "Clean the build"]])
        XCTAssertFalse(ref.isEmpty)
        let hook = answer(to: ref)
        XCTAssertTrue(deliver { ($0["headers"] as? [String: Any])?["apns-push-type"] as? String == "alert" })
        for _ in 0..<3 where face().isEmpty || !text("Bitty, ").isHittable { app.swipeRight(); Thread.sleep(forTimeInterval: 0.8) }
        until(15, "her face asks for the user") { face() == "asking for you" }
        shot("02-asking")
        tapFace()
        until(6, "the Agents page") { text("Clean the build").exists || text("Bash").exists }
        shot("02-agents")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Clean' OR label CONTAINS 'Bash' OR label CONTAINS 'website'")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("02-item")
        let allow = app.buttons["Allow"]
        scrollTo(allow)
        allow.tap()
        XCTAssertEqual(hook()["action"] as? String, "once")
        until(8, "the list empty again") { text("Nothing waits on you").exists }
        shot("02-done")
    }

    /// A question with choices: one of them picked, several of the other.
    func test03AgentQuestion() {
        let ref = agentAsk(["harness": "claude-code", "kind": "question", "session": ["id": "s-2", "cwd": "/home/user/code/website"], "tool": "AskUserQuestion",
                            "questions": [["question": "Which colour?", "header": "Colour", "options": [["label": "Red", "description": "Warm"], ["label": "Blue", "description": "Cool"]], "multiSelect": false],
                                          ["question": "Which sizes?", "header": "Sizes", "options": [["label": "S", "description": ""], ["label": "L", "description": ""]], "multiSelect": true]]])
        let hook = answer(to: ref)
        XCTAssertTrue(deliver { ($0["headers"] as? [String: Any])?["apns-push-type"] as? String == "alert" })
        until(15, "asking") { face() == "asking for you" }
        tapFace()
        Thread.sleep(forTimeInterval: 1.5)
        shot("03-list")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Studio'")).firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot("03-question")
        pick(["Blue", "S", "L"])
        shot("03-picked")
        let send = app.buttons["Send"]
        scrollTo(send)
        send.tap()
        XCTAssertEqual(hook()["values"] as? NSDictionary, ["q0": "Blue", "q1": ["S", "L"]])
    }

    /// An approval: a failure leaves it up, "this session" is behind More, the tap answers it.
    func test04Approval() {
        set(["refuse_approvals": 1])
        ask("approve this please")
        until(15, "the approval") { app.buttons["Allow once"].exists }
        shot("04-approval")
        XCTAssertFalse(app.buttons["Allow this session"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'always'")).firstMatch.exists)
        scrollTo(app.buttons["Allow once"])
        app.buttons["Allow once"].tap()
        until(8, "the refused answer") { (state()["approvals"] as? [Any])?.count == 1 }
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(app.buttons["Allow once"].exists, "a failed answer took the approval away")
        scrollTo(app.buttons["More"])
        app.buttons["More"].tap()
        let session = app.buttons["Allow this session"]
        scrollTo(session)
        shot("04-more")
        session.tap()
        until(15, "the run goes on") { text("Bitty: You said session.").exists }
        let last = (state()["approvals"] as? [[String: Any]])?.last
        XCTAssertEqual(last?["request_id"] as? String, "req-1")
        XCTAssertTrue(text("I need to check with you").exists)
        shot("04-done")
    }

    /// A second request takes the first's place: More is folded again, and the answer is the second's.
    func test05ApprovalReplaced() {
        ask("approve twice")
        until(15, "the first") { text("First: clean the build").exists }
        scrollTo(app.buttons["More"])
        app.buttons["More"].tap()
        until(15, "the second") { text("Second: push it").exists }
        XCTAssertFalse(app.buttons["Allow this session"].exists)
        scrollTo(app.buttons["Deny"])
        app.buttons["Deny"].tap()
        until(15, "answered") { text("Bitty: The second was answered deny.").exists }
        let all = state()["approvals"] as? [[String: Any]] ?? []
        XCTAssertEqual(all.map { $0["request_id"] as? String }, ["req-b"])
    }

    /// A tap on her face stops her: nothing more is said, and she takes the next question at once.
    func test06Stop() {
        ask("tell me a story")
        until(15, "she's telling it") { said().count >= 2 }
        app.swipeRight()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(face(), "speaking")
        shot("06-speaking")
        tapFace()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(face(), "resting")
        let then = said().count
        Thread.sleep(forTimeInterval: 6)
        XCTAssertEqual(said().count, then, "she went on after being stopped")
        XCTAssertEqual((state()["heard"] as? [Any])?.count, 0, "stopping her opened the microphone")
        shot("06-stopped")
        ask("hello again")
        until(15, "the next answer") { text("Bitty: Here is a short answer").exists }
    }

    /// Pause on the watch, mid-story: quiet at once, and home knows; asked, she says she's paused.
    func test07Pause() {
        ask("tell me a story")
        until(15, "she's telling it") { said().count >= 2 }
        go(.settings)
        shot("07-settings")
        app.switches.firstMatch.tap()
        Thread.sleep(forTimeInterval: 1.5)
        let then = said().count
        Thread.sleep(forTimeInterval: 6)
        XCTAssertEqual(said().count, then, "she went on while paused")
        until(8, "home knows") { serverSettings()["paused"] as? Bool == true }
        for _ in 0..<4 { app.swipeRight(); Thread.sleep(forTimeInterval: 0.6) }
        XCTAssertEqual(face(), "sleepy")
        shot("07-paused")
        tapFace()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(text("I'm paused").exists)
        XCTAssertEqual((state()["heard"] as? [Any])?.count, 0)
        // typed still works, unsaid
        ask("hello there")
        until(15, "answered in writing") { text("Bitty: Here is a short answer").exists }
        XCTAssertEqual(said().count, then, "she spoke while paused")
    }

    /// Pause in the console, mid-story: the server's own nudge, delivered, silences her.
    func test08PauseFromConsole() {
        ask("tell me a story")
        until(15, "she's telling it") { said().count >= 2 }
        settings(["paused": true])
        XCTAssertTrue(deliver { ($0["headers"] as? [String: Any])?["apns-push-type"] as? String == "background" }, "no nudge: \(state()["pushes"] ?? "")")
        Thread.sleep(forTimeInterval: 4)
        let then = said().count
        Thread.sleep(forTimeInterval: 6)
        XCTAssertEqual(said().count, then, "she went on after Pause in the console")
        app.swipeRight()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(face(), "sleepy")
    }

    /// Spoken to: heard by the worker, done by Home Assistant.
    func test09Voice() {
        launch(audio: "speech.caf")
        set(["hear": ["turn on the lamp in the study"]])
        tapFace()
        allow()
        Thread.sleep(forTimeInterval: 1)
        shot("09-listening")
        until(15, "she heard it") { (state()["heard"] as? [Int])?.count == 1 }
        until(10, "Home Assistant did it") { (state()["home"] as? [String])?.count == 1 }
        until(10, "she says so") { said().contains { $0.contains("Turned on the lamp") } }
        let bytes = (state()["heard"] as? [Int])?.first ?? 0
        let seconds = Double(bytes) / 32000 // 16 kHz, 2 bytes a sample
        print("HEARD-SECONDS", seconds)
        // about two seconds of speech, the second before it at most, and the pause that ended it
        XCTAssertTrue((1.8...4.5).contains(seconds), "\(seconds) s")
        go(.chat)
        XCTAssertTrue(text("You: turn on the lamp in the study").exists)
        XCTAssertTrue(text("Bitty: Turned on the lamp").exists)
        XCTAssertEqual((state()["asked"] as? [Any])?.count, 0, "asked the assistant as well")
    }

    /// Follow-ups: one the assistant lets pass leaves no trace; one for her is answered.
    func test10FollowUps() {
        settings(["follow_ups": true])
        launch(audio: "speech.caf")
        set(["hear": ["how are you", "pass me the salt would you", "", ""], "say_seconds": 0.5])
        tapFace()
        allow()
        until(20, "asked, then the follow-up heard and judged") { (state()["asked"] as? [[String: Any]])?.count == 2 }
        XCTAssertEqual((state()["asked"] as? [[String: Any]])?.last?["overheard"] as? Bool, true)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(text("salt").exists)
        go(.chat)
        shot("10-passed")
        XCTAssertFalse(text("salt").exists, "an overheard one reached the chat")
        XCTAssertFalse(text("∅").exists)
        app.swipeRight()
        Thread.sleep(forTimeInterval: 1)
        set(["hear": ["how are you", "and this one is for you bitty", "", ""]])
        tapFace()
        until(25, "the one for her asked") { ((state()["asked"] as? [[String: Any]])?.last?["input"] as? String ?? "").contains("for you") }
        go(.chat)
        until(15, "the one for her in the chat") { text("You: and this one is for you bitty").exists }
        shot("10-taken")
    }

    /// Nothing said: she says so, and nothing is sent.
    func test11Silence() {
        tapFace()
        allow()
        until(20, "she heard nothing") { text("I didn't hear anything").exists }
        shot("11-silence")
        XCTAssertEqual((state()["heard"] as? [Any])?.count, 0)
    }

    /// The worker can't hear: the watch's own input takes the question.
    func test12WorkerAway() {
        launch(audio: "speech.caf")
        set(["hear_status": 503])
        tapFace()
        allow()
        until(20, "the watch's own input") { app.textFields["Ask Bitty"].exists }
        shot("12-dictation")
        app.textFields["Ask Bitty"].tap()
        Thread.sleep(forTimeInterval: 1)
        app.typeText("hello from the sheet")
        app.buttons["Done"].tap()
        until(15, "asked") { (state()["asked"] as? [[String: Any]])?.last?["input"] as? String == "hello from the sheet" }
        until(10, "the sheet gone") { !app.textFields["Ask Bitty"].exists }
    }

    /// The line drops mid-answer: picked up where it was, nothing twice.
    func test13Dropped() {
        ask("drop the line")
        until(30, "the whole answer") { text("Bitty: The line dropped in the middle and I carried on without repeating myself.").exists }
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(said().joined(separator: " ").components(separatedBy: "line dropped").count, 2, "\(said())")
    }

    /// The network goes for a while mid-answer, and comes back.
    func test14NetworkAway() {
        ask("tell me a story")
        until(15, "she's telling it") { said().count >= 2 }
        http("POST", standins + "/line/off")
        Thread.sleep(forTimeInterval: 12)
        http("POST", standins + "/line/on")
        until(60, "the whole story, once") { count(wholeStory) == 1 }
        shot("14-back")
    }

    /// Closed mid-answer and opened again: the run is picked up, its answer in the chat once.
    func test15Reopened() {
        ask("tell me a story")
        until(15, "she's telling it") { said().count >= 1 }
        app.terminate()
        Thread.sleep(forTimeInterval: 2)
        launch()
        until(8, "she goes on") { ["thinking", "speaking"].contains(face()) }
        go(.chat)
        until(50, "the whole story") { count(wholeStory) == 1 }
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(count(wholeStory), 1, "its answer is in the chat twice")
    }

    /// Away from home: said so, the settings changed here sent once it's back.
    func test16Offline() {
        http("POST", standins + "/line/off")
        launch()
        until(20, "she can't reach home") { face() == "can't reach home" || text("I can't reach home").exists }
        shot("16-offline")
        ask("are you there")
        until(90, "told it didn't work") { text("That didn't work").exists || text("can't reach home").exists }
        shot("16-asked")
        go(.settings)
        app.switches.firstMatch.tap()
        Thread.sleep(forTimeInterval: 2)
        http("POST", standins + "/line/on")
        launch()
        until(15, "the change made it home") { serverSettings()["paused"] as? Bool == true }
    }

    /// A command she proposed: approved on the watch, then instant.
    func test17Command() {
        let connector = env["BITTY_CONNECTOR"]!
        let phrase = "count check \(Int.random(in: 1000...9999))".map { $0.isNumber ? ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"][Int(String($0))!] + " " : String($0) }.joined().trimmingCharacters(in: .whitespaces)
        let (code, _) = http("POST", "http://localhost:8650/v1/connector/commands/propose", ["phrases": [phrase], "command": "echo \(phrase)", "description": "Checks the count."], token: connector)
        XCTAssertEqual(code, 201)
        go(.settings)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Commands'")).firstMatch
        scrollTo(row)
        row.tap()
        let approve = app.buttons["Approve"].firstMatch
        until(8, "the proposal") { approve.exists }
        shot("17-proposal")
        scrollTo(approve)
        approve.tap()
        until(8, "approved") { !app.buttons["Approve"].exists }
        shot("17-approved")
        // the plugin's runner
        let ran = expectation(description: "ran")
        var next = URLRequest(url: URL(string: "http://localhost:8650/v1/connector/commands/next?wait=50")!)
        next.setValue("Bearer \(connector)", forHTTPHeaderField: "Authorization")
        next.timeoutInterval = 60
        URLSession.shared.dataTask(with: next) { data, _, _ in
            guard let data, let job = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = job["id"] else { return ran.fulfill() }
            var done = URLRequest(url: URL(string: "http://localhost:8650/v1/connector/commands/\(id)/done")!)
            done.httpMethod = "POST"
            done.setValue("Bearer \(connector)", forHTTPHeaderField: "Authorization")
            done.httpBody = try! JSONSerialization.data(withJSONObject: ["exit": 0, "out": "All green on the count.", "err": "", "timed_out": false])
            URLSession.shared.dataTask(with: done) { _, _, _ in ran.fulfill() }.resume()
        }.resume()
        launch()
        Thread.sleep(forTimeInterval: 3)
        ask(phrase)
        wait(for: [ran], timeout: 55)
        until(10, "its answer") { text("Bitty: All green on the count").exists }
        XCTAssertEqual((state()["asked"] as? [Any])?.count, 0, "went to the assistant too")
    }

    /// Every settings screen opens; what's changed reaches home.
    func test18Settings() {
        go(.settings)
        for (row, inside) in [("Conversation", "Speak replies"), ("Languages", "Second language"), ("Pages", "Move Agents earlier"), ("Watch & server", "Paired with")] {
            let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", row)).firstMatch
            scrollTo(button)
            button.tap()
            until(6, "\(row) open") { text(inside).exists }
            shot("18-\(row.prefix(5))")
            if row == "Conversation" {
                app.switches["Speak replies"].firstMatch.tap()
                until(8, "speak off at home") { serverSettings()["speak"] as? Bool == false }
            }
            if row == "Pages" {
                app.switches.firstMatch.tap()
                until(8, "a page off at home") { (serverSettings()["pages"] as? [String])?.count == 1 }
                Thread.sleep(forTimeInterval: 1)
                shot("18-Pages-off")
            }
            app.navigationBars.buttons.firstMatch.tap()
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// Cleared, the chat stays cleared after reopening.
    func test19ClearChat() {
        ask("hello there")
        until(15, "an answer") { text("Bitty: Here is a short answer").exists }
        Thread.sleep(forTimeInterval: 3)
        go(.settings)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Conversation'")).firstMatch.tap()
        let clear = app.buttons["Clear chat"]
        until(6, "Clear chat") { clear.exists }
        scrollTo(clear)
        clear.tap()
        Thread.sleep(forTimeInterval: 1)
        launch()
        go(.chat)
        until(5, "an empty chat") { text("Nothing said yet").exists }
    }

    /// Unpaired in the console: she finds out when she opens, and pairs again.
    func test21UnpairedThere() {
        for watch in ((http("GET", "http://localhost:8650/v1/console/watches", token: consoleToken).1 as? [String: Any])?["watches"] as? [[String: Any]]) ?? [] {
            _ = console("watches/\(watch["id"]!)", ["forget": true])
        }
        app.terminate()
        launch()
        until(15, "asks to be paired") { app.textFields["Its address"].exists }
        shot("21-unpaired")
        pairIfNeeded()
        ask("hello there")
        until(15, "works again") { text("Bitty: Here is a short answer").exists }
    }

    /// Forgotten on the watch mid-story: quiet, unregistered at home, and pairs again.
    func test22Forget() {
        ask("tell me a story")
        until(15, "she's telling it") { said().count >= 2 }
        go(.settings)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Watch & server'")).firstMatch
        scrollTo(row)
        row.tap()
        let host = app.buttons["localhost"]
        until(6, "the server's name") { host.exists }
        scrollTo(host)
        host.tap()
        until(6, "asked to confirm") { app.buttons["Forget"].exists }
        shot("22-forget")
        app.buttons["Forget"].tap()
        until(8, "asks to be paired") { app.textFields["Its address"].exists }
        let then = said().count
        Thread.sleep(forTimeInterval: 5)
        XCTAssertEqual(said().count, then, "she went on after being forgotten")
        pairIfNeeded()
        ask("hello there")
        until(15, "works again") { text("Bitty: Here is a short answer").exists }
    }

    /// A message with her on screen: into the chat and said; and one while she's closed.
    func test23Messages() {
        let connector = env["BITTY_CONNECTOR"]!
        let n = Int.random(in: 1000...9999)
        http("POST", "http://localhost:8650/v1/connector/notify", ["text": "The backup \(n) finished."], token: connector)
        XCTAssertTrue(deliver())
        until(10, "she says it") { said().contains { $0.contains("The backup \(n) finished") } }
        go(.chat)
        XCTAssertEqual(count("Bitty: The backup \(n) finished."), 1)
        app.terminate()
        // three while she's away: APNs keeps the newest only, home keeps them all
        for i in 1...3 { http("POST", "http://localhost:8650/v1/connector/notify", ["text": "Missed \(n) number \(i)."], token: connector) }
        XCTAssertTrue(deliver())
        Thread.sleep(forTimeInterval: 3)
        shot("23-notification")
        launch()
        go(.chat)
        until(10, "all three, once each") { (1...3).allSatisfy { count("Bitty: Missed \(n) number \($0).") == 1 } }
        shot("23-missed")
    }

    /// Asked for an OK while in Settings, and dimmed there: each time, back where it was.
    func test24WhereItWas() {
        ask("ask me later")
        go(.settings)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Pages'")).firstMatch
        scrollTo(row)
        row.tap()
        until(5, "Pages open") { text("Move Agents earlier").exists }
        until(15, "the approval") { app.buttons["Deny"].exists }
        scrollTo(app.buttons["Deny"])
        app.buttons["Deny"].tap()
        until(8, "Pages again") { text("Move Agents earlier").exists }
        shot("24-after-approval")
        http("POST", standins + "/dim/on")
        Thread.sleep(forTimeInterval: 2)
        shot("24-dimmed")
        http("POST", standins + "/dim/off")
        until(8, "Pages once more") { app.switches["Agents"].firstMatch.isHittable || app.switches.firstMatch.isHittable }
        shot("24-awake")
    }

    /// What's half typed in is still there after the screen dims.
    func test25DimmedWhileTyping() {
        let ref = agentAsk(["harness": "claude-code", "kind": "question", "session": ["id": "s-3", "cwd": "/home/user/code/website"], "tool": "AskUserQuestion",
                            "questions": [["question": "Which colour?", "header": "Colour", "options": [["label": "Red", "description": ""], ["label": "Blue", "description": ""]], "multiSelect": false],
                                          ["question": "Which size?", "header": "Size", "options": [["label": "S", "description": ""], ["label": "L", "description": ""]], "multiSelect": false]]])
        XCTAssertFalse(ref.isEmpty)
        let hook = answer(to: ref)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Studio'")).firstMatch
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeLeft(); Thread.sleep(forTimeInterval: 1.5) }
        row.tap()
        let blue = app.buttons["Blue"]
        until(5, "its choices") { blue.exists }
        pick(["Blue"])
        shot("25-picked")
        http("POST", standins + "/dim/on")
        Thread.sleep(forTimeInterval: 2)
        shot("25-dimmed")
        http("POST", standins + "/dim/off")
        Thread.sleep(forTimeInterval: 1.5)
        shot("25-awake")
        XCTAssertTrue(app.buttons["Blue"].exists && app.buttons["Blue"].isHittable, "the item closed when the screen dimmed")
        pick(["S"])
        scrollTo(app.buttons["Send"])
        app.buttons["Send"].tap()
        XCTAssertEqual(hook()["values"] as? NSDictionary, ["q0": "Blue", "q1": "S"], "what was picked before it dimmed was lost")
    }

    /// Closed while a question waits, a message meanwhile: opened again, the
    /// question is picked up first, the message only goes into the chat.
    func test26MessageWhileResuming() {
        ask("ask me later")
        until(5, "asked") { (state()["asked"] as? [Any])?.count == 1 }
        app.terminate()
        let n = Int.random(in: 1000...9999)
        http("POST", "http://localhost:8650/v1/connector/notify", ["text": "While you were away, number \(n) happened, and it takes quite some time to tell you all of it."], token: env["BITTY_CONNECTOR"]!)
        launch()
        until(15, "the approval of the question left") { app.buttons["Deny"].exists }
        XCTAssertFalse(said().contains { $0.contains("\(n)") }, "the message was said over the run")
        scrollTo(app.buttons["Deny"])
        app.buttons["Deny"].tap()
        go(.chat)
        until(10, "its answer") { text("Bitty: You said deny.").exists }
        XCTAssertTrue(text("number \(n) happened").exists)
    }
}
