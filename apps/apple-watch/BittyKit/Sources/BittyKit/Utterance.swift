import Foundation

/// What someone says, picked out of what the microphone hears: from a second
/// before it starts to the pause after it. Speech is told by loudness against
/// the room's own. (Apple's SoundAnalysis can tell speech by its sound, but
/// over windows of half a second, and what it costs a watch isn't measured.)
///
/// The room is the quietest moment so far, and what's kept is judged again
/// as it gets quieter: someone who talks the moment she listens is heard once
/// they pause.
public struct Utterance {
    /// 16 kHz, 16-bit, mono: as the worker takes it
    public static let rate = 16_000
    /// the worker takes 30 s at most
    static let longest = 30 * rate
    /// 20 ms, as the Android app's detector hears them
    static let frame = rate / 50
    /// the second before speech is kept with it: its first word's beginning
    static let preroll = 50
    /// speech once this many frames in a row are loud: 200 ms
    static let speechFrames = 10
    /// less loud speech than this in all, and nothing was said: 400 ms
    static let leastSpeechFrames = 20
    /// the pause that ends it: 800 ms
    static let pauseFrames = 40
    /// the room isn't measured in the first 300 ms, while the microphone
    /// comes up from silence
    static let settling = 15
    /// how long a moment the room is measured over: 100 ms, about the gap
    /// between two words
    static let moment = 5
    /// how much louder than the room speech is (3 times its RMS, about
    /// 10 dB: a voice near the wrist clears a quiet room's hum by more), and
    /// the quietest it may be (an RMS of 16-bit samples: about -46 dBFS),
    /// for a silent room. Chosen by ear, not measured on a watch: tune them
    /// against a real one.
    static let overRoom = 3.0
    static let quietest = 160.0

    private let waitFrames: Int
    private var pending: [Int16] = []
    private var samples: [Int16] = []
    /// how loud each frame of `samples` is
    private var levels: [Double] = []
    private var room: Double?
    private var started = false
    private var spoken = 0
    private var quiet = 0

    /// Nothing more is taken: it ended, nothing was said in time, or it was
    /// cut off.
    public private(set) var done = false

    /// The microphone was taken away before it ended.
    public private(set) var isCutOff = false

    /// `waitForSpeech`: how many seconds to wait for it to start.
    public init(waitForSpeech: TimeInterval) {
        waitFrames = Int(waitForSpeech * 50)
    }

    /// What was said, whole; nil when nothing was, it isn't over yet, or it
    /// was cut off: half a command isn't the command.
    public var said: Data? {
        guard done, !isCutOff, started, spoken >= Self.leastSpeechFrames else { return nil }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// The microphone is gone: what was heard is dropped, unless it was over.
    public mutating func cutOff() {
        guard !done else { return }
        done = true
        isCutOff = true
        samples = []
    }

    public mutating func hear(_ heard: [Int16]) {
        pending += heard
        while !done, pending.count >= Self.frame {
            take(Array(pending.prefix(Self.frame)))
            pending.removeFirst(Self.frame)
        }
    }

    private mutating func take(_ frame: [Int16]) {
        samples += frame
        levels.append((frame.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(frame.count)).squareRoot())
        if started {
            count(levels[levels.count - 1])
            done = quiet >= Self.pauseFrames || samples.count >= Self.longest
            return
        }
        if levels.count >= Self.settling + Self.moment, let now = levels.suffix(Self.moment).max() {
            room = min(room ?? now, now)
        }
        if let start = speechStart {
            started = true
            for level in levels[start...] { count(level) }
            samples.removeFirst(max(0, start - Self.preroll) * Self.frame)
            done = quiet >= Self.pauseFrames
        } else {
            done = levels.count > waitFrames
        }
    }

    /// Louder than this is speech; fixed once it's started.
    private var bar: Double? { room.map { max($0 * Self.overRoom, Self.quietest) } }

    /// The first of the frames in a row that are speech, if there are any yet.
    private var speechStart: Int? {
        guard let bar else { return nil }
        var loud = 0
        for (index, level) in levels.enumerated() {
            loud = level > bar ? loud + 1 : 0
            if loud == Self.speechFrames { return index - loud + 1 }
        }
        return nil
    }

    private mutating func count(_ level: Double) {
        if level > bar ?? 0 {
            spoken += 1
            quiet = 0
        } else {
            quiet += 1
        }
    }
}
