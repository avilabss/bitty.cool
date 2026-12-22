import AppIntents

/// "Talk to Bitty": opens her listening. Offered to Siri, Shortcuts and, on
/// an Apple Watch Ultra, the Action button (Settings → Action Button →
/// Shortcut), since watchOS has no assistant role for a button to give her.
struct TalkToBitty: AppIntent {
    static let title: LocalizedStringResource = "Talk to Bitty"
    static let description = IntentDescription("Opens Bitty, listening.")
    static let openAppWhenRun = true

    /// given by the app's delegate (`WKApplication`'s own `delegate` is
    /// SwiftUI's, not that one)
    @Dependency private var bitty: Bitty

    @MainActor
    func perform() async throws -> some IntentResult {
        bitty.listen()
        return .result()
    }
}

struct BittyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TalkToBitty(),
            phrases: ["Talk to \(.applicationName)", "Ask \(.applicationName)"],
            shortTitle: "Talk to Bitty",
            systemImageName: "mic.fill"
        )
    }
}
