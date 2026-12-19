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
        await bitty.pushed(userInfo)
        return .newData
    }

    /// A push while she's on screen: watchOS shows nothing unless this says
    /// so, and she says it herself instead, as if she'd been told in person.
    @MainActor
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let content = notification.request.content
        await bitty.pushed(content.userInfo)
        if content.categoryIdentifier == "message" { bitty.announce(title: content.title, text: content.body) }
        return []
    }

    /// A notification tapped: its message is in the chat already; an item
    /// opens the Agents page.
    @MainActor
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        await bitty.pushed(info)
        if info["chamber"] != nil { bitty.opening = "agents" }
    }
}
