import AVFoundation
import Foundation

/// The watch's microphone, for the worker's ears: what's said, from its
/// start to a pause, as the worker takes it (16 kHz, 16-bit, mono PCM).
/// When someone talks is told by loudness against the room's own, measured
/// as listening starts: watchOS has no voice detector of its own to ask.
@MainActor
final class Ears {
    // nonisolated: the capture reads them on the audio thread
    nonisolated static let rate = 16_000.0
    /// the worker takes 30 s at most
    nonisolated static let longest = 30.0

    private let engine = AVAudioEngine()
    private var capture: Capture?

    /// What was said, or nil when nothing was (within `waitForSpeech`
    /// seconds), the microphone isn't allowed, or the listening was cancelled
    /// (stopped, paused): then nothing is recorded, or what was is dropped.
    func listen(waitForSpeech: TimeInterval) async -> Data? {
        guard await AVAudioApplication.requestRecordPermission(), !Task.isCancelled else { return nil }
        do {
            try await Audio.activate(listening: true)
            guard !Task.isCancelled else { return nil }
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.rate, channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: format, to: target)
            else { return nil }
            let capture = Capture(waitForSpeech: waitForSpeech)
            self.capture = capture
            // 1,600 frames asked for, 0.1 s at 16 kHz: a hint, the engine picks its own size
            input.installTap(onBus: 0, bufferSize: 1600, format: format, block: Self.tap(capture, converter, target))
            engine.prepare()
            try engine.start()
            let heard = await capture.heard()
            stop()
            return Task.isCancelled ? nil : heard
        } catch {
            stop()
            return nil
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

/// One capture, fed on the audio thread: the samples kept, and when speech
/// started and paused.
private final class Capture: @unchecked Sendable {
    // 20 ms frames, as the Android app's detector hears them
    static let frame = Int(Ears.rate) / 50
    /// the second before speech starts is kept: its first word's beginning
    static let preroll = 50
    /// speech once this many frames in a row are loud: 200 ms
    static let speechFrames = 10
    /// less loud speech than this in all, and nothing was said: 400 ms
    static let leastSpeechFrames = 20
    /// the pause that ends it: 800 ms
    static let pauseFrames = 40
    /// how much louder than the room speech is (3 times its RMS, about
    /// 10 dB: a voice near the wrist clears a quiet room's hum by more), and
    /// the quietest it may be (an RMS of 16-bit samples: about -46 dBFS),
    /// for a silent room. Chosen by ear, not measured on a watch: tune them
    /// against a real one.
    static let overRoom = 3.0
    static let quietest = 160.0

    private let lock = NSLock()
    private var samples: [Int16] = []
    private var pending: [Int16] = []
    private var room: Double?
    private var frames = 0
    private var loud = 0
    private var quiet = 0
    private var spoken = 0
    private var started = false
    private var done = false
    private var waiter: CheckedContinuation<Data?, Never>?
    private let waitFrames: Int

    init(waitForSpeech: TimeInterval) {
        waitFrames = Int(waitForSpeech * 50)
    }

    func heard() async -> Data? {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if done {
                    continuation.resume(returning: result())
                } else {
                    waiter = continuation
                }
            }
        }
    }

    /// Ended from outside (a tap, Pause): what was heard so far counts.
    func end() {
        lock.withLock { finish() }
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
            pending += converted
            while pending.count >= Self.frame {
                hear(Array(pending.prefix(Self.frame)))
                pending.removeFirst(Self.frame)
                if done { return }
            }
        }
    }

    /// One 20 ms frame: kept, and judged loud or quiet.
    private func hear(_ frame: [Int16]) {
        frames += 1
        samples += frame
        let rms = (frame.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(frame.count)).squareRoot()
        // the room, from the first 300 ms, before anyone's likely to talk
        if frames <= 15 {
            room = max(room ?? 0, rms)
            return
        }
        let isLoud = rms > max((room ?? 0) * Self.overRoom, Self.quietest)
        if !started {
            loud = isLoud ? loud + 1 : 0
            if loud >= Self.speechFrames {
                started = true
            } else if frames > waitFrames {
                return finish()
            }
            // only the second before speech is kept until it starts; trimmed
            // once it's grown to two, so the trim isn't paid on every frame
            if samples.count > Self.frame * Self.preroll * 2 { samples.removeFirst(samples.count - Self.frame * Self.preroll) }
            return
        }
        spoken += isLoud ? 1 : 0
        quiet = isLoud ? 0 : quiet + 1
        if quiet >= Self.pauseFrames || Double(samples.count) >= Ears.longest * Ears.rate {
            finish()
        }
    }

    private func finish() {
        guard !done else { return }
        done = true
        waiter?.resume(returning: result())
        waiter = nil
    }

    private func result() -> Data? {
        guard started, spoken + Self.speechFrames >= Self.leastSpeechFrames else { return nil }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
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
