import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import WaypostKit

private let base = URL(string: "https://a.example")!
private let alex = UUID(uuidString: "6f1c2f5e-8f0b-4c55-9d1e-2b7a4c0d9e11")!
private let sam = UUID(uuidString: "b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405")!

private func client(_ transport: FakeTransport) -> APIClient {
    APIClient(baseURL: base, token: "t", transport: transport)
}

private func reply(_ status: Int, _ body: String = "", etag: String? = nil) -> FakeTransport {
    FakeTransport(responses: [.success(HTTPReply(body: Data(body.utf8), status: status, etag: etag))])
}

struct SkinsTests {
    @Test func theSampleBecomesTheListWithItsTag() async throws {
        let body = String(decoding: try Samples.data("skins-response.json"), as: UTF8.self)
        let transport = reply(200, body, etag: "\"v1\"")
        let list = try #require(try await client(transport).skins(etag: nil))
        #expect(list.etag == "\"v1\"")
        #expect(
            list.skins == [
                alex: "e2eb782bd5772145f63a01214a81acce6b5771c119d457c7980590dc4ca642a6",
                sam: "708e555f8473e9b2295e2203dcdad55d9f0e74154cb02581544d20dd8ed84383",
            ])
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://a.example/api/v1/skins")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
    }

    @Test func anUnchangedListIsNothingNew() async throws {
        let transport = reply(304)
        #expect(try await client(transport).skins(etag: "\"v1\"") == nil)
        #expect(transport.requests.first?.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
    }

    @Test func unchangedWithoutHavingAskedForItIsAFailure() async {
        await #expect(throws: APIError.server(status: 304)) {
            _ = try await client(reply(304)).skins(etag: nil)
        }
    }

    @Test(arguments: [(401, APIError.unauthorized), (404, .server(status: 404)), (500, .server(status: 500))])
    func failuresAreTyped(status: Int, expected: APIError) async {
        await #expect(throws: expected) { _ = try await client(reply(status)).skins(etag: nil) }
    }

    /// The code goes into an address, so only what a Minecraft hash can look like is let in.
    @Test func onlyProperCodesAreKept() async throws {
        let good = [String(repeating: "a", count: 56), String(repeating: "0", count: 64)]
        let bad = [
            String(repeating: "a", count: 55), String(repeating: "a", count: 65),
            String(repeating: "A", count: 64), String(repeating: "g", count: 64),
            "../" + String(repeating: "a", count: 61), String(repeating: "a", count: 63) + "\\n",
            String(repeating: "١", count: 60), "",
        ]
        #expect(good.allSatisfy { SkinCode.isValid($0) })
        #expect(bad.allSatisfy { !SkinCode.isValid($0) })
        let entries = (good + bad).enumerated().map {
            #""00000000-0000-0000-0000-0000000000\#(String(format: "%02d", $0.offset))":"\#($0.element)""#
        }
        let body = #"{"skins":{\#(entries.joined(separator: ",")),"not a uuid":"\#(good[0])"}}"#
        let list = try #require(try await client(reply(200, body)).skins(etag: nil))
        #expect(list.skins.values.sorted() == good.sorted())
    }

    @Test func theListIsKeptWithTheTimeline() throws {
        var timeline = Timeline()
        timeline.skins = [alex: "abc"]
        timeline.skinsTag = "\"v1\""
        let read = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(timeline))
        #expect(read.skins == [alex: "abc"])
        #expect(read.skinsTag == "\"v1\"")
        // A cache from before heads has neither.
        let old = try JSONDecoder().decode(
            Timeline.self, from: Data(#"{"events":[],"lastSeq":0,"lastReadSeq":0}"#.utf8))
        #expect(old.skins == nil)
    }
}
