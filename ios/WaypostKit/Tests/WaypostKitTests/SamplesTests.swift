import Foundation
import Testing
@testable import WaypostKit

private let base = URL(string: "https://a.example")!

struct SamplesTests {
    /// Fails on a sample nobody checks, so a new protocol message cannot slip past the app.
    @Test func everySampleFileIsUnderstood() async throws {
        let names = try Samples.names()
        #expect(names.count >= 24)
        for name in names {
            switch name {
            case "stream.txt":
                try checkStream()
            case "pair-request.json":
                let transport = FakeTransport(200, try Samples.data("pair-response.json"))
                _ = try await APIClient(baseURL: base, token: nil, transport: transport)
                    .pair(code: "ABCD2345", deviceName: "iPhone")
                try checkBody(transport, name)
            case "chat-request.json":
                let transport = FakeTransport(202)
                try await APIClient(baseURL: base, token: "t", transport: transport)
                    .sendChat("Almost home")
                try checkBody(transport, name)
            case "msg-request.json":
                let transport = FakeTransport(202)
                try await APIClient(baseURL: base, token: "t", transport: transport)
                    .sendMsg(to: "Sam", "5 分鐘後到")
                try checkBody(transport, name)
            case "pair-response.json":
                try await checkPairResponse()
            case "status-response.json":
                let client = APIClient(
                    baseURL: base, token: "t", transport: FakeTransport(200, try Samples.data(name)))
                let status = try await client.status()
                #expect(status.server.name == "Example Server")
                #expect(status.online.map(\.name) == ["Alex", "Sam"])
            case "skins-response.json":
                let client = APIClient(
                    baseURL: base, token: "t", transport: FakeTransport(200, try Samples.data(name)))
                let list = try await client.skins(etag: nil)
                #expect(list?.skins.count == 2)
            case "events-response.json":
                let client = APIClient(
                    baseURL: base, token: "t", transport: FakeTransport(200, try Samples.data(name)))
                let events = try await client.events(before: nil, limit: 50)
                #expect(events.map(\.seq) == [8, 6, 5])
            case let name where name.hasPrefix("event-"):
                let data = try Samples.data(name)
                let event = try JSONDecoder().decode(ServerEvent.self, from: data)
                let written = try JSONEncoder().encode(event)
                #expect(try canonicalJSON(written) == canonicalJSON(data), "\(name)")
            case let name where name.hasPrefix("error-"):
                try await checkError(name)
            default:
                Issue.record("no test reads \(name)")
            }
        }
    }

    private func checkBody(_ transport: FakeTransport, _ name: String) throws {
        let body = try #require(transport.requests.first?.httpBody)
        #expect(try canonicalJSON(body) == canonicalJSON(Samples.data(name)), "\(name)")
    }

    private func checkPairResponse() async throws {
        let transport = FakeTransport(200, try Samples.data("pair-response.json"))
        let result = try await APIClient(baseURL: base, token: nil, transport: transport)
            .pair(code: "ABCD2345", deviceName: "iPhone")
        #expect(result.token == "q83vEjRWeJCrze8SNFZ4kKvN7xI0VniQq83vEjRWeJA")
        #expect(result.player.name == "Alex")
        #expect(result.server.id == UUID(uuidString: "0d9f5f0e-5a3b-4d2e-9b1c-6f0a3f1f2a10"))
    }

    private func checkError(_ name: String) async throws {
        let cases: [String: (Int, APIError)] = [
            "error-bad-request.json": (400, .badRequest),
            "error-unauthorized.json": (401, .unauthorized),
            "error-not-allowed.json": (403, .notAllowed),
            "error-unknown-player.json": (404, .unknownPlayer),
            "error-code-expired.json": (410, .codeExpired),
            "error-too-long.json": (413, .tooLong),
            "error-rate-limited.json": (429, .rateLimited(retryAfter: nil)),
        ]
        let (status, expected) = try #require(cases[name], "no expectation for \(name)")
        let client = APIClient(
            baseURL: base, token: "t", transport: FakeTransport(status, try Samples.data(name)))
        await #expect(throws: expected) { try await client.sendChat("hi") }
    }

    private func checkStream() throws {
        let parsed = try Samples.lines("stream.txt").compactMap(SSEParser.parse)
        #expect(parsed.map(\.seq) == [8, 9])
        #expect(parsed.compactMap(\.event).map(\.type) == [.msg, .leave])
    }

    @Test func unknownTypesAreSkippedWithoutLosingTheRest() async throws {
        let body = Data(
            #"{"events":[{"seq":3,"time":1,"type":"join"},{"seq":2,"time":1,"type":"weather","extra":{}},{"seq":1,"time":1,"type":"leave","unknown":true}]}"#
                .utf8)
        let client = APIClient(baseURL: base, token: "t", transport: FakeTransport(200, body))
        let events = try await client.events(before: nil, limit: 50)
        #expect(events.map(\.seq) == [3, 1])
    }
}
