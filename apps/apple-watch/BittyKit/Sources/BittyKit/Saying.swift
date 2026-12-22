import Foundation

/// The part of a reply Bitty says out loud: its first paragraph. The
/// assistant is asked (Hermes's `platform_hints.api_server`) to answer in a
/// sentence or two there and put details after a blank line, for the screen.
public func spokenPart(_ reply: String) -> String {
    said(firstParagraph(reply.trimmingLeadingWhitespace()))
}

/// Picks what to say out of a reply while it streams in, so Bitty starts
/// talking at its first full stop instead of when the assistant is done: each
/// message's first paragraph, a sentence or more at a time. A message ends at
/// the assistant's commentary before it uses a tool (`endMessage`), and the
/// run at its final answer (`finish`). The Android app's `Saying`, line for line.
public struct Saying: Sendable {
    private var message = ""
    /// how much of this message's first paragraph has been handed out, in characters
    private var handedOut = 0
    /// the first paragraph is all handed out
    private var over = false

    public init() {}

    /// Adds what arrived; gives the sentences it completed, if any.
    public mutating func add(_ delta: String) -> String? {
        message += delta
        if over { return nil }
        let text = message.trimmingLeadingWhitespace()
        if let end = blankLine(in: text) {
            over = true
            return take(text, until: end)
        }
        guard let sentence = lastSentenceEnd(in: text, from: handedOut) else { return nil }
        return take(text, until: sentence)
    }

    /// A message ended before a tool ran: the rest of its first paragraph.
    public mutating func endMessage() -> String? {
        let text = message.trimmingLeadingWhitespace()
        let rest = over ? nil : take(text, until: firstParagraph(text).count)
        reset()
        return rest
    }

    /// The run is done and `output` is its answer: what's left to say of it.
    /// What was said already isn't said again; if the stream told something
    /// else (or nothing), the answer's first paragraph is said whole.
    public mutating func finish(_ output: String) -> String? {
        let heard = String(message.trimmingLeadingWhitespace().prefix(handedOut))
        let answer = firstParagraph(output.trimmingLeadingWhitespace())
        let rest: String
        if !heard.isEmpty, answer.hasPrefix(heard) {
            rest = over ? "" : said(String(answer.dropFirst(heard.count)))
        } else {
            rest = said(answer)
        }
        reset()
        return rest.isEmpty ? nil : rest
    }

    private mutating func take(_ text: String, until: Int) -> String? {
        guard until > handedOut else { return nil }
        let part = said(String(text.dropFirst(handedOut).prefix(until - handedOut)))
        handedOut = until
        return part.isEmpty ? nil : part
    }

    private mutating func reset() {
        message = ""
        handedOut = 0
        over = false
    }
}

/// Where the first blank line starts, in characters; nil when there's none.
private func blankLine(in text: String) -> Int? {
    guard let found = text.range(of: #"\n\s*\n"#, options: .regularExpression) else { return nil }
    return text.distance(from: text.startIndex, to: found.lowerBound)
}

/// Just past the last sentence's end at or after `from` characters: . ! ? or
/// the danda, then a space.
private func lastSentenceEnd(in text: String, from: Int) -> Int? {
    let characters = Array(text)
    var found: Int?
    var index = max(from, 0)
    while index + 1 < characters.count {
        if ".!?।".contains(characters[index]), characters[index + 1].isWhitespace { found = index + 1 }
        index += 1
    }
    return found
}

private func firstParagraph(_ text: String) -> String {
    guard let end = blankLine(in: text) else { return text }
    return String(text.prefix(end))
}

/// As it's said: without markdown that slipped through, on one line.
private func said(_ text: String) -> String {
    text.replacingOccurrences(of: #"[*_`#>]+"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

extension String {
    func trimmingLeadingWhitespace() -> String {
        String(drop(while: { $0.isWhitespace }))
    }
}
