import CoreFoundation
import Foundation

/// A JSON object read leniently, as the Android app reads the server's
/// answers: a field that's missing or of another type is simply absent, so a
/// newer server's additions never break an older watch.
struct JSONObject: @unchecked Sendable {
    let fields: [String: Any]

    init(_ fields: [String: Any]) {
        self.fields = fields
    }

    init(_ data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BittyError.unexpected("not a JSON object")
        }
        fields = object
    }

    func text(_ name: String) -> String? { fields[name] as? String }

    /// A true JSON boolean: JSONSerialization gives numbers and booleans
    /// alike as NSNumber, and a 1 isn't a yes.
    func flag(_ name: String) -> Bool { bool(name) ?? false }

    func bool(_ name: String) -> Bool? {
        guard let number = fields[name] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    func int(_ name: String) -> Int? {
        guard let number = fields[name] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.intValue
    }

    func double(_ name: String) -> Double? {
        guard let number = fields[name] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    func object(_ name: String) -> JSONObject? { (fields[name] as? [String: Any]).map(JSONObject.init) }

    func array(_ name: String) -> [Any]? { fields[name] as? [Any] }

    func objects(_ name: String) -> [JSONObject] { (array(name) ?? []).compactMap { ($0 as? [String: Any]).map(JSONObject.init) } }

    func texts(_ name: String) -> [String]? { array(name)?.compactMap { $0 as? String } }

    /// A field that may be a string or a number, as a string (an event's id).
    func textOrNumber(_ name: String) -> String? {
        if let text = text(name) { return text }
        if let number = int(name) { return String(number) }
        return nil
    }

    var keys: Set<String> { Set(fields.keys) }
}

/// A body for the server: a nil field is left out; NSNull() sends a null.
func jsonBody(_ fields: [String: Any?]) -> Data {
    let present = fields.compactMapValues { $0 }
    // a value that can't be encoded is a programming error, caught by the tests
    return (try? JSONSerialization.data(withJSONObject: present, options: [.sortedKeys])) ?? Data("{}".utf8)
}

public enum BittyError: Error, Equatable, Sendable, LocalizedError {
    /// The server answered with something this app doesn't read.
    case unexpected(String)
    /// The server said no: `status` and its reason.
    case refused(status: Int, reason: String)
    /// The server no longer knows this watch's key: it was unpaired in the console.
    case unpaired
    /// What was answered isn't waiting any more (answered elsewhere).
    case gone

    public var errorDescription: String? {
        switch self {
        case .unexpected(let what): "Bitty's server answered something unexpected: \(what)"
        case .refused(_, let reason): reason
        case .unpaired: "This watch isn't paired with Bitty's server any more."
        case .gone: "That isn't waiting any more."
        }
    }
}
