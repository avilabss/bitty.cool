import AppIntents
import WatchKit

/// "Talk to Bitty": opens her listening. Offered to Siri, Shortcuts and, on
/// an Apple Watch Ultra, the Action button (Settings → Action Button →
/// Shortcut), since watchOS has no assistant role for a button to give her.
struct TalkToBitty: AppIntent {
    static let title: LocalizedStringResource = "Talk to Bitty"
    static let description = IntentDescription("Opens Bitty, listening.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        (WKApplication.shared().delegate as? AppDelegate)?.bitty.listen()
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
