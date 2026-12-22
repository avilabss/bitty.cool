import AVFoundation
import BittyKit
import Foundation

/// Bitty's voice: the worker's (through her server) when it speaks for her,
/// else the watch's own. Sentences are said in turn as they come; one the
/// worker doesn't make in time is said by the watch's own voice instead.
@MainActor
final class Voice: NSObject {
    /// the worker's voice for a part: the server, home, and which voice
    typealias Worker = (server: Server, home: Home, voice: String?)

    private struct Part {
        var text: String
        var language: String
        var worker: Worker?
    }

    private let synthesizer = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Server.sayRate), channels: 1, interleaved: false)!
    private var parts: [Part] = []
    private var speaking: Task<Void, Never>?
    /// the part being said, and who waits for its end: the end of one stopped
    /// before it can come late, and isn't this one's
    private var spoken: (turn: Int, waiting: CheckedContinuation<Void, Never>)?
    private var turn = 0

    override init() {
        super.init()
        synthesizer.delegate = self
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func say(_ text: String, language: String, worker: Worker?) {
        parts.append(Part(text: text, language: language, worker: worker))
        guard speaking == nil else { return }
        speaking = Task {
            while !parts.isEmpty, !Task.isCancelled {
                await speak(parts.removeFirst())
            }
            // stopped: `speaking` may be a newer one's by now
            if !Task.isCancelled { speaking = nil }
        }
    }

    /// Whether there's anything still being said.
    var speaks: Bool { speaking != nil }

    /// Returns once everything given has been said.
    func finished() async {
        await speaking?.value
    }

    func stop() {
        parts.removeAll()
        speaking?.cancel()
        speaking = nil
        synthesizer.stopSpeaking(at: .immediate)
        player.stop()
        if let spoken { said(spoken.turn) }
    }

    private func speak(_ part: Part) async {
        try? await Audio.activate(listening: false)
        // stopped (paused, or the server forgotten) while waiting: nothing is said
        guard !Task.isCancelled else { return }
        if let worker = part.worker, let pcm = try? await worker.server.say(worker.home, text: part.text, voice: worker.voice) {
            guard !Task.isCancelled else { return }
            await play(pcm)
            return
        }
        // the worker's request cancelled, not failed: the watch's voice doesn't take over
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { continuation in
            let utterance = Numbered(string: part.text)
            utterance.turn = began(continuation)
            utterance.voice = Self.watchVoice(for: part.language)
            synthesizer.speak(utterance)
        }
    }

    /// The worker's speech: 16-bit mono PCM at its rate.
    private func play(_ pcm: Data) async {
        let count = pcm.count / 2
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            let out = buffer.floatChannelData![0]
            for index in 0..<count { out[index] = Float(Int16(littleEndian: samples[index])) / 32768 }
        }
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack, completionHandler: Self.played(self, began(continuation)))
            player.play()
        }
    }

    /// The player's completion, made outside the main actor: it's called on
    /// the audio thread.
    nonisolated private static func played(_ voice: Voice, _ turn: Int) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { _ in Task { @MainActor in voice.said(turn) } }
    }

    private func began(_ waiting: CheckedContinuation<Void, Never>) -> Int {
        turn += 1
        spoken = (turn, waiting)
        return turn
    }

    private func said(_ which: Int?) {
        guard let spoken, spoken.turn == which else { return }
        self.spoken = nil
        spoken.waiting.resume()
    }

    /// The watch's voice picked for `language` (Settings), else the system's
    /// for it.
    static func watchVoice(for language: String) -> AVSpeechSynthesisVoice? {
        if let picked = UserDefaults.standard.string(forKey: "watchVoice.\(language)"),
           let voice = AVSpeechSynthesisVoice(identifier: picked) {
            return voice
        }
        return AVSpeechSynthesisVoice(language: language == "en" ? AVSpeechSynthesisVoice.currentLanguageCode() : language)
    }

    /// The watch's voices that speak `language`.
    static func voices(for language: String) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
    }
}

/// What the watch's own voice says, by its turn.
private final class Numbered: AVSpeechUtterance, @unchecked Sendable {
    // set once, before it's spoken
    var turn = 0
}

// the synthesizer may tell from any thread: each hops to the main actor
extension Voice: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let turn = (utterance as? Numbered)?.turn
        Task { @MainActor in said(turn) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let turn = (utterance as? Numbered)?.turn
        Task { @MainActor in said(turn) }
    }
}
