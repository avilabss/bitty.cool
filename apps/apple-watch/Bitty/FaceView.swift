import BittyKit
import CoreGraphics
import ImageIO
import SwiftUI

/// The face `packages/face` exported for a tall screen (Apple Watch's are
/// about 1.22 times as tall as wide), from the Android app's assets, which
/// the project takes as they are: never drawn here, never a copy to go stale.
@MainActor
final class Face {
    static let shared = Face()
    static let folder = "face-tall"

    let manifest: FaceManifest?
    private var sheets: [String: CGImage] = [:]

    private init() {
        manifest = Bundle.main.url(forResource: "face", withExtension: "json", subdirectory: Self.folder)
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? FaceManifest.parse($0) }
    }

    /// A sheet, decoded once and kept: the watch has room for the few a
    /// session shows.
    func sheet(_ name: String) -> CGImage? {
        if let kept = sheets[name] { return kept }
        guard let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: Self.folder),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        sheets[name] = image
        return image
    }

    /// Frame `frame` of `mood`, a tile of its sheet.
    func frame(_ mood: Mood, _ frame: Int) -> CGImage? {
        guard let manifest, let loop = manifest.loop(mood), let sheet = sheet(loop.sheet) else { return nil }
        let corner = manifest.tile(frame)
        return sheet.cropping(to: CGRect(x: corner.x, y: corner.y, width: manifest.size, height: manifest.rows))
    }

    /// Her clock at `hour`:`minute`, still, for the dimmed screen: only its
    /// pale pixels (eyes, digits, brows) lit, at 70%, as the Android app's ambient clock.
    func clock(hour: Int, minute: Int) -> CGImage? {
        guard let manifest, let clock = manifest.clock, let sheet = sheet(clock.sheet),
              let pixels = Self.rgba(sheet),
              var still = FaceClock.still(manifest, sheet: pixels, sheetWidth: sheet.width, hour: hour, minute: minute)
        else { return nil }
        for index in stride(from: 0, to: still.count, by: 4) {
            // over the glass's brightest corner (109), under nearly all of
            // the brows' softest pixels (112)
            let pale = min(still[index], still[index + 1], still[index + 2]) >= 110
            for channel in 0..<3 { still[index + channel] = pale ? UInt8(Int(still[index + channel]) * 70 / 100) : 0 }
        }
        return Self.image(still, width: manifest.size, height: manifest.rows)
    }

    static func rgba(_ image: CGImage) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return drawn ? pixels : nil
    }

    static func image(_ pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }
}

/// Plays a mood's loop, then `then`'s if given, as the site plays the panel:
/// each cell an LED, a rounded square with a 14% dark gap, at the largest
/// whole size that fits, centred. A new mood starts from the top of its loop,
/// on the face every mood shares.
struct FaceView: View {
    var mood: Mood
    var then: Mood?

    @State private var start = Date.now

    var body: some View {
        let face = Face.shared
        if let manifest = face.manifest {
            TimelineView(.periodic(from: start, by: Double(manifest.frameMs) / 1000)) { timeline in
                let elapsed = Int(timeline.date.timeIntervalSince(start) * 1000)
                // the loop played once, then the mood she rests in
                let playing = then != nil && elapsed >= manifest.loopMs(mood) ? then! : mood
                let since = playing == mood ? elapsed : elapsed - manifest.loopMs(mood)
                Leds(image: face.frame(playing, manifest.frame(playing, ms: since)), columns: manifest.size, rows: manifest.rows)
            }
            .onChange(of: mood) { start = .now }
        }
    }
}

/// Her clock, still, on the dimmed screen; nudged each minute so no LED
/// stays lit for long.
struct AmbientClock: View {
    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let face = Face.shared
            let now = Calendar.current.dateComponents([.hour, .minute], from: timeline.date)
            let minute = (now.hour ?? 0) * 60 + (now.minute ?? 0)
            if let manifest = face.manifest {
                Leds(image: face.clock(hour: now.hour ?? 0, minute: now.minute ?? 0), columns: manifest.size, rows: manifest.rows)
                    // nine places in turn, one a minute, 2 points apart, as the
                    // Android app's ambient clock moves (its 4 pixels)
                    .offset(x: CGFloat(minute % 3 - 1) * 2, y: CGFloat(minute / 3 % 3 - 1) * 2)
            }
        }
    }
}

/// `columns` × `rows` pixels of `image`, each an LED, a whole number of the
/// screen's own pixels (not points: at two pixels a point that would leave a
/// black border on most watches).
struct Leds: View {
    @Environment(\.displayScale) private var scale
    var image: CGImage?
    var columns: Int
    var rows: Int

    var body: some View {
        GeometryReader { space in
            let led = max(1, floor(min(space.size.width / CGFloat(columns), space.size.height / CGFloat(rows)) * scale)) / scale
            let size = CGSize(width: led * CGFloat(columns), height: led * CGFloat(rows))
            ZStack {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: size.width, height: size.height)
                }
                Gaps(columns: columns, rows: rows, led: led)
                    .equatable()
                    .frame(width: size.width, height: size.height)
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .background(.black)
        .ignoresSafeArea()
    }
}

/// Black everywhere but a rounded square for each LED: the site's 14% gap.
/// Drawn once for a size; the frames change under it.
private struct Gaps: View, Equatable {
    var columns: Int
    var rows: Int
    var led: CGFloat

    var body: some View {
        Canvas { context, size in
            var holes = Path()
            let gap = led * 0.14
            for y in 0..<rows {
                for x in 0..<columns {
                    let cell = CGRect(x: CGFloat(x) * led, y: CGFloat(y) * led, width: led, height: led).insetBy(dx: gap / 2, dy: gap / 2)
                    holes.addRoundedRect(in: cell, cornerSize: CGSize(width: gap, height: gap))
                }
            }
            var all = Path(CGRect(origin: .zero, size: size))
            all.addPath(holes)
            context.fill(all, with: .color(.black), style: FillStyle(eoFill: true))
        }
    }
}
