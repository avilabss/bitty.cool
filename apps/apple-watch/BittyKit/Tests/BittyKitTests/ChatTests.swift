import Foundation
import Testing

@testable import BittyKit

@Suite struct ChatTests {
    func file(kept: Int = 100) -> ChatFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ChatFile(url: dir.appendingPathComponent("chat.json"), kept: kept)
    }

    @Test func aMessageShowsOnceHoweverOftenItArrives() {
        let chat = file()
        #expect(chat.add(message: "m1", title: "Bitty", text: "Hello."))
        #expect(!chat.add(message: "m1", title: "Bitty", text: "Hello."))
        #expect(chat.add(message: "m2", title: "Backups", text: "Done."))
        #expect(chat.lines().map(\.text) == ["Hello.", "Backups\n\nDone."])
        // cleared: a message fetched again stays gone
        chat.clear()
        #expect(!chat.add(message: "m1", title: "Bitty", text: "Hello."))
        #expect(chat.lines().isEmpty)
    }

    @Test func onlyTheNewestLinesAreKept() {
        let chat = file(kept: 3)
        for i in 1...5 { chat.append(Line(mine: true, text: "\(i)")) }
        #expect(chat.lines().map(\.text) == ["3", "4", "5"])
    }

    /// The app appending its answer while the extension adds messages (and
    /// the same message arrives fetched and pushed): every line is kept,
    /// each message once. Separate handles on the same file, as the two
    /// processes have.
    @Test func writersAtOnceLoseNothing() {
        let url = file().url
        DispatchQueue.concurrentPerform(iterations: 60) { i in
            let chat = ChatFile(url: url)
            if i.isMultiple(of: 2) {
                chat.append(Line(mine: true, text: "line \(i)"))
            } else {
                _ = chat.add(message: "m\(i % 10)", title: "Bitty", text: "message \(i % 10)")
            }
        }
        let texts = ChatFile(url: url).lines().map(\.text)
        #expect(texts.filter { $0.hasPrefix("line ") }.count == 30)
        #expect(texts.filter { $0.hasPrefix("message ") }.sorted() == ["message 1", "message 3", "message 5", "message 7", "message 9"])
    }
}
