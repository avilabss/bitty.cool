import CryptoKit
import Foundation

/// Pairing with a Bitty server: the watch makes its own key and sends only
/// its SHA-256, with the watch's name. The server answers with a code to
/// show, which the user types in Bitty's console; meanwhile the watch asks,
/// with its key, whether it's paired yet.
public enum Pairing {
    public enum Asked: Equatable, Sendable {
        case code(String)
        case paired
    }

    public enum Status: Equatable, Sendable {
        case paired, waiting, gone
    }

    /// A new key: 32 random bytes, URL-safe base64 without padding, as the
    /// Android app makes them (the server only ever sees its digest).
    public static func newKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        var generator = SystemRandomNumberGenerator()
        for index in bytes.indices { bytes[index] = generator.next() }
        return base64URL(Data(bytes))
    }

    /// The key's SHA-256 in lowercase hex: what the server keeps.
    public static func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The server's address as the user typed it: https:// is assumed, and
    /// only HTTPS is taken (the key must never cross a network in the clear).
    /// `allowingTestServer` lets a debug build reach plain HTTP on this Mac's
    /// own simulator host, `localhost`, and nothing else.
    public static func address(_ typed: String, allowingTestServer: Bool = false) -> URL? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .trimmingTrailing("/")
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard var parts = URLComponents(string: withScheme), let host = parts.host, !host.isEmpty else { return nil }
        let testServer = allowingTestServer && parts.scheme == "http" && (host == "localhost" || host == "127.0.0.1")
        guard parts.scheme == "https" || testServer else { return nil }
        parts.path = "/"
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.url
    }
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .trimmingTrailing("=")
}

func unbase64URL(_ text: String) -> Data? {
    var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    plain += String(repeating: "=", count: (4 - plain.count % 4) % 4)
    return Data(base64Encoded: plain)
}

extension String {
    func trimmingTrailing(_ character: Character) -> String {
        var text = self
        while text.last == character { text.removeLast() }
        return text
    }
}
