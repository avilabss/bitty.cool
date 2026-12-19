import Foundation
import Testing
@testable import BittyKit

// The Android app's tests of the same contract, case for case where they apply.

@Suite struct SayingTests {
    @Test func onlyTheFirstParagraphIsSaid() {
        let reply = "It's 22 degrees and clear.\nNo rain today.\n\nHourly:\n18:00 21°\n21:00 19°"
        #expect(spokenPart(reply) == "It's 22 degrees and clear. No rain today.")
    }

    @Test func markdownThatSlipsThroughIsNotReadOut() {
        #expect(spokenPart("**Done**: the `backup` ran.") == "Done: the backup ran.")
    }

    @Test func aStreamedAnswerIsSaidASentenceAtATimeAndItsDetailsNever() {
        var saying = Saying()
        #expect(saying.add("It's 22 deg") == nil)
        #expect(saying.add("rees and clear.") == nil)
        #expect(saying.add(" No rain") == "It's 22 degrees and clear.")
        #expect(saying.add(" today.\n\nHourly: 18:00 21°.") == "No rain today.")
        #expect(saying.add(" More details. Even more.") == nil)
        #expect(saying.finish("It's 22 degrees and clear. No rain today.\n\nHourly: 18:00 21°. More details. Even more.") == nil)
    }

    @Test func whatTheStreamHadntFinishedIsSaidWhenTheRunEnds() {
        var saying = Saying()
        #expect(saying.add("Kal subah 6 baje. Alarm") == "Kal subah 6 baje.")
        #expect(saying.finish("Kal subah 6 baje. Alarm laga diya") == "Alarm laga diya")
    }

    @Test func otherScriptsFullStopsEndASentenceToo() {
        var saying = Saying()
        #expect(saying.add("हो गया। बाकी") == "हो गया।")
    }

    @Test func whatIsSaidBeforeAToolIsSaidWholeThenTheAnswer() {
        var saying = Saying()
        #expect(saying.add("Let me check the disk") == nil)
        #expect(saying.endMessage() == "Let me check the disk")
        #expect(saying.add("It's 40% full. ") == "It's 40% full.")
        #expect(saying.finish("It's 40% full.") == nil)
    }

    @Test func anAnswerTheStreamDidntTellIsSaidWhole() {
        var fresh = Saying()
        #expect(fresh.finish("It's 40% full.\n\n/dev/sda 40%") == "It's 40% full.")
        var saying = Saying()
        _ = saying.add("Checking. ")
        #expect(saying.finish("It's 40% full.") == "It's 40% full.")
    }
}

@Suite struct RunEventTests {
    @Test func anApprovalRequestSaysWhatTheAssistantWantsToDo() {
        let event = RunEvent.parse(#"{"event": "approval.request", "request_id": "r1", "description": "delete a file", "command": "rm x", "choices": ["once", "session", "always", "deny"], "timeout_s": 60.0}"#)
        guard case .approval(let approval)? = event else {
            Issue.record("not an approval: \(String(describing: event))")
            return
        }
        #expect(approval.requestId == "r1")
        #expect(approval.description == "delete a file")
        #expect(approval.command == "rm x")
        #expect(approval.timeoutSeconds == 60)
        // "always" is never offered from the watch
        #expect(approval.offered == ["once", "session", "deny"])
    }

    @Test func withSessionAuthorityTheApprovalCarriesItsPromptAndGeneration() {
        let event = RunEvent.parse(#"{"event": "approval.request", "prompt_id": "p7", "execution_generation": 3, "description": "d", "command": "c", "choices": ["once", "deny"]}"#)
        guard case .approval(let approval)? = event else {
            Issue.record("not an approval")
            return
        }
        #expect(approval.requestId == "p7")
        #expect(approval.generation == 3)
        #expect(approval.timeoutSeconds == nil)
    }

    @Test func aSettledApprovalClosesOnlyTheOneItNames() {
        let settled = RunEvent.parse(#"{"event": "approval.settled", "request_id": "old"}"#)!
        #expect(!settled.closes(shown: "new"))
        #expect(settled.closes(shown: "old"))
        #expect(RunEvent.parse(#"{"event": "approval.responded"}"#)!.closes(shown: "any"))
    }

    @Test func failedRunsCarryTheirErrorAndEventsTheWatchDoesntUseAreSkipped() {
        #expect(RunEvent.parse(#"{"event": "run.failed", "error": "boom"}"#) == .failed("boom"))
        #expect(RunEvent.parse(#"{"event": "run.cancelled"}"#) == .failed("cancelled"))
        #expect(RunEvent.parse(#"{"event": "tool.started", "tool": "terminal"}"#) == nil)
        #expect(RunEvent.parse("not json") == nil)
        #expect(RunEvent.parse(#"{"event": "message.delta", "delta": "po"}"#) == .delta("po"))
        #expect(RunEvent.parse(#"{"event": "run.completed", "output": "pong"}"#) == .completed("pong"))
    }

    @Test func aStoredOutcomeSaysHowTheRunEnded() throws {
        #expect(try RunEvent.outcome(Data(#"{"status": "completed", "output": "done"}"#.utf8)) == .completed("done"))
        #expect(try RunEvent.outcome(Data(#"{"status": "interrupted"}"#.utf8)) == .failed("interrupted"))
        #expect(try RunEvent.outcome(Data(#"{"status": "running"}"#.utf8)) == nil)
    }

    @Test func aConversationGoesOnUntilHalfAnHourOfQuiet() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = Conversation.key(now: start, current: nil, lastAskedAt: nil)
        #expect(first.hasPrefix("bitty-watch-"))
        #expect(Conversation.key(now: start.addingTimeInterval(29 * 60), current: first, lastAskedAt: start) == first)
        #expect(Conversation.key(now: start.addingTimeInterval(31 * 60), current: first, lastAskedAt: start) != first)
    }
}

@Suite struct EventStreamTests {
    @Test func eventsEndAtABlankLineAndKeepTheirId() {
        var stream = EventStream()
        #expect(stream.line("id: 1") == nil)
        #expect(stream.line(#"data: {"a": 1}"#) == nil)
        #expect(stream.line("") == EventStream.Event(id: "1", data: #"{"a": 1}"#))
        #expect(stream.line(": keepalive") == nil)
        #expect(stream.line("") == nil)
        #expect(stream.line("data: two") == nil)
        #expect(stream.line("data: lines") == nil)
        // the id carries over, as the standard says
        #expect(stream.line("") == EventStream.Event(id: "1", data: "two\nlines"))
    }
}

@Suite struct PairingTests {
    @Test func anAddressIsHTTPSWhateverWasTypedAndNothingElseIsTaken() {
        #expect(Pairing.address("bitty.example.com")?.absoluteString == "https://bitty.example.com/")
        #expect(Pairing.address(" https://bitty.example.com/console/?x=1 ")?.absoluteString == "https://bitty.example.com/")
        #expect(Pairing.address("bitty.example.com:8443")?.absoluteString == "https://bitty.example.com:8443/")
        #expect(Pairing.address("http://bitty.example.com") == nil)
        #expect(Pairing.address("") == nil)
        // a debug build's test server on this Mac, and only there
        #expect(Pairing.address("http://localhost:8650", allowingTestServer: true)?.absoluteString == "http://localhost:8650/")
        #expect(Pairing.address("http://192.0.2.1:8650", allowingTestServer: true) == nil)
    }

    @Test func aKeyIsThirtyTwoRandomBytesAndOnlyItsDigestLeaves() {
        let key = Pairing.newKey()
        #expect(unbase64URL(key)?.count == 32)
        #expect(key != Pairing.newKey())
        #expect(Pairing.digest("a") == "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb")
    }

    @Test func helloSaysWhatsConnected() throws {
        let hello = try Hello.parse(Data(#"{"protocols": [1], "watch": "w1", "connected": {"hermes": true, "assistant": "openclaw", "openchamber": true, "worker": true}, "push": {"vapid": "x", "apns": true}}"#.utf8))
        #expect(hello.speaks)
        #expect(hello.watch == "w1")
        #expect(hello.connected.assistantName == "OpenClaw")
        #expect(hello.connected.agents)
        #expect(hello.connected.worker)
        #expect(!hello.connected.homeAssistant)
        #expect(hello.apns)
        let none = try Hello.parse(Data(#"{"protocols": [2], "connected": {}}"#.utf8))
        #expect(!none.speaks)
        #expect(!none.connected.hasAssistant)
        #expect(!none.apns)
    }
}

@Suite struct SettingsTests {
    let shared = Data(#"""
    {"watch": {"speak": false, "follow_ups": true, "voice": "en-us-x-sfg-network", "ambient": true,
     "hearing": "watch", "speaking": "worker", "worker_voice": "af_heart", "wake": true, "wake_words": ["Bitty"],
     "second_language": "hi", "voice_second": null, "worker_voice_second": null, "only_me": false,
     "pages": ["openchamber", "chat"], "paused": false}, "changed_at": "2026-12-19T05:20:09.774+00:00"}
    """#.utf8)

    @Test func theServersSettingsAreReadAndTheWatchsOwnWin() throws {
        let remote = try WatchSettings.parse(shared)
        #expect(!remote.settings.speak)
        #expect(remote.settings.followUps)
        #expect(remote.settings.hearing == WatchSettings.watch)
        #expect(remote.settings.workerVoice == "af_heart")
        #expect(remote.settings.secondLanguage == "hi")
        // OpenChamber's page is the Agents page now
        #expect(remote.settings.pages == ["agents", "chat"])
        #expect(remote.knows.contains("ambient"))
        let mine = remote.settings.with(["speak": .flag(true), "second_language": .text(nil)])
        #expect(mine.speak)
        #expect(mine.secondLanguage == nil)
    }

    @Test func onlyTheWatchsChangesAreSentAndOnlyThoseTheServerKnows() throws {
        let body = try JSONObject(WatchSettings.body(["speak": .flag(true), "pages": .list(["chat"]), "new": .flag(true)], knows: ["speak", "pages"]))
        let watch = try #require(body.object("watch"))
        #expect(watch.keys == ["speak", "pages"])
        #expect(watch.bool("speak") == true)
        #expect(WatchSettings.unsent(["speak": .flag(true), "paused": .flag(true)], after: ["speak": .flag(true), "paused": .flag(false)]) == ["paused": .flag(true)])
    }

    @Test func pagesKeepTheUsersOrder() {
        let order = ["agents", "chat"]
        #expect(Pages.shown(order, connected: Connected(agents: false)) == ["chat"])
        #expect(Pages.earlier(order, page: "chat") == ["chat", "agents"])
        #expect(Pages.turned(order, page: "agents", on: false) == ["chat"])
        #expect(Pages.rows(["chat"]).map(\.page) == ["chat", "agents"])
    }
}

@Suite struct ChamberTests {
    let listed = Data(#"""
    {"reachable": true, "items": [
      {"id": 3, "ref": "oc:abc", "kind": "question", "harness": "Claude Code", "computer": "Studio",
       "session": {"project": "bitty", "title": "Fix the build"}, "title": "Questions", "text": "",
       "fields": [{"key": "q0", "label": "Which branch?", "type": "choice",
                   "options": [{"value": "main", "label": "main"}, {"value": "dev", "label": "dev", "description": "newer"}]}],
       "actions": [{"id": "send", "label": "Send"}, {"id": "dismiss", "label": "Dismiss"}]},
      {"id": 4, "ref": "oc:def", "kind": "permission", "title": "Run a command", "text": "rm -rf build",
       "actions": [{"id": "once", "label": "Allow once"}, {"id": "reject", "label": "Reject"}, {"id": "laptop", "label": "On the computer"}]}
    ]}
    """#.utf8)

    @Test func itemsComeWithTheirSessionFieldsAndButtons() throws {
        let waiting = try Waiting.parse(listed)
        #expect(waiting.reachable == true)
        #expect(waiting.items.count == 2)
        let question = waiting.items[0]
        #expect(question.heading == "Which branch?")
        #expect(question.origin == "Claude Code on Studio")
        #expect(question.session == "Fix the build")
        #expect(question.fields[0].options[1].description == "newer")
        // a lone choice is answered with a tap; an approval never is
        #expect(question.oneTap)
        let permission = waiting.items[1]
        #expect(!permission.oneTap)
        #expect(permission.actions[1].refuses)
        #expect(permission.actions[2].neutral)
        #expect(permission.origin.isEmpty)
    }
}

@Suite struct CommandsTests {
    let listed = Data(#"""
    {"commands": [{"id": "wake-desktop", "phrases": ["wakethedesktop", "wakepc2"]},
                  {"id": "b1", "phrases": ["backup"], "description": "Back up", "said_as": ["backup"], "command": "restic backup"}],
     "disabled": [{"id": "b2", "description": "Another", "said_as": ["x"], "command": "true", "enabled": false}],
     "proposals": [{"id": "p1", "description": "Check disk", "said_as": ["check disk"], "command": "df -h"}],
     "home": ["turnon", "turnoff", "set"]}
    """#.utf8)

    @Test func aPhraseIsMatchedHoweverItWasHeard() throws {
        let known = try Known.parse(listed)
        #expect(known.match("Wake the desktop.") == "wake-desktop")
        #expect(known.match("Bitty, wake PC 2 please") == "wake-desktop")
        // anything more than the phrase goes to the assistant
        #expect(known.match("wake the desktop and check mail") == nil)
        #expect(known.approved.map(\.id) == ["b2", "b1"])
        #expect(known.proposals.first?.command == "df -h")
    }

    @Test func homeCommandsAreRecognizedByHowTheyStart() throws {
        let known = try Known.parse(listed)
        #expect(known.mightBeHome("Turn on the bedroom light"))
        #expect(!known.mightBeHome("what's the weather"))
        #expect(Known.forHome("Hey Bitty, turn off the light please.") == "turn off the light")
    }
}

@Suite struct LanguagesTests {
    @Test func sheAnswersInTheLanguageSpokenTo() {
        #expect(Languages.of(text: "मौसम कैसा है", heardAs: "en", second: "hi") { _ in nil } == "hi")
        #expect(Languages.of(text: "what's the weather", heardAs: "en", second: "hi") { _ in nil } == "en")
        #expect(Languages.of(text: "hola", heardAs: nil, second: "es") { _ in "es" } == "es")
        #expect(Languages.of(text: "hola", heardAs: "es", second: nil) { _ in "es" } == "en")
        #expect(Languages.instructions(second: "es")?.contains("Spanish") == true)
    }
}
