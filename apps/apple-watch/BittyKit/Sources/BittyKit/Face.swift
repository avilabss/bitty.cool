import Foundation

/// Bitty's moods, as `packages/face` exports them. The first five end a
/// reply; the rest show what Bitty is doing.
public enum Mood: String, CaseIterable, Sendable {
    case idle, happy, sleepy, surprised, love
    case listening, thinking, speaking, asking, offline
}

/// `face.json`: where each mood's frames are in its sheet and how long they
/// last, and the clock's parts. Tiles are `size` cells wide and `rows` tall:
/// the tall export's, which Apple Watch plays, are taller than wide.
public struct FaceManifest: Decodable, Equatable, Sendable {
    public struct Loop: Decodable, Equatable, Sendable {
        public var sheet: String
        public var frames: Int
    }

    public struct Clock: Decodable, Equatable, Sendable {
        public struct Night: Decodable, Equatable, Sendable {
            public var from: Int
            public var until: Int
            public var brightness: Double
        }

        public struct Face: Decodable, Equatable, Sendable {
            public var start: Int
        }

        public var sheet: String
        public var frames: Int
        public var eyesShut: Int
        public var digitsOpen: Int
        public var night: Night
        public var faces: [String: Face]
        public var digits: Int
        public var colon: Int
    }

    public var size: Int
    public var round: Bool = false
    public var height: Int?
    public var columns: Int
    public var frameMs: Int
    public var moods: [String: Loop]
    public var clock: Clock?

    enum CodingKeys: String, CodingKey {
        case size, round, height, columns, frameMs, moods, clock
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        size = try fields.decode(Int.self, forKey: .size)
        round = try fields.decodeIfPresent(Bool.self, forKey: .round) ?? false
        height = try fields.decodeIfPresent(Int.self, forKey: .height)
        columns = try fields.decode(Int.self, forKey: .columns)
        frameMs = try fields.decode(Int.self, forKey: .frameMs)
        moods = try fields.decode([String: Loop].self, forKey: .moods)
        clock = try fields.decodeIfPresent(Clock.self, forKey: .clock)
    }

    public static func parse(_ data: Data) throws -> FaceManifest {
        try JSONDecoder().decode(FaceManifest.self, from: data)
    }

    /// cells down a tile
    public var rows: Int { height ?? size }

    public func loop(_ mood: Mood) -> Loop? { moods[mood.rawValue] }

    /// How long one loop of a mood lasts, in milliseconds.
    public func loopMs(_ mood: Mood) -> Int { (loop(mood)?.frames ?? 1) * frameMs }

    /// The frame of a mood `ms` into its loop.
    public func frame(_ mood: Mood, ms: Int) -> Int { (ms / frameMs) % max(loop(mood)?.frames ?? 1, 1) }

    /// The top left corner of a frame's tile in its sheet, in cells.
    public func tile(_ frame: Int) -> (x: Int, y: Int) { ((frame % columns) * size, (frame / columns) * rows) }

    /// The largest whole number of screen points an LED can be on a screen
    /// `width` by `height`: whole LEDs keep the panel's look, and what's left
    /// stays black at the edges.
    public func led(width: Double, height: Double) -> Int {
        max(1, Int(min(width / Double(size), height / Double(rows))))
    }
}

/// Bitty telling the time, still: the clock's face holding the digits, added
/// up from the exported parts as the site's player and the Android app do
/// (packages/face's clock.py): the face for the hour, plus the light of each
/// digit in its place and of the colon, times the night's brightness.
public enum FaceClock {
    static let slots = 4

    /// 12-hour, as the panel shows it: 10:42, 12:05, 09:30.
    public static func digits(hour: Int, minute: Int) -> [Int] {
        let twelve = hour % 12 == 0 ? 12 : hour % 12
        return [twelve / 10, twelve % 10, minute / 10, minute % 10]
    }

    /// The still clock's pixels (RGBA, a tile's `size` by `rows`), from the
    /// clock sheet's pixels (RGBA, `sheetWidth` wide).
    public static func still(_ manifest: FaceManifest, sheet: [UInt8], sheetWidth: Int, hour: Int, minute: Int) -> [UInt8]? {
        guard let clock = manifest.clock else { return nil }
        let night = hour >= clock.night.from || hour < clock.night.until
        let name = night ? "sleepy" : (minute == 0 ? "surprised" : "idle")
        guard let face = clock.faces[name] else { return nil }
        let brightness = night ? clock.night.brightness : 1
        var out = [UInt8](repeating: 0, count: manifest.size * manifest.rows * 4)
        add(&out, manifest, sheet, sheetWidth, tile: face.start + clock.digitsOpen, brightness: 1)
        let step = clock.digitsOpen - clock.eyesShut
        for (slot, digit) in digits(hour: hour, minute: minute).enumerated() {
            add(&out, manifest, sheet, sheetWidth, tile: clock.digits + (step * slots + slot) * 10 + digit, brightness: brightness)
        }
        add(&out, manifest, sheet, sheetWidth, tile: clock.colon + step, brightness: brightness)
        return out
    }

    /// Adds a tile's light to `out`: light adds to the face behind it.
    private static func add(
        _ out: inout [UInt8], _ manifest: FaceManifest, _ sheet: [UInt8], _ sheetWidth: Int, tile: Int, brightness: Double
    ) {
        let corner = manifest.tile(tile)
        for y in 0..<manifest.rows {
            for x in 0..<manifest.size {
                let from = ((corner.y + y) * sheetWidth + corner.x + x) * 4
                let to = (y * manifest.size + x) * 4
                guard from + 3 < sheet.count else { continue }
                for channel in 0..<3 {
                    let light = (Double(sheet[from + channel]) * brightness).rounded()
                    out[to + channel] = UInt8(min(255, Double(out[to + channel]) + light))
                }
                out[to + 3] = 255
            }
        }
    }
}
