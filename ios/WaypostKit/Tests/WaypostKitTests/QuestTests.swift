import Foundation
import Testing
@testable import WaypostKit

struct QuestTests {
    private func client(_ transport: FakeTransport) -> APIClient {
        APIClient(baseURL: URL(string: "https://a.example/x")!, token: "t", transport: transport)
    }

    @Test func asksInTheLanguageOfThePhone() async throws {
        let transport = FakeTransport(200, Data(#"{"groups":[],"chapters":[]}"#.utf8))
        let answer = try await client(transport).quests(language: "zh-Hant", etag: "\"1\"")
        #expect(answer?.data == Data(#"{"groups":[],"chapters":[]}"#.utf8))
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://a.example/x/api/v1/quests?lang=zh-Hant")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "\"1\"")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func nothingNewIsNil() async throws {
        #expect(try await client(FakeTransport(304)).questProgress(language: "en", etag: "a") == nil)
    }

    @Test func anOldModHasNoQuests() async throws {
        let body = Data(#"{"error":"not_found"}"#.utf8)
        await #expect(throws: APIError.noQuests) {
            try await client(FakeTransport(404, body)).quests(language: "en", etag: nil)
        }
        await #expect(throws: APIError.noQuests) {
            try await client(FakeTransport(404, body)).questIcons(["a"])
        }
    }

    @Test func aChapterThatIsGoneIsNotAServerWithoutQuests() async throws {
        let body = Data(#"{"error":"no_chapter"}"#.utf8)
        await #expect(throws: APIError.noChapter) {
            try await client(FakeTransport(404, body)).questChapter("AB", language: "en", etag: nil)
        }
    }

    @Test(arguments: ["", "../status", "A/B", "A?x", "A%2F"])
    func aChapterCannotLeadElsewhere(id: String) async throws {
        let transport = FakeTransport(200)
        await #expect(throws: APIError.badRequest) {
            try await client(transport).questChapter(id, language: "en", etag: nil)
        }
        #expect(transport.requests.isEmpty)
    }

    /// A newer server may say more than this version knows.
    @Test func unknownWordsAreNotAnError() throws {
        let detail = try JSONDecoder().decode(
            QuestDetail.self,
            from: Data(
                #"{"id":"A","hidden":"later","tasks":[{"type":"dance","max":1}],"rewards":[{"type":"hug"}],"text":[{"runs":[{"t":"a","c":"mauve"}]},{"video":1}]}"#
                    .utf8))
        #expect(detail.hidden == .all)
        #expect(detail.tasks.map(\.type) == [.other])
        #expect(detail.rewards.map(\.type) == [.other])
        #expect(detail.text.count == 2)
        let quest = try JSONDecoder().decode(
            Quest.self,
            from: Data(#"{"id":"A","x":0,"y":1,"size":1,"shape":"star","needs":["B"]}"#.utf8))
        #expect(quest.shape == .circle)
        #expect(quest.lines == ["B"])
    }

    @Test func settingsOfAnOldModHaveNoQuests() throws {
        let status = try JSONDecoder().decode(
            PushStatus.self,
            from: Data(
                #"{"methods":["bark"],"state":"on","url":"u","msg":true,"mention":true,"follow":true,"death":true,"advancement":true,"followed":[]}"#
                    .utf8))
        #expect(!status.knowsQuests)
        #expect(!status.settings.quest)
        #expect(status.settings.advancement)
    }
}
