import AVFoundation
import BittyKit
import Foundation

/// The watch's microphone, for the worker's ears: what's said, from its
/// start to a pause (`Utterance`).
@MainActor
final class Ears {
    /// The microphone isn't allowed, gave nothing, or was taken away before
    /// it was all said: the watch's own dictation has to take the question.
    struct Unavailable: Error {}

    private let engine = AVAudioEngine()
    private var capture: Capture?

    /// What was said, or nil when nothing was (within `waitForSpeech`
    /// seconds) or the listening was cancelled (stopped, paused): then
    /// nothing is recorded, or what was is dropped.
    func listen(waitForSpeech: TimeInterval) async throws -> Data? {
        guard await AVAudioApplication.requestRecordPermission() else { throw Unavailable() }
        guard !Task.isCancelled else { return nil }
        do {
            try await Audio.activate(listening: true)
            guard !Task.isCancelled else { return nil }
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Utterance.rate), channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: format, to: target)
            else { throw Unavailable() }
            let capture = Capture(waitForSpeech: waitForSpeech)
            self.capture = capture
            // 1,600 frames asked for, 0.1 s at 16 kHz: a hint, the engine picks its own size
            input.installTap(onBus: 0, bufferSize: 1600, format: format, block: Self.tap(capture, converter, target))
            engine.prepare()
            try engine.start()
            // a call or another app can take the microphone, and then no
            // buffer comes to end this
            let watching = Task {
                var before = -1
                while !Task.isCancelled, capture.received != before {
                    before = capture.received
                    // buffers come every 0.1 s or so; the first can take a
                    // second or two with headphones
                    try? await Task.sleep(for: .seconds(3))
                }
                if !Task.isCancelled { capture.end() }
            }
            let heard = await capture.heard()
            watching.cancel()
            stop()
            guard !Task.isCancelled else { return nil }
            if capture.isCutOff { throw Unavailable() }
            return heard
        } catch {
            stop()
            throw Unavailable()
        }
    }

    /// The tap's block, made outside the main actor: it's called on the
    /// audio thread, which Swift 6 would otherwise stop as the wrong actor.
    nonisolated private static func tap(
        _ capture: Capture, _ converter: AVAudioConverter, _ target: AVAudioFormat
    ) -> AVAudioNodeTapBlock {
        return { buffer, _ in capture.take(buffer, converter: converter, target: target) }
    }

    func stop() {
        capture?.end()
        capture = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// One capture, fed on the audio thread.
private final class Capture: @unchecked Sendable {
    private let lock = NSLock()
    private var utterance: Utterance
    private var buffers = 0
    private var done = false
    private var waiter: CheckedContinuation<Data?, Never>?

    init(waitForSpeech: TimeInterval) {
        utterance = Utterance(waitForSpeech: waitForSpeech)
    }

    var isCutOff: Bool { lock.withLock { utterance.isCutOff } }

    /// How many buffers the microphone has given.
    var received: Int { lock.withLock { buffers } }

    func heard() async -> Data? {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if done {
                    continuation.resume(returning: utterance.said)
                } else {
                    waiter = continuation
                }
            }
        }
    }

    /// Ended from outside (a tap, Pause, the microphone taken away): what was
    /// heard so far is dropped.
    func end() {
        lock.withLock {
            utterance.cutOff()
            finish()
        }
    }

    func take(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, target: AVAudioFormat) {
        let ratio = target.sampleRate / buffer.format.sampleRate
        // room for the resampler's rounding and the samples it held from the last buffer
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32) else { return }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard let channel = out.int16ChannelData?[0] else { return }
        let converted = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
        lock.withLock {
            guard !done else { return }
            buffers += 1
            utterance.hear(converted)
            if utterance.done { finish() }
        }
    }

    private func finish() {
        guard !done else { return }
        done = true
        waiter?.resume(returning: utterance.said)
        waiter = nil
    }
}

/// The audio session: with the microphone while she listens, without it
/// while she only speaks (she never does both at once). Made active off the
/// main actor: activating waits on the audio server, and on the main actor
/// that froze her face mid-answer.
enum Audio {
    @concurrent
    static func activate(listening: Bool) async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(listening ? .playAndRecord : .playback, mode: listening ? .default : .spokenAudio)
        try session.setActive(true)
    }
}
