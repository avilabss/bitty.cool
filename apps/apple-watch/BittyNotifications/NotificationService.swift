import BittyKit
import Foundation
import UserNotifications

/// Opens a push from Bitty's server on the watch: APNs carries it sealed for
/// this watch alone (RFC 8291) behind a generic line, and here, with the
/// keys only this watch has, it becomes what was said. Nothing goes over the
/// network: a wrist on a poor link still reads it at once. A message goes
/// into the chat as well. One that can't be opened shows the generic line.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let content = request.content.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
        defer { contentHandler(content) }
        guard let sealed = Pushed.sealed(in: request.content.userInfo),
              let keys = PushKeyStore.load(),
              let plain = keys.open(sealed),
              let opened = Pushed.parse(plain, now: .now)
        else { return }
        let id = opened.id
        // the sealed copy goes: what the notification shows is all it keeps
        content.userInfo = ["msg": id]
        content.threadIdentifier = "bitty"
        switch opened.pushed {
        case .message(let title, let text):
            content.title = title
            content.body = text
            content.categoryIdentifier = "message"
            // not kept (the chat unwritable): not noted seen either, so
            // the app's catch-up adds it when Bitty opens
            _ = try? Inbox.add(message: id, title: title, text: text)
        case .item(let item, let ref, let title, let text):
            content.title = title
            content.body = text
            content.categoryIdentifier = "chamber"
            content.userInfo["chamber"] = ref
            content.userInfo["item"] = item
        case .listed, .settings:
            // the server sends these as background pushes, never alerts
            break
        }
    }

    /// The time's up before it was opened: the generic line shows.
    override func serviceExtensionTimeWillExpire() {}
}
