import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import WaypostKit

private let base = URL(string: "https://a.example")!
private let secret = "SECRET-token-value"

private func client(_ transport: FakeTransport, base url: URL = base) -> APIClient {
    APIClient(baseURL: url, token: secret, transport: transport)
}

struct RequestTests {
    @Test(arguments: [
        ("https://a.example", "https://a.example/api/v1/status"),
        ("https://a.example/", "https://a.example/api/v1/status"),
        ("https://a.example/x", "https://a.example/x/api/v1/status"),
        ("https://a.example/x/", "https://a.example/x/api/v1/status"),
        ("https://a.example:8443/a%20b//", "https://a.example:8443/a%20b/api/v1/status"),
    ])
    func addressKeepsItsOwnPath(address: String, expected: String) async throws {
        let transport = FakeTransport(200, try Samples.data("status-response.json"))
        _ = try await client(transport, base: URL(string: address)!).status()
        #expect(transport.requests.first?.url?.absoluteString == expected)
    }

    @Test func eachCallUsesItsMethodPathAndToken() async throws {
        let transport = FakeTransport(responses: [
            .success(HTTPReply(body: try Samples.data("events-response.json"), status: 200)),
            .success(HTTPReply(body: try Samples.data("events-response.json"), status: 200)),
            .success(HTTPReply(body: Data(), status: 202)),
            .success(HTTPReply(body: Data(), status: 202)),
            .success(HTTPReply(body: Data(), status: 204)),
        ])
        let client = client(transport)
        _ = try await client.events(before: 8, limit: 20)
        _ = try await client.events(before: nil, limit: 50)
        try await client.sendChat("a")
        try await client.sendMsg(to: "Sam", "b")
        try await client.unpair()

        #expect(
            transport.requests.map { "\($0.httpMethod ?? "") \($0.url!.absoluteString)" } == [
                "GET https://a.example/api/v1/events?before=8&limit=20",
                "GET https://a.example/api/v1/events?limit=50",
                "POST https://a.example/api/v1/chat",
                "POST https://a.example/api/v1/msg",
                "DELETE https://a.example/api/v1/device",
            ])
        #expect(
            transport.requests.allSatisfy {
                $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(secret)"
            })
        #expect(transport.requests[2].value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func pairingSendsNoToken() async throws {
        let transport = FakeTransport(200, try Samples.data("pair-response.json"))
        _ = try await client(transport).pair(code: "ABCD2345", deviceName: "iPhone")
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.url?.absoluteString == "https://a.example/api/v1/pair")
    }
}

struct ErrorTests {
    @Test(arguments: [
        (401, "<html>login</html>", APIError.unauthorized),
        (403, "", APIError.notAllowed),
        (404, "<html>no such page</html>", APIError.server(status: 404)),
        (404, #"{"error":42}"#, APIError.server(status: 404)),
        (500, #"{"error":"boom"}"#, APIError.server(status: 500)),
        (502, "\u{0}\u{1}", APIError.server(status: 502)),
        (302, "", APIError.server(status: 302)),
        // A success the protocol does not promise, such as a captive portal page.
        (200, "<html></html>", APIError.invalidResponse),
    ])
    func unexpectedAnswersBecomeTypedErrors(status: Int, body: String, expected: APIError) async {
        let client = client(FakeTransport(status, Data(body.utf8)))
        await #expect(throws: expected) { try await client.sendChat("hi") }
    }

    @Test(arguments: [
        (nil, nil), ("7", 7), (" 7 ", 7), ("0", 1), ("60", 60), ("600", 60), ("", nil), ("-3", nil),
        ("+3", nil), ("1.5", nil), ("\u{FF17}", nil), ("Wed, 21 Oct 2026 07:28:00 GMT", nil),
    ] as [(String?, Int?)])
    func retryAfterIsWholeSecondsFromOneToSixty(header: String?, expected: Int?) async {
        let reply = HTTPReply(
            body: Data(), status: 429, retryAfter: HTTPReply.seconds(retryAfter: header))
        let client = client(FakeTransport(responses: [.success(reply)]))
        await #expect(throws: APIError.rateLimited(retryAfter: expected)) {
            try await client.sendChat("hi")
        }
    }

    @Test(arguments: ["", "[]", #"{"events":1}"#, #"{"events":null}"#])
    func unreadableSuccessBodiesDoNotCrash(body: String) async {
        let client = client(FakeTransport(200, Data(body.utf8)))
        await #expect(throws: APIError.invalidResponse) {
            _ = try await client.events(before: nil, limit: 50)
        }
    }

    /// One event the app cannot read must not hide the whole page, the same as in the stream.
    @Test func unreadableEventsAreSkipped() async throws {
        let body = Data(
            #"{"events":[{"seq":5,"time":1,"type":"join"},{"seq":"x","type":"join"},{"seq":4,"type":"join"},null,7,{"seq":1,"time":1,"type":"leave"}]}"#
                .utf8)
        let events = try await client(FakeTransport(200, body)).events(before: nil, limit: 50)
        #expect(events.map(\.seq) == [5, 1])
    }

    @Test func aCancelledRequestLooksLikeAnyCancellation() async {
        let client = client(FakeTransport(responses: [.failure(URLError(.cancelled))]))
        await #expect(throws: CancellationError.self) { try await client.unpair() }
    }

    @Test func networkFailuresKeepOnlyTheCode() async {
        let underlying = URLError(.timedOut, userInfo: ["detail": secret])
        let client = client(FakeTransport(responses: [.failure(underlying)]))
        await #expect(throws: APIError.network(.timedOut)) { try await client.unpair() }
    }

    @Test func foreignErrorsAreNotPassedThrough() async {
        struct Leaky: Error { let header: String }
        let client = client(FakeTransport(responses: [.failure(Leaky(header: secret))]))
        await #expect(throws: APIError.network(.unknown)) { try await client.unpair() }
    }

    @Test func descriptionsNeverShowTheToken() async throws {
        let transport = FakeTransport(200, try Samples.data("pair-response.json"))
        let client = client(transport)
        let result = try await client.pair(code: "ABCD2345", deviceName: "iPhone")
        var dumped = ""
        dump(client, to: &dumped)
        dump(result, to: &dumped)
        let text = [
            "\(client)", String(reflecting: client), "\([client])",
            "\(result)", String(reflecting: result), "\(Optional(result) as Any)", dumped,
        ].joined()
        #expect(!text.contains(secret))
        #expect(!text.contains(result.token))
    }
}

struct StreamTests {
    private func collect(
        _ transport: FakeTransport, after: Int64, sleeps: SleepRecorder = SleepRecorder()
    ) async -> (seqs: [Int64], error: APIError?) {
        var client = client(transport)
        client.sleep = sleeps.sleep
        var seqs: [Int64] = []
        do {
            for try await event in client.stream(after: after) { seqs.append(event.seq) }
            return (seqs, nil)
        } catch {
            return (seqs, error as? APIError)
        }
    }

    private func afters(_ transport: FakeTransport) -> [String] {
        transport.requests.map { $0.url!.query ?? "" }
    }

    @Test func reconnectsAfterTheLastReceivedEvent() async throws {
        let transport = FakeTransport(connections: [
            .lines([eventLine(3), "", ": ping", eventLine(4)], then: URLError(.networkConnectionLost)),
            // The server may end a response without an error.
            .lines([eventLine(7)]),
        ])
        let result = await collect(transport, after: 2)
        #expect(result.seqs == [3, 4, 7])
        #expect(afters(transport) == ["after=2", "after=4", "after=7"])
        #expect(transport.requests.first?.url?.path == "/api/v1/stream")
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer \(secret)")
    }

    @Test func unknownAndBrokenLinesDoNotStopTheStream() async {
        let transport = FakeTransport(connections: [
            .lines([eventLine(1), "data: {broken", eventLine(2, type: "weather"), eventLine(3)]),
            .lines([eventLine(4, type: "weather")]),
        ])
        let result = await collect(transport, after: 0)
        #expect(result.seqs == [1, 3])
        #expect(afters(transport) == ["after=0", "after=3", "after=4"])
    }

    @Test func waitsDoubleUpToThirtySecondsAndResetAfterAnEvent() async {
        let down = FakeTransport.Connection.fail(URLError(.cannotConnectToHost))
        let transport = FakeTransport(
            connections: Array(repeating: down, count: 7) + [.lines([eventLine(1)]), down])
        let sleeps = SleepRecorder()
        _ = await collect(transport, after: 0, sleeps: sleeps)
        #expect(sleeps.durations == [1, 2, 4, 8, 16, 30, 30, 1, 2].map { Duration.seconds($0) })
    }

    @Test(arguments: [(401, APIError.unauthorized), (403, APIError.notAllowed)])
    func rejectedTokensAreNotRetried(status: Int, expected: APIError) async {
        let transport = FakeTransport(connections: [
            .fail(APIError(status: status, body: Data()))
        ])
        let sleeps = SleepRecorder()
        let result = await collect(transport, after: 0, sleeps: sleeps)
        #expect(result.error == expected)
        #expect(transport.requests.count == 1)
        #expect(sleeps.durations.isEmpty)
    }

    /// The server has too many streams open at times, which passes.
    @Test func aRateLimitedStreamIsRetried() async {
        let transport = FakeTransport(connections: [
            .fail(APIError(status: 429, body: Data())), .lines([eventLine(1)]),
        ])
        let result = await collect(transport, after: 0)
        #expect(result.seqs == [1])
    }

    /// Follows until the script runs out, which ends with `unauthorized`.
    private func follow(
        _ transport: FakeTransport, sleeps: SleepRecorder = SleepRecorder(),
        resume: @escaping @Sendable (Int64) async throws -> Int64
    ) async -> (error: APIError?, received: [Int64]) {
        var client = client(transport)
        client.sleep = sleeps.sleep
        let (stream, continuation) = AsyncStream<Int64>.makeStream()
        var failure: APIError?
        do {
            try await client.follow(after: 5, resume: resume) { continuation.yield($0.seq) }
        } catch {
            failure = error as? APIError
        }
        continuation.finish()
        var received: [Int64] = []
        for await seq in stream { received.append(seq) }
        return (failure, received)
    }

    @Test func resumeSaysWhatEachConnectionAsksAfter() async {
        let transport = FakeTransport(connections: [.lines([eventLine(8)]), .lines([eventLine(2)])])
        let given = SleepRecorder()
        // Goes back to 1 once something after 5 has arrived, as a restored server would make it.
        let result = await follow(transport) { last in
            try await given.sleep(.seconds(last))
            return last == 8 ? 1 : last
        }
        #expect(afters(transport) == ["after=5", "after=1", "after=2"])
        #expect(given.durations == [5, 8, 2].map { Duration.seconds($0) })
        #expect(result.received == [8, 2])
    }

    @Test func aFailedResumeCountsAsAFailedConnection() async {
        let transport = FakeTransport()
        let sleeps = SleepRecorder()
        let tries = SleepRecorder()
        let result = await follow(transport, sleeps: sleeps) { last in
            try await tries.sleep(.zero)
            guard tries.durations.count > 3 else { throw APIError.server(status: 500) }
            return last
        }
        #expect(sleeps.durations == [1, 2, 4].map { Duration.seconds($0) })
        #expect(transport.requests.count == 1)
        #expect(result.error == .unauthorized)
    }

    @Test(arguments: [APIError.unauthorized, .notAllowed])
    func aRefusedResumeEndsWithoutConnecting(refusal: APIError) async {
        let transport = FakeTransport()
        let sleeps = SleepRecorder()
        let result = await follow(transport, sleeps: sleeps) { _ in throw refusal }
        #expect(result.error == refusal)
        #expect(transport.requests.isEmpty)
        #expect(sleeps.durations.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingClosesTheConnection() async throws {
        let transport = FakeTransport(connections: [.hang([eventLine(1)])])
        let client = client(transport)
        let (received, signal) = AsyncStream<Void>.makeStream()
        let reader = Task {
            for try await _ in client.stream(after: 0) { signal.yield() }
        }
        for await _ in received { break }
        reader.cancel()
        _ = await reader.result
        while transport.closed == 0 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(transport.requests.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingDuringAWaitStopsRetrying() async {
        let transport = FakeTransport(connections: [.fail(URLError(.timedOut))])
        var client = client(transport)
        let (waiting, began) = AsyncStream<Void>.makeStream()
        let (interrupted, ended) = AsyncStream<Void>.makeStream()
        client.sleep = { _ in
            began.yield()
            defer { ended.yield() }
            try await Task.sleep(for: .seconds(3600))
        }
        let stream = client.stream(after: 0)
        let reader = Task { for try await _ in stream {} }
        for await _ in waiting { break }
        reader.cancel()
        _ = await reader.result
        // Never arrives if the wait outlives the reader, and the time limit fails the test.
        for await _ in interrupted { break }
        #expect(transport.requests.count == 1)
    }
}
