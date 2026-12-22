import SwiftUI

// The watch's colours: her palette (Palette.swift, written from
// packages/face), and the watch's own surfaces on its black screen, as the
// Android app's Colours.kt names them.
enum Colours {
    // text
    static let cream = Palette.violet100
    static let faint = Palette.violet100.opacity(0.6)
    static let violet = Palette.violet500

    // what the user said, and what's said to them or shown in a panel
    static let mine = Color(red: 0x3B / 255, green: 0x2A / 255, blue: 0x6B / 255)
    static let panel = Color(red: 0x1A / 255, green: 0x14 / 255, blue: 0x33 / 255)
}
