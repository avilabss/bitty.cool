import AppIntents
import AVFoundation
import SwiftUI
import UserNotifications
import WatchKit
import XCTest
@testable import Bitty
@testable import BittyKit

/// Finds the running app's Bitty, as the Siri intent is given her.
struct Peek: AppIntent {
    static let title: LocalizedStringResource = "Peek"
    @Dependency private var bitty: Bitty
    nonisolated(unsafe) static var found: Bitty?
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> { Self.found = bitty; return .result(value: true) }
}

/// What no tap on the simulator reaches, run inside the app:
/// the notification extension's own code on pushes the real server sealed,
/// the Siri intent, the complication and the dimmed clock drawn, and the
/// microphone's speech detector on recorded speech.
@MainActor
final class Inside: XCTestCase {
    let env = ProcessInfo.processInfo.environment

    func sealed(_ kind: String, _ fields: [String: Any], keys: PushKeys) async throws -> [String: Any] {
        let registration = PushRegistration(token: Data(repeating: 1, count: 32), environment: .sandbox, topic: "x.y", keys: keys)
        var request = URLRequest(url: URL(string: "http://localhost:8655/seal")!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["kind": kind, "fields": fields, "p256dh": registration.p256dh, "auth": registration.auth, "now": Date.now.timeIntervalSince1970])
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    func opened(_ payload: [String: Any]) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        let alert = (payload["aps"] as! [String: Any])["alert"]
        content.body = (alert as? String) ?? ((alert as? [String: Any])?["body"] as? String ?? "")
        content.userInfo = payload
        let service = NotificationService()
        var given: UNNotificationContent?
        service.didReceive(UNNotificationRequest(identifier: "x", content: content, trigger: nil)) { given = $0 }
        return given!
    }

    func test1TheExtensionOpensAMessage() async throws {
        let keys = try XCTUnwrap(PushKeyStore.loadOrMake(), "the keychain took no keys")
        let words = "The backup finished \(Int.random(in: 0..<100_000)). नमस्ते ⚡"
        let payload = try await sealed("message", ["title": "Bitty", "text": words], keys: keys)
        XCTAssertFalse(String(describing: payload).contains("backup"))
        XCTAssertEqual((payload["aps"] as? [String: Any])?["mutable-content"] as? Int, 1)
        let shown = opened(payload)
        XCTAssertEqual(shown.body, words)
        XCTAssertEqual(shown.categoryIdentifier, "message")
        XCTAssertNil(shown.userInfo["b"])
        XCTAssertEqual(try ChatFile(url: Inbox.file.url).lines().last?.text, words)
        // delivered twice: once in the chat
        _ = opened(payload)
        XCTAssertEqual(try Inbox.lines().filter { $0.text == words }.count, 1)
    }

    func test2TheExtensionOpensAnAgentsItem() async throws {
        let keys = try XCTUnwrap(PushKeyStore.loadOrMake())
        let shown = opened(try await sealed("chamber", ["id": 7, "ref": "r-7", "title": "#7 Bash on Studio", "text": "rm -rf build"], keys: keys))
        XCTAssertEqual(shown.title, "#7 Bash on Studio")
        XCTAssertEqual(shown.body, "rm -rf build")
        XCTAssertEqual(shown.categoryIdentifier, "chamber")
        XCTAssertTrue(Arrived(shown.userInfo).chamber)
    }

    func test3APushForOtherKeysShowsTheFallback() async throws {
        _ = try XCTUnwrap(PushKeyStore.loadOrMake())
        let payload = try await sealed("message", ["title": "Bitty", "text": "not yours"], keys: PushKeys())
        let shown = opened(payload)
        XCTAssertEqual(shown.body, "Bitty has a message for you.")
    }

    func test4TalkToBittyReachesHer() async throws {
        // paused, she says so rather than open the microphone: seen from outside the intent
        _ = try await Peek()(donate: false)
        let app = try XCTUnwrap(Peek.found, "no Bitty")
        try XCTSkipIf(app.home == nil, "not paired yet")
        app.set("paused", .flag(true))
        _ = try await TalkToBitty()(donate: false)
        XCTAssertEqual(app.caption, "I'm paused.")
        app.set("paused", .flag(false))
    }

    func test5Drawn() throws {
        let out = URL(fileURLWithPath: env["BITTY_SHOTS"]!)
        func save(_ view: some View, _ name: String, _ width: CGFloat, _ height: CGFloat) throws {
            let renderer = ImageRenderer(content: view.frame(width: width, height: height).background(.black).environment(\.displayScale, 2))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage, name)
            try XCTUnwrap(image.pngData()).write(to: out.appendingPathComponent("unit-\(name).png"))
        }
        // a 46 mm screen in points, and about a large round complication: for looking at, not measured
        try save(AmbientClock(), "clock", 208, 248)
        for hour in [0, 9, 13, 23] {
            XCTAssertNotNil(Face.shared.clock(hour: hour, minute: 7))
        }
        for mood in Mood.allCases { XCTAssertNotNil(Face.shared.frame(mood, 0), "\(mood)") }
        try save(Picture(), "complication", 50, 50)
    }

    func capture(_ name: String, gain: Float = 1, noise: Float = 0.002, first: Int = 10) throws -> Double? {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: "\(env["BITTY_AUDIO"]!)/\(name)"))
        let from = file.processingFormat
        let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Utterance.rate), channels: 1, interleaved: true)!
        let converter = AVAudioConverter(from: from, to: target)!
        let capture = Capture(waitForSpeech: 7)
        func feed(_ part: AVAudioPCMBuffer) {
            for i in 0..<Int(part.frameLength) { part.floatChannelData![0][i] = part.floatChannelData![0][i] * gain + Float.random(in: -noise...noise) }
            capture.take(part, converter: converter, target: target)
        }
        func quiet(_ tenths: Int) {
            for _ in 0..<tenths {
                let part = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 4800)!
                part.frameLength = 4800
                for i in 0..<4800 { part.floatChannelData![0][i] = 0 }
                feed(part)
            }
        }
        quiet(first)
        while true {
            let part = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 4800)!
            guard (try? file.read(into: part, frameCount: 4800)) != nil, part.frameLength > 0 else { break }
            feed(part)
        }
        quiet(100)
        let done = expectation(description: "heard")
        nonisolated(unsafe) var seconds: Double?
        Task { seconds = await capture.heard().map { Double($0.count) / 32000 }; done.fulfill() } // 16 kHz, 2 bytes a sample
        wait(for: [done], timeout: 5)
        return seconds
    }

    /// A sentence is heard at every loudness and in every room a wrist meets,
    /// also begun at once; noise alone never is. Gains go from spoken into the
    /// watch (1) to an arm's length away (0.1), noise from a quiet room (0.002)
    /// to a loud one (0.03 and up). How much of it was taken is printed.
    func test6TheSpeechDetector() throws {
        var table: [String] = []
        for (gain, noise) in [(1.0, 0.0), (1.0, 0.002), (0.3, 0.002), (0.1, 0.002), (0.3, 0.01), (1.0, 0.03)] as [(Float, Float)] {
            let seconds = try capture("speech.caf", gain: gain, noise: noise)
            XCTAssertNotNil(seconds, "missed speech at gain \(gain) in noise \(noise)")
            table.append("gain \(gain) noise \(noise): \(seconds.map { String(format: "%.2f s", $0) } ?? "nothing")")
        }
        for first in [0, 2, 5] {
            let seconds = try capture("speech.caf", first: first)
            table.append("talks after \(first)00 ms: \(seconds.map { String(format: "%.2f s", $0) } ?? "nothing")")
            XCTAssertNotNil(seconds)
        }
        for noise in [0.0, 0.002, 0.01, 0.05] as [Float] {
            let seconds = try capture("quiet.wav", gain: 0, noise: noise)
            table.append("noise alone \(noise): \(seconds.map { String(format: "%.2f s", $0) } ?? "nothing")")
            XCTAssertNil(seconds, "took noise \(noise) for speech")
        }
        for line in table { print("DETECT", line) }
    }

    /// The real microphone path, whatever this Mac gives it: it ends.
    func test7TheMicrophoneEnds() async {
        let from = Date.now
        let result: String
        do { result = try await Ears().listen(waitForSpeech: 4).map { "\($0.count) bytes" } ?? "nothing said" } catch { result = "\(error)" }
        print("DETECT microphone: \(result) after \(Date.now.timeIntervalSince(from)) s")
        // 4 s for a first word; a noisy room can be taken for speech, which ends at 30 s
        XCTAssertLessThan(Date.now.timeIntervalSince(from), 40)
    }

    /// The watch's own voice: its end is told, and the end of one stopped isn't taken for the next one's.
    func test8TheWatchsVoice() async {
        let voice = Voice()
        voice.say("One short sentence.", language: "en", worker: nil)
        XCTAssertTrue(voice.speaks)
        var from = Date.now
        await voice.finished()
        let alone = Date.now.timeIntervalSince(from)
        XCTAssertFalse(voice.speaks)
        for _ in 0..<3 {
            voice.say("A long one that is going to be stopped well before it gets to its end, however quickly it is read.", language: "en", worker: nil)
            try? await Task.sleep(for: .seconds(1))
            voice.stop()
            XCTAssertFalse(voice.speaks)
            voice.say("One short sentence.", language: "en", worker: nil)
            from = .now
            await voice.finished()
            let after = Date.now.timeIntervalSince(from)
            print("DETECT voice alone \(alone) s, after a stopped one \(after) s")
            // cut off, it would take next to nothing; the same sentence never takes exactly as long twice
            XCTAssertGreaterThan(after, alone * 0.6, "the stopped one's end ended the next")
        }
    }

    /// A tap on a message she's saying silences it, and keeps a run still to be picked up.
    func test9ATapOnAMessageKeepsTheRun() async throws {
        _ = try await Peek()(donate: false)
        let bitty = try XCTUnwrap(Peek.found)
        UserDefaults.standard.set("run_kept", forKey: "run")
        defer { UserDefaults.standard.removeObject(forKey: "run") }
        bitty.announce(title: "Bitty", text: "A message long enough that the tap lands while she is still saying it.")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(bitty.voice.speaks)
        bitty.tap()
        XCTAssertFalse(bitty.voice.speaks)
        XCTAssertFalse(bitty.busy)
        XCTAssertEqual(bitty.caption, "")
        XCTAssertEqual(UserDefaults.standard.string(forKey: "run"), "run_kept")
    }
}
