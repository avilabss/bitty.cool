import Foundation
import Testing
@testable import BittyKit

/// Answers a test's requests in turn, and keeps what was asked.
final class Stub: URLProtocol, @unchecked Sendable {
    struct Answer {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [Answer] = []
    nonisolated(unsafe) private static var asked: [URLRequest] = []

    static func answer(_ queued: [Answer]) {
        lock.withLock {
            answers = queued
            asked = []
        }
    }

    static var requests: [URLRequest] { lock.withLock { asked } }

    static func json(_ text: String, status: Int = 200) -> Answer {
        Answer(status: status, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
    }

    static func events(_ text: String) -> Answer {
        Answer(headers: ["Content-Type": "text/event-stream"], body: Data(text.utf8))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var request = request
        // URLSession hands a body over as a stream: read it back for the test
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                body.append(buffer, count: read)
            }
            stream.close()
            request.httpBody = body
        }
        let next: Answer? = Stub.lock.withLock {
            Stub.asked.append(request)
            return Stub.answers.isEmpty ? nil : Stub.answers.removeFirst()
        }
        guard let next else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: "HTTP/1.1", headerFields: next.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: next.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct ServerTests {
    let home = Home(url: URL(string: "https://bitty.example.com/")!, key: "the-key")
    let server: Server = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return Server(session: URLSession(configuration: configuration))
    }()

    func collect(_ stream: AsyncThrowingStream<RunEvent, Error>) async throws -> [RunEvent] {
        var events: [RunEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    @Test func aRunIsStartedInTheWatchsConversation() async throws {
        Stub.answer([Stub.json(#"{"run_id": "run_1", "status": "started"}"#)])
        let run = try await server.startRun(home, input: "hi", conversation: "bitty-watch-abc", instructions: nil)
        #expect(run == "run_1")
        let asked = try #require(Stub.requests.first)
        #expect(asked.url?.path == "/v1/runs")
        #expect(asked.value(forHTTPHeaderField: "X-Hermes-Session-Key") == "bitty-watch-abc")
        #expect(asked.value(forHTTPHeaderField: "Authorization") == "Bearer the-key")
        let body = try JSONObject(try #require(asked.httpBody))
        #expect(body.text("input") == "hi")
        #expect(body.text("instructions") == nil)
    }

    @Test func eventsStreamUntilTheRunCompletes() async throws {
        Stub.answer([Stub.events("""
        id: 1
        data: {"event": "message.delta", "delta": "po"}

        : keepalive

        id: 2
        data: {"event": "message.delta", "delta": "ng"}

        id: 3
        data: {"event": "run.completed", "output": "pong"}


        """)])
        let events = try await collect(server.events(home, run: "run_1"))
        #expect(events == [.delta("po"), .delta("ng"), .completed("pong")])
    }

    @Test func aStreamThatDropsIsPickedUpAfterTheLastEventUsedOrNot() async throws {
        Stub.answer([
            Stub.events("id: 6\ndata: {\"event\": \"message.delta\", \"delta\": \"a\"}\n\nid: 7\ndata: {\"event\": \"tool.started\"}\n\n"),
            Stub.json(#"{"run_id": "run_1", "status": "running"}"#),
            Stub.events("id: 8\ndata: {\"event\": \"run.completed\", \"output\": \"a\"}\n\n"),
        ])
        let events = try await collect(server.events(home, run: "run_1", retry: .milliseconds(1)))
        #expect(events == [.delta("a"), .completed("a")])
        let asked = Stub.requests
        #expect(asked.count == 3)
        #expect(asked[2].value(forHTTPHeaderField: "Last-Event-ID") == "7")
    }

    @Test func aRunWhoseStreamIsGoneGivesItsStoredOutcome() async throws {
        Stub.answer([
            Stub.json("gone", status: 404),
            Stub.json(#"{"run_id": "run_1", "status": "completed", "output": "done"}"#),
        ])
        let events = try await collect(server.events(home, run: "run_1", retry: .milliseconds(1)))
        #expect(events == [.completed("done")])
    }

    @Test func aRefusedStreamIsARefusalNotTriedAgain() async throws {
        Stub.answer([Stub.json("no such key", status: 401), Stub.json(#"{"status": "completed"}"#)])
        await #expect(throws: BittyError.refused(status: 401, reason: "no such key")) {
            _ = try await collect(server.events(home, run: "run_1", retry: .milliseconds(1)))
        }
        #expect(Stub.requests.count == 1)
    }

    @Test func aRunThatCantBeReachedEndsOnceTheWaitIsOver() async throws {
        Stub.answer([])
        await #expect(throws: (any Error).self) {
            _ = try await collect(server.events(home, run: "run_1", retry: .milliseconds(1), recover: .milliseconds(10)))
        }
    }

    @Test func withSessionAuthorityTheAnswerCarriesThePromptAndItsGeneration() async throws {
        Stub.answer([Stub.json("{}")])
        let approval = RunEvent.Approval(requestId: "p7", generation: 3, description: "", command: "", choices: ["once", "deny"], timeoutSeconds: nil)
        try await server.approve(home, run: "run_1", approval: approval, choice: "once")
        let asked = try #require(Stub.requests.first)
        #expect(asked.url?.path == "/v1/runs/run_1/approval")
        let body = try JSONObject(try #require(asked.httpBody))
        #expect(body.keys == ["request_id", "execution_generation", "choice"])
        #expect(body.int("execution_generation") == 3)
    }

    @Test func theKeyStaysOnTheWatchAndOnlyItsDigestIsSent() async throws {
        Stub.answer([Stub.json(#"{"code": "123456"}"#)])
        let asked = try await server.pair(URL(string: "https://bitty.example.com/")!, name: "Apple Watch", key: "secret")
        #expect(asked == .code("123456"))
        let body = try JSONObject(try #require(Stub.requests.first?.httpBody))
        #expect(body.text("key_sha256") == Pairing.digest("secret"))
        #expect(!String(decoding: try #require(Stub.requests.first?.httpBody), as: UTF8.self).contains("secret"))
    }

    @Test func aServerThatNoLongerKnowsTheWatchSendsItBackToPairing() async throws {
        Stub.answer([Stub.json("unknown key", status: 401)])
        await #expect(throws: BittyError.unpaired) { _ = try await server.hello(home) }
    }

    @Test func anItemAnsweredElsewhereIsGone() async throws {
        let item = try #require(try Waiting.parse(Data(#"{"items": [{"id": 1, "ref": "r", "kind": "permission", "title": "t", "text": ""}]}"#.utf8)).items.first)
        Stub.answer([Stub.json("answered", status: 410)])
        await #expect(throws: BittyError.gone) {
            _ = try await server.answer(home, item: item, action: "once", values: [:])
        }
    }
}
