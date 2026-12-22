import Foundation
import Testing

@testable import BittyKit

@Suite struct ChatTests {
    func file(kept: Int = 100) -> ChatFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ChatFile(url: dir.appendingPathComponent("chat.json"), kept: kept)
    }

    @Test func aMessageShowsOnceHoweverOftenItArrives() throws {
        let chat = file()
        #expect(try chat.add(message: "m1", title: "Bitty", text: "Hello."))
        #expect(try !chat.add(message: "m1", title: "Bitty", text: "Hello."))
        #expect(try chat.add(message: "m2", title: "Backups", text: "Done."))
        #expect(try chat.lines().map(\.text) == ["Hello.", "Backups\n\nDone."])
        // cleared: a message fetched again stays gone
        try chat.clear()
        #expect(try !chat.add(message: "m1", title: "Bitty", text: "Hello."))
        #expect(try chat.lines().isEmpty)
    }

    @Test func onlyTheNewestLinesAreKept() throws {
        let chat = file(kept: 3)
        for i in 1...5 { try chat.append(Line(mine: true, text: "\(i)")) }
        #expect(try chat.lines().map(\.text) == ["3", "4", "5"])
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
                try! chat.append(Line(mine: true, text: "line \(i)"))
            } else {
                _ = try! chat.add(message: "m\(i % 10)", title: "Bitty", text: "message \(i % 10)")
            }
        }
        let texts = try! ChatFile(url: url).lines().map(\.text)
        #expect(texts.filter { $0.hasPrefix("line ") }.count == 30)
        #expect(texts.filter { $0.hasPrefix("message ") }.sorted() == ["message 1", "message 3", "message 5", "message 7", "message 9"])
    }

    /// A chat that can't be read isn't taken as empty: adding to it fails and
    /// leaves it as it was, rather than replacing it with one line. Clearing
    /// still empties it.
    @Test func anUnreadableChatIsNeverOverwrittenByAnAddition() throws {
        let chat = file()
        try Data("not a chat".utf8).write(to: chat.url)
        #expect(throws: (any Error).self) { try chat.append(Line(mine: true, text: "Hi.")) }
        #expect(throws: (any Error).self) { try chat.add(message: "m1", title: "Bitty", text: "Hello.") }
        #expect(try Data(contentsOf: chat.url) == Data("not a chat".utf8))
        try chat.clear()
        #expect(try chat.lines().isEmpty)
    }

    @Test func aChatWhereNothingCanBeWrittenThrows() {
        let chat = ChatFile(url: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)/chat.json"))
        #expect(throws: (any Error).self) { try chat.append(Line(mine: true, text: "Hi.")) }
    }

    /// A message already seen changes nothing, so the file isn't written again.
    @Test func aMessageSeenAgainLeavesTheFileAlone() throws {
        let chat = file()
        _ = try chat.add(message: "m1", title: "Bitty", text: "Hello.")
        let written = try FileManager.default.attributesOfItem(atPath: chat.url.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.05)
        _ = try chat.add(message: "m1", title: "Bitty", text: "Hello.")
        #expect(try FileManager.default.attributesOfItem(atPath: chat.url.path)[.modificationDate] as? Date == written)
    }

    /// Locked, but the chat itself can't be written (its folder read-only):
    /// the change throws, and what was kept stays.
    @Test func aChatThatCantBeWrittenAfterLockingThrows() throws {
        let chat = file()
        try chat.append(Line(mine: true, text: "Kept."))
        let folder = chat.url.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        #expect(throws: (any Error).self) { try chat.append(Line(mine: true, text: "Lost.")) }
        #expect(try chat.lines().map(\.text) == ["Kept."])
    }
}
