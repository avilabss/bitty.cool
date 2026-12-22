import BittyKit
import ImageIO
import SwiftUI
import WidgetKit

/// Bitty's complication: her face (the round export's first idle frame, as
/// the Android tile and complication show it), each pixel an LED, opening
/// her. Still: a complication isn't for animation.
@main
struct BittyWidgets: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "bitty", provider: Still()) { _ in
            Complication()
                .containerBackground(.black, for: .widget)
                .widgetURL(URL(string: "bitty://face"))
        }
        .configurationDisplayName("Bitty")
        .description("Her face: a tap opens her.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct Still: TimelineProvider {
    struct Entry: TimelineEntry {
        var date = Date.now
    }

    func placeholder(in context: Context) -> Entry { Entry() }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry()], policy: .never))
    }
}

private struct Complication: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            Text("Bitty")
        case .accessoryRectangular:
            HStack {
                Picture().frame(width: 40, height: 40)
                Text("Bitty").font(.headline)
            }
        default:
            Picture().widgetAccentable()
        }
    }
}

/// The face's first idle frame, from the round export the Android app ships.
private struct Picture: View {
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { space in
            if let found = Self.frame {
                let (image, cells) = found
                // whole screen pixels, as her face in the app
                let led = max(1, floor(min(space.size.width, space.size.height) / CGFloat(cells) * scale)) / scale
                Canvas { context, _ in
                    guard let pixels = Self.rgba(image) else { return }
                    let gap = led * 0.14
                    for y in 0..<cells {
                        for x in 0..<cells {
                            let at = (y * cells + x) * 4
                            let colour = Color(red: Double(pixels[at]) / 255, green: Double(pixels[at + 1]) / 255, blue: Double(pixels[at + 2]) / 255)
                            let cell = CGRect(x: CGFloat(x) * led, y: CGFloat(y) * led, width: led, height: led).insetBy(dx: gap / 2, dy: gap / 2)
                            context.fill(Path(roundedRect: cell, cornerSize: CGSize(width: gap, height: gap)), with: .color(colour))
                        }
                    }
                }
                .frame(width: led * CGFloat(cells), height: led * CGFloat(cells))
                .clipShape(Circle())
                .frame(width: space.size.width, height: space.size.height)
            }
        }
    }

    // read once; an image never changes after it's made
    static let frame: (CGImage, Int)? = {
        guard let manifestURL = Bundle.main.url(forResource: "face", withExtension: "json", subdirectory: "face"),
              let manifest = (try? Data(contentsOf: manifestURL)).flatMap({ try? FaceManifest.parse($0) }),
              let loop = manifest.loop(.idle),
              let url = Bundle.main.url(forResource: loop.sheet, withExtension: nil, subdirectory: "face"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let tile = sheet.cropping(to: CGRect(x: 0, y: 0, width: manifest.size, height: manifest.size))
        else { return nil }
        return (tile, manifest.size)
    }()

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
}
