import Foundation

/// A language Bitty speaks besides English, one every part can do: the
/// worker hears and says it, and so does the watch. The codes are Whisper's,
/// matching the server's SECOND_LANGUAGES and the Android app's `Languages`.
public struct Language: Equatable, Sendable {
    public var code: String
    public var name: String
    /// the worker's voice for it unless one was picked
    public var workerVoice: String
    /// how the assistant is to write it
    public var written: String
    /// said to try a voice of it
    public var hello: String
}

public enum Languages {
    public static let second: [Language] = [
        Language(
            code: "hi", name: "Hindi", workerVoice: "hf_alpha",
            written: "Write the Hindi in Devanagari and English words in Latin letters.",
            hello: "नमस्ते, मैं Bitty हूँ। क्या मैं ऐसे बोलूँ?"
        ),
        Language(code: "es", name: "Spanish", workerVoice: "ef_dora", written: "", hello: "Hola, soy Bitty. ¿Hablo así?"),
        Language(code: "fr", name: "French", workerVoice: "ff_siwis", written: "", hello: "Bonjour, je suis Bitty. Je parle comme ça ?"),
        Language(code: "it", name: "Italian", workerVoice: "if_sara", written: "", hello: "Ciao, sono Bitty. Parlo così?"),
        Language(code: "pt", name: "Portuguese", workerVoice: "pf_dora", written: "", hello: "Olá, eu sou a Bitty. Falo assim?"),
    ]

    public static func of(_ code: String?) -> Language? { second.first { $0.code == code } }

    /// What the assistant is told with each run when the user speaks a
    /// second language: to answer in the language of what they said.
    public static func instructions(second code: String?) -> String? {
        guard let language = of(code) else { return nil }
        return ("The user speaks English and \(language.name). Answer in the language of this message: English if "
            + "it's in English, \(language.name) if it's in \(language.name), and the two mixed the same way if they "
            + "mixed them. \(language.written)").trimmingCharacters(in: .whitespaces)
    }

    /// The language `text` was said or typed in, English or `second`, for the
    /// voice of the reply: Hindi when the ears heard Hindi or any of it is in
    /// Devanagari; with another language, what the ears said; else what
    /// `detect` makes of the text; else English. `heardAs` is what the ears
    /// detected, never just the language they were asked to listen in.
    public static func of(text: String, heardAs: String?, second code: String?, detect: (String) -> String?) -> String {
        guard let language = of(code) else { return "en" }
        if language.code == "hi" {
            let devanagari = text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
            return heardAs == "hi" || devanagari ? "hi" : "en"
        }
        if let heardAs, heardAs == "en" || heardAs == language.code { return heardAs }
        return detect(text) == language.code ? language.code : "en"
    }
}
