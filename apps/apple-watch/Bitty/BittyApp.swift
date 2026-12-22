import AppIntents
import SwiftUI
import UserNotifications
import WatchKit

@main
struct BittyApp: App {
    @WKApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(delegate.bitty)
                .preferredColorScheme(.dark)
        }
        .onChange(of: phase) {
            // on screen again: everything asked anew, a run picked up again
            if phase == .active { Task { await delegate.bitty.opened() } }
        }
    }
}

/// What watchOS tells the app outside its screens: APNs's token, and pushes.
@MainActor
final class AppDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    let bitty = Bitty()

    override init() {
        super.init()
        // for "Talk to Bitty", which can be what opens the app
        AppDependencyManager.shared.add(dependency: self.bitty)
    }

    func applicationDidFinishLaunching() {
        UNUserNotificationCenter.current().delegate = self
    }

    @MainActor
    func didRegisterForRemoteNotifications(withDeviceToken deviceToken: Data) {
        bitty.registered(token: deviceToken)
    }

    /// Asked again the next time she opens.
    func didFailToRegisterForRemoteNotificationsWithError(_ error: Error) {}

    /// A background push (a nudge): what it says changed is fetched again.
    @MainActor
    func didReceiveRemoteNotification(_ userInfo: [AnyHashable: Any]) async -> WKBackgroundFetchResult {
        await bitty.pushed(Arrived(userInfo))
        return .newData
    }

    // The two below are called off the main actor: what's needed of the
    // notification is read there, and only that is handed to Bitty.

    /// A push while she's on screen: watchOS shows nothing unless this says
    /// so, and she says it herself instead, as if she'd been told in person.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let content = notification.request.content
        let push = Arrived(content.userInfo)
        let said = content.categoryIdentifier == "message" ? (title: content.title, text: content.body) : nil
        await onScreen(push, said: said)
        return []
    }

    private func onScreen(_ push: Arrived, said: (title: String, text: String)?) async {
        await bitty.pushed(push)
        if let said { bitty.announce(title: said.title, text: said.text) }
    }

    /// A notification tapped: its message is in the chat already; an item
    /// opens the Agents page.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await tapped(Arrived(response.notification.request.content.userInfo))
    }

    private func tapped(_ push: Arrived) async {
        await bitty.pushed(push)
        if push.chamber { bitty.opening = "agents" }
    }
}
