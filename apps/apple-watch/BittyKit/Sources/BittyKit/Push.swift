import CryptoKit
import Foundation

/// The watch's keys for its pushes (RFC 8291's user agent keys): a P-256 key
/// pair and a 16-byte secret, made once and kept in the keychain the app and
/// its notification extension share. The server seals with the public ones.
public struct PushKeys: Sendable {
    public let privateKey: P256.KeyAgreement.PrivateKey
    public let auth: Data

    public init(privateKey: P256.KeyAgreement.PrivateKey = .init(), auth: Data? = nil) {
        self.privateKey = privateKey
        self.auth = auth ?? Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    }

    /// As kept: the private key's raw 32 bytes, then the secret.
    public init?(kept: Data) {
        guard kept.count == 48, let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: kept.prefix(32)) else {
            return nil
        }
        self.init(privateKey: key, auth: kept.suffix(16))
    }

    public var kept: Data { privateKey.rawRepresentation + auth }

    /// The public key, uncompressed (65 bytes), base64url.
    public var p256dh: String { base64URL(privateKey.publicKey.x963Representation) }
    public var authText: String { base64URL(auth) }

    /// A push sealed for this watch (RFC 8291, aes128gcm, one record),
    /// opened: what was said, without its padding. Nil when it isn't one
    /// sealed for these keys.
    public func open(_ sealed: Data) -> Data? {
        let bytes = [UInt8](sealed)
        // salt (16), record size (4), the sender's key's length (1) and the key
        guard bytes.count > 21 else { return nil }
        let keyLength = Int(bytes[20])
        guard keyLength == 65, bytes.count > 21 + keyLength + 16 else { return nil }
        let salt = Data(bytes[0..<16])
        let sender = Data(bytes[21..<(21 + keyLength)])
        let box = Data(bytes[(21 + keyLength)...])
        do {
            let theirs = try P256.KeyAgreement.PublicKey(x963Representation: sender)
            let shared = try privateKey.sharedSecretFromKeyAgreement(with: theirs)
            let ours = privateKey.publicKey.x963Representation
            let ikm = shared.hkdfDerivedSymmetricKey(
                using: SHA256.self, salt: auth, sharedInfo: Data("WebPush: info\0".utf8) + ours + sender, outputByteCount: 32
            )
            let key = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: aes128gcm\0".utf8), outputByteCount: 16
            )
            let nonce = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: nonce\0".utf8), outputByteCount: 12
            )
            let sealedBox = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonce.withUnsafeBytes { Data($0) }),
                ciphertext: box.dropLast(16),
                tag: box.suffix(16)
            )
            var record = try AES.GCM.open(sealedBox, using: key)
            // a single record ends with its delimiter (2), then zeros as padding
            while record.last == 0 { record.removeLast() }
            guard record.last == 2 else { return nil }
            return record.dropLast()
        } catch {
            return nil
        }
    }
}

/// What a push from Bitty's server says, opened: UTF-8 JSON with a message
/// id, when it stops mattering and its kind. Kinds and fields this app
/// doesn't know are ignored, so a newer server can add them. The Android
/// app's `Pushed`.
public enum Pushed: Equatable, Sendable {
    /// A message for the user: into the chat, said or shown.
    case message(title: String, text: String)
    /// A new Agents item, to show now; the list is fetched after.
    case item(id: Int, ref: String, title: String, text: String)
    /// The Agents list changed (items went): fetched again.
    case listed
    /// The settings changed on the console: fetched again.
    case settings

    /// How many message ids are kept, so one delivered twice shows once: far
    /// more than a day of pushes, and a day is the longest one matters.
    public static let keptIds = 100
    /// the longest message id taken: the server's are 16 characters; this
    /// leaves room for a longer one (a UUID's 36), as the Android app does,
    /// while bounding what the kept ids hold
    static let maxId = 64

    /// A push opened, with its id; nil when it's malformed, past its time
    /// (`now`) or of a kind this app doesn't know.
    public static func parse(_ data: Data, now: Date) -> (id: String, pushed: Pushed)? {
        guard let body = try? JSONObject(data),
              let id = body.text("msg"), !id.isEmpty, id.count <= maxId,
              let until = body.int("exp"), Double(until) >= now.timeIntervalSince1970
        else { return nil }
        let pushed: Pushed
        switch body.text("kind") {
        case "message":
            guard let text = body.text("text"), !text.isEmpty else { return nil }
            let title = body.text("title").flatMap { $0.isEmpty ? nil : $0 } ?? "Bitty"
            pushed = .message(title: title, text: text)
        case "chamber":
            if !body.flag("cleared"), let item = body.int("id"), let ref = body.text("ref"), let title = body.text("title") {
                pushed = .item(id: item, ref: ref, title: title, text: body.text("text") ?? "")
            } else {
                pushed = .listed
            }
        case "settings":
            pushed = .settings
        default:
            return nil
        }
        return (id, pushed)
    }

    /// The ids kept with `id` added, newest last; nil when it was seen.
    public static func remember(_ kept: [String], id: String) -> [String]? {
        kept.contains(id) ? nil : Array((kept + [id]).suffix(keptIds))
    }

    /// The sealed push an APNs payload carries (`b`, base64url), if any.
    public static func sealed(in userInfo: [AnyHashable: Any]) -> Data? {
        (userInfo["b"] as? String).flatMap(unbase64URL)
    }

    /// `GET /v1/messages`: the messages kept for this watch, as pushed.
    public static func kept(_ data: Data, now: Date) throws -> [(id: String, pushed: Pushed)] {
        guard let listed = try JSONObject(data).array("messages") else { throw BittyError.unexpected("no messages") }
        return listed.compactMap { entry in
            guard let fields = entry as? [String: Any], let encoded = try? JSONSerialization.data(withJSONObject: fields) else {
                return nil
            }
            return parse(encoded, now: now)
        }
    }
}

/// Where APNs reaches this watch, and the public keys the server seals each
/// push for it with, as Web Push does for the Android app (RFC 8291), so
/// Apple never reads what's said. The private key stays on the watch.
public struct PushRegistration: Equatable, Sendable {
    /// APNs' two hosts: a development build's token works only with the
    /// sandbox, an App Store or TestFlight build's only with production.
    public enum Environment: String, Sendable {
        case sandbox, production
    }

    /// the device token, in hex as APNs takes it
    public var token: String
    public var environment: Environment
    /// the app's bundle id: what APNs pushes to, the user's own
    public var topic: String
    /// the watch's P-256 public key, uncompressed, base64url
    public var p256dh: String
    /// 16 random bytes, base64url
    public var auth: String

    public init(token: Data, environment: Environment, topic: String, keys: PushKeys) {
        self.token = token.map { String(format: "%02x", $0) }.joined()
        self.environment = environment
        self.topic = topic
        self.p256dh = keys.p256dh
        self.auth = keys.authText
    }
}
