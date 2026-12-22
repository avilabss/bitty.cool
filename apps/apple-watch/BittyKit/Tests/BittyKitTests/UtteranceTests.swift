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

    @Test func takesASecondBeforeItAndThePauseAfter() {
        let (utterance, seconds) = heard(noise(2, 40), noise(2, 2000), noise(3, 40))
        #expect(utterance.done)
        // 1 s before, 2 s of it, 0.8 s after
        #expect(abs((seconds ?? 0) - 3.8) < 0.05)
    }

    @Test func hearsSomeoneWhoTalksAtOnce() {
        let (utterance, seconds) = heard(noise(2, 2000), noise(3, 40))
        #expect(utterance.done)
        #expect(abs((seconds ?? 0) - 2.8) < 0.05)
    }

    @Test func hearsSpeechOverALoudRoom() {
        // the microphone comes up from silence first
        let (_, seconds) = heard(noise(0.2, 0), noise(2, 600), noise(2, 4000), noise(3, 600))
        #expect(abs((seconds ?? 0) - 3.8) < 0.05)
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
        #expect(abs((seconds ?? 0) - 4.3) < 0.05)
    }

    @Test func endsAtTheLongestTheWorkerTakes() {
        let (utterance, seconds) = heard(noise(1, 40), noise(40, 2000))
        #expect(utterance.done)
        #expect(seconds == 30)
    }
}
