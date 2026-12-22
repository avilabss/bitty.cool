import Foundation
import Testing
@testable import BittyKit

@Suite struct UtteranceTests {
    /// `seconds` of noise as loud as `level` (its RMS).
    func noise(_ seconds: Double, _ level: Double) -> [Int16] {
        var generator = SystemRandomNumberGenerator()
        // evenly spread between -a and a, its RMS is a / √3
        let a = level * 3.0.squareRoot()
        return (0..<Int(seconds * Double(Utterance.rate))).map { _ in Int16(Double.random(in: -a...a, using: &generator)) }
    }

    func heard(_ parts: [Int16]..., wait: TimeInterval = 7) -> (Utterance, seconds: Double?) {
        var utterance = Utterance(waitForSpeech: wait)
        // as the microphone gives it: a tenth of a second at a time
        let all = parts.flatMap { $0 }
        for start in stride(from: 0, to: all.count, by: 1600) { utterance.hear(Array(all[start..<min(start + 1600, all.count)])) }
        return (utterance, utterance.said.map { Double($0.count) / 2 / Double(Utterance.rate) })
    }

    /// Within the two 20 ms frames speech starts and ends somewhere in, and
    /// rounding.
    func near(_ seconds: Double?, _ expected: Double) -> Bool {
        abs((seconds ?? 0) - expected) < 0.05
    }

    @Test func takesASecondBeforeItAndThePauseAfter() {
        let (utterance, seconds) = heard(noise(2, 40), noise(2, 2000), noise(3, 40))
        #expect(utterance.done)
        // 1 s before, 2 s of it, 0.8 s after
        #expect(near(seconds, 3.8))
    }

    @Test func hearsSomeoneWhoTalksAtOnce() {
        let (utterance, seconds) = heard(noise(2, 2000), noise(3, 40))
        #expect(utterance.done)
        #expect(near(seconds, 2.8))
    }

    @Test func hearsSpeechOverALoudRoom() {
        // the microphone comes up from silence first
        let (_, seconds) = heard(noise(0.2, 0), noise(2, 600), noise(2, 4000), noise(3, 600))
        #expect(near(seconds, 3.8))
    }

    @Test(arguments: [0.0, 40, 600, 3000]) func aRoomAloneIsNothing(level: Double) {
        let (utterance, seconds) = heard(noise(0.2, 0), noise(8, level))
        #expect(utterance.done)
        #expect(seconds == nil)
    }

    @Test func aKnockIsNothing() {
        let (_, seconds) = heard(noise(2, 40), noise(0.1, 8000), noise(6, 40))
        #expect(seconds == nil)
    }

    @Test func aPauseBetweenWordsDoesntEndIt() {
        let (_, seconds) = heard(noise(1, 40), noise(1, 2000), noise(0.5, 40), noise(1, 2000), noise(2, 40))
        #expect(near(seconds, 4.3))
    }

    @Test func endsAtTheLongestTheWorkerTakes() {
        let (utterance, seconds) = heard(noise(1, 40), noise(40, 2000))
        #expect(utterance.done)
        #expect(seconds == 30)
    }

    /// A call takes the microphone: "turn off the lights except…" isn't sent.
    @Test func whatsCutOffIsDropped() {
        for parts in [noise(1, 40), noise(1, 40) + noise(2, 2000)] {
            var utterance = Utterance(waitForSpeech: 7)
            utterance.hear(parts)
            #expect(!utterance.done)
            utterance.cutOff()
            #expect(utterance.done)
            #expect(utterance.isCutOff)
            #expect(utterance.said == nil)
        }
    }

    @Test func whatWasOverIsntCutOff() {
        var (utterance, _) = heard(noise(1, 40), noise(2, 2000), noise(2, 40))
        utterance.cutOff()
        #expect(!utterance.isCutOff)
        #expect(utterance.said != nil)
    }
}
