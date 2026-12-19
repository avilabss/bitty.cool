import BittyKit
import Foundation
import Security

/// What the app and its notification extension share, named in each
/// target's Info.plist from the build settings (Config/Bitty.xcconfig): the
/// keychain access group the server's key and the push keys are kept in, and
/// the App Group whose container holds the chat.
enum Shared {
    static var keychainGroup: String { Bundle.main.object(forInfoDictionaryKey: "BittyKeychainGroup") as? String ?? "" }
    static var appGroup: String { Bundle.main.object(forInfoDictionaryKey: "BittyAppGroup") as? String ?? "" }
}

/// The keychain, this device only: never synced to another device or kept in
/// a backup, readable after the watch's first unlock (the extension opens
/// pushes while it's on a wrist, locked or not).
enum Keychain {
    static let service = "cool.bitty"

    static func read(_ account: String) -> Data? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }

    @discardableResult
    static func write(_ account: String, _ data: Data) -> Bool {
        let query = base(account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess { return true }
        return SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String) {
        SecItemDelete(base(account) as CFDictionary)
    }

    /// The group is given in every query: the app and its extension find
    /// the same items only through it.
    private static func base(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: Shared.keychainGroup,
            kSecAttrSynchronizable as String: false,
        ]
    }
}

/// The Bitty server this watch is paired with and its key; the key never
/// leaves the keychain but for that server.
enum Credentials {
    private static let account = "home"

    static func load() -> Home? {
        guard let data = Keychain.read(account),
              let kept = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let url = kept["url"].flatMap(URL.init(string:)), let key = kept["key"]
        else { return nil }
        return Home(url: url, key: key)
    }

    static func save(_ home: Home) {
        let data = try? JSONSerialization.data(withJSONObject: ["url": home.url.absoluteString, "key": home.key])
        Keychain.write(account, data ?? Data())
    }

    static func clear() {
        Keychain.delete(account)
    }
}

/// The watch's push keys, made once and kept until the server is forgotten.
enum PushKeyStore {
    private static let account = "push"

    static func load() -> PushKeys? { Keychain.read(account).flatMap(PushKeys.init(kept:)) }

    static func loadOrMake() -> PushKeys {
        if let kept = load() { return kept }
        let made = PushKeys()
        Keychain.write(account, made.kept)
        return made
    }

    static func clear() {
        Keychain.delete(account)
    }
}

/// A line of the chat: who said it, and what.
struct Line: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var mine: Bool
    var text: String
}

/// The chat (its last 100 lines) and the ids of the pushes seen, in the App
/// Group's container: the notification extension adds a message it opened,
/// so it's in the chat whether or not Bitty was open.
enum Inbox {
    static let kept = 100
    private static let linesKey = "chat"
    private static let seenKey = "seen"

    private static var defaults: UserDefaults { UserDefaults(suiteName: Shared.appGroup) ?? .standard }

    static func lines() -> [Line] {
        guard let data = defaults.data(forKey: linesKey) else { return [] }
        return (try? JSONDecoder().decode([Line].self, from: data)) ?? []
    }

    static func save(_ lines: [Line]) {
        defaults.set(try? JSONEncoder().encode(Array(lines.suffix(kept))), forKey: linesKey)
    }

    /// Whether push `id` is new, noting it seen: one delivered twice, or
    /// both pushed and fetched, shows once.
    static func firstSight(_ id: String) -> Bool {
        let seen = defaults.stringArray(forKey: seenKey) ?? []
        guard let now = Pushed.remember(seen, id: id) else { return false }
        defaults.set(now, forKey: seenKey)
        return true
    }

    /// A message from Bitty, into the chat once.
    static func add(message id: String, title: String, text: String) -> Bool {
        guard firstSight(id) else { return false }
        save(lines() + [Line(mine: false, text: title == "Bitty" ? text : "\(title)\n\n\(text)")])
        return true
    }

    static func clear() {
        defaults.removeObject(forKey: linesKey)
    }
}
