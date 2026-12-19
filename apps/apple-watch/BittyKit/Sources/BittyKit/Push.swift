import Foundation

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
    /// the watch's P-256 public key, uncompressed, base64url
    public var p256dh: String
    /// 16 random bytes, base64url
    public var auth: String

    public init(token: Data, environment: Environment, p256dh: String, auth: String) {
        self.token = token.map { String(format: "%02x", $0) }.joined()
        self.environment = environment
        self.p256dh = p256dh
        self.auth = auth
    }
}
