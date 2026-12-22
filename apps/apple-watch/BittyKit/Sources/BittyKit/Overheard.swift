import Foundation

/// A follow-up is heard without the user tapping Bitty: they may be asking
/// her, or talking to someone else, or a TV may be. The assistant is told so
/// for that run, and answers with `quiet` alone unless it's clearly for her;
/// the watch then lets it pass without a word. The Android app's words, so
/// the assistant reads one rule whichever watch it is.
public enum Overheard {
    public static let quiet = "∅"

    public static let instructions =
        "The watch heard this right after your last answer, without the user tapping it or calling you: "
        + "they may be asking you a follow-up, or talking to someone else in the room (perhaps in another "
        + "language, and \"tell him…\" or \"ask her…\" said to a person), or it may be a TV or video nearby. "
        + "Answer only if it clearly continues your conversation or clearly speaks to you. "
        + "Otherwise, and whenever you're unsure, reply with exactly \(quiet) and nothing else, and do nothing: "
        + "a follow-up you miss costs the user a tap, but answering their conversation with someone else interrupts them."

    /// Whether a reply so far could still be the quiet answer alone.
    public static func mayBeQuiet(_ reply: String) -> Bool {
        quiet.hasPrefix(reply.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether a whole reply is the assistant letting it pass.
    public static func isQuiet(_ reply: String) -> Bool {
        reply.trimmingCharacters(in: .whitespacesAndNewlines) == quiet
    }
}

/// Whether what the user said thanks her or is fond of her: her answer then
/// ends in love, not just happy. English only, as the Android app's.
public enum Thanks {
    public static func said(_ words: String) -> Bool {
        words.range(
            of: #"\b(thanks|thank you|thank u|thx|cheers|love you|good job|well done|nice one|good girl|you're the best|you are the best|you rock|awesome)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }
}
