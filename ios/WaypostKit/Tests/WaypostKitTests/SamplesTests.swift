import Foundation
import Testing
@testable import WaypostKit

private let base = URL(string: "https://a.example")!

struct SamplesTests {
    /// Fails on a sample nobody checks, so a new protocol message cannot slip past the app.
    @Test func everySampleFileIsUnderstood() async throws {
        let names = try Samples.names()
        #expect(names.count >= 42)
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
            case "device-revoke-request.json":
                let transport = FakeTransport(204)
                try await APIClient(baseURL: base, token: "t", transport: transport).revoke(
                    tokenHash: "53c90ed83c02ae89d5aa748975ed3b64af5e67792f82a5a9792659be215a5255")
                try checkBody(transport, name)
                #expect(transport.requests.first?.url?.path == "/api/v1/device/revoke")
            case "pair-response.json":
                try await checkPairResponse()
            case "map-response.json":
                let overview = try await answering(name).map()
                #expect(overview.maps.map(\.id) == ["world", "world_aether_the_aether"])
                #expect(overview.maps.map(\.name) == ["world (overworld)", "world (aether:the_aether)"])
                #expect(overview.players.map(\.player.name) == ["Alex", "Sam"])
                #expect(overview.players.map(\.map) == ["world_aether_the_aether", "world"])
                #expect(overview.players.first.map { [$0.x, $0.y, $0.z] } == [-0.5, 80, -8.5])
            case "quests-response.json":
                let book = try #require(
                    await answering(name).quests(language: "zh-Hant", etag: nil)).value
                #expect(book.groups.map(\.title) == ["科技", nil])
                #expect(book.chapters.map(\.title) == ["歡迎", "動力機械", nil])
                #expect(book.chapters.map(\.group) == [nil, "2B51AC12041E3F89", "02FE661031A105D8"])
                #expect(book.chapters[1].quests.map(\.shape) == [.gear, .gear, .gear, .hexagon, .none, .rsquare])
                #expect(book.chapters[1].quests.map(\.lines.count) == [0, 1, 1, 0, 1, 1])
                #expect(book.chapters[1].quests[4].title == nil)
                #expect(book.chapters[1].quests[4].needs.count == 2)
                #expect(book.chapters[1].quests.map(\.enough) == [nil, nil, nil, nil, 1, nil])
                #expect(book.chapters[2].links.map(\.quest) == ["2BB3DB19D5EFC7E2"])
            case "quest-chapter-response.json":
                let quests = try #require(
                    await answering(name).questChapter(
                        "100C477F4E63F20A", language: "zh-Hant", etag: nil)).value.quests
                #expect(quests[0].text.count == 3)
                #expect(quests[0].text[1] == .divider)
                guard case .runs(let runs) = quests[0].text[0] else { throw APIError.badRequest }
                #expect(runs.map(\.color) == [.gold, nil, .lightPurple, nil])
                #expect(runs.map(\.isBold) == [true, false, false, false])
                #expect(quests[2].repeats && quests[2].isOptional)
                #expect(quests[2].rewards.map(\.count) == [1, 12])
                #expect(quests[3].tasks.map(\.type) == [.item, .kill, .go, .goal, .other])
                #expect(quests[3].rewards.map(\.type) == [.levels, .choice, .other])
                #expect(quests.map(\.hidden) == [nil, nil, nil, nil, .text, .all])
            case "quest-state-response.json":
                let state = try #require(
                    await answering(name).questProgress(language: "zh-Hant", etag: nil)).value
                #expect(state.done.count == 2)
                #expect(state.unclaimed.isSubset(of: state.done))
                #expect(state.open.count == 2)
                #expect(state.half.map(\.isLocked) == [false, true])
                #expect(state.half[0].tasks == [1, 3, 0, 1, 0])
            case "quest-icons-request.json":
                let transport = FakeTransport(200, Data(#"{"icons":{}}"#.utf8))
                struct Names: Decodable { let icons: [String] }
                let names = try JSONDecoder().decode(Names.self, from: Samples.data(name)).icons
                _ = try await APIClient(baseURL: base, token: "t", transport: transport)
                    .questIcons(names)
                try checkBody(transport, name)
            case "quest-icons-response.json":
                let icons = try await answering(name).questIcons(["a"])
                #expect(icons.values.map { $0.prefix(4) } == [Data([0x89, 0x50, 0x4E, 0x47])])
            case "map-session-response.json":
                let session = try await answering(name).mapSession()
                #expect(session.cookie == "q83vEjRWeJCrze8SNFZ4kKvN7xI0VniQq83vEjRWeJA")
                #expect(session.maxAge == 3600)
            case "push-off-response.json":
                let status = try await answering(name).push()
                #expect(status.knowsQuests)
                #expect(status.methods == ["bark"])
                #expect(status.state == .off)
                #expect(status.url == nil)
                #expect(status.settings == PushSettings())
            case "push-response.json":
                let status = try await answering(name).push()
                #expect(status.methods == ["bark"])
                #expect(status.state == .on)
                #expect(status.url == "https://api.day.app/AbCdEf123456")
                #expect(status.settings == (try sampleSettings()))
            case "push-request.json":
                let transport = FakeTransport(204)
                try await APIClient(baseURL: base, token: "t", transport: transport)
                    .setPush(
                        url: "https://api.day.app/AbCdEf123456", language: "zh-Hant",
                        settings: try sampleSettings())
                try checkBody(transport, name)
            case "push-test-request.json":
                let transport = FakeTransport(204)
                try await APIClient(baseURL: base, token: "t", transport: transport)
                    .testPush(url: "https://api.day.app/AbCdEf123456", language: "zh-Hant")
                try checkBody(transport, name)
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

    private func answering(_ name: String) throws -> APIClient {
        APIClient(baseURL: base, token: "t", transport: FakeTransport(200, try Samples.data(name)))
    }

    private func sampleSettings() throws -> PushSettings {
        let sam = try JSONDecoder().decode(
            Player.self,
            from: Data(#"{"uuid":"b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405","name":"Sam"}"#.utf8))
        return PushSettings(
            msg: true, mention: true, follow: true, death: false, advancement: false, quest: true,
            followed: [sam])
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
            "error-bad-url.json": (400, .badURL),
            "error-no-map.json": (404, .noMap),
            "error-no-quests.json": (404, .noQuests),
            "error-no-chapter.json": (404, .noChapter),
            "error-push-failed.json": (502, .pushFailed),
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
