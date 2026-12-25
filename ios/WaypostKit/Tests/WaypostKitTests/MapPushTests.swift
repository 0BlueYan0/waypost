import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import WaypostKit

private let base = URL(string: "https://a.example/x/")!
private let address = "https://api.day.app/AbCdEf123456"

private func client(_ transport: FakeTransport) -> APIClient {
    APIClient(baseURL: base, token: "secret-token", transport: transport)
}

private func reply(_ status: Int, _ body: String = "") -> FakeTransport {
    FakeTransport(status, Data(body.utf8))
}

private func sent(_ transport: FakeTransport) throws -> (line: String, body: String?) {
    let request = try #require(transport.requests.first)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
    return (
        "\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")",
        try request.httpBody.map(canonicalJSON))
}

struct MapPushTests {
    @Test func theRequestsGoWhereTheProtocolSays() async throws {
        var transport = reply(200, #"{"maps":[],"players":[]}"#)
        _ = try await client(transport).map()
        #expect(try sent(transport).line == "GET https://a.example/x/api/v1/map")

        transport = reply(200, #"{"cookie":"c","maxAge":1}"#)
        _ = try await client(transport).mapSession()
        #expect(try sent(transport).line == "POST https://a.example/x/api/v1/map/session")

        transport = reply(200, #"{"methods":[],"state":"off"}"#)
        _ = try await client(transport).push()
        #expect(try sent(transport).line == "GET https://a.example/x/api/v1/push")

        transport = reply(204)
        try await client(transport).deletePush()
        #expect(try sent(transport).line == "DELETE https://a.example/x/api/v1/push")

        transport = reply(204)
        try await client(transport).setPush(url: nil, language: "en", settings: PushSettings())
        #expect(try sent(transport).line == "PUT https://a.example/x/api/v1/push")

        transport = reply(204)
        try await client(transport).testPush(url: nil, language: "en")
        #expect(try sent(transport).line == "POST https://a.example/x/api/v1/push/test")
    }

    /// Without an address the server keeps the one it has, so the field must not be sent at all.
    @Test func noAddressMeansNoField() async throws {
        var transport = reply(204)
        try await client(transport).testPush(url: nil, language: "en")
        #expect(try sent(transport).body == #"{"language":"en","method":"bark"}"#)

        transport = reply(204)
        try await client(transport).setPush(url: nil, language: "en", settings: PushSettings())
        let body = try #require(try sent(transport).body)
        #expect(!body.contains("url"))
    }

    @Test func theDefaultsAreThoseOfTheDesign() {
        let settings = PushSettings()
        #expect(settings.msg && settings.mention && settings.follow)
        #expect(!settings.death && !settings.advancement)
        #expect(settings.followed.isEmpty)
    }

    @Test func aFailedAddressIsAState() async throws {
        let body = #"{"methods":["apns","bark"],"state":"failed","url":"\#(address)","msg":false,"mention":true,"follow":true,"death":true,"advancement":true,"followed":[]}"#
        let status = try await client(reply(200, body)).push()
        #expect(status.state == .failed)
        #expect(status.methods == ["apns", "bark"])
        #expect(!status.settings.msg && status.settings.death && status.settings.advancement)
    }

    @Test(arguments: [#"{"error":"no_map"}"#, #"{"error":"not_found"}"#, "<html>"])
    func a404MeansThereIsNoMap(body: String) async {
        await #expect(throws: APIError.noMap) { _ = try await client(reply(404, body)).map() }
        await #expect(throws: APIError.noMap) { _ = try await client(reply(404, body)).mapSession() }
    }

    @Test func aModWithoutNotificationsIsNotSupported() async {
        await #expect(throws: APIError.notSupported) {
            _ = try await client(reply(404, #"{"error":"not_found"}"#)).push()
        }
    }

    @Test func otherRefusalsOfATestAreTyped() async {
        await #expect(throws: APIError.badRequest) {
            try await client(reply(400, #"{"error":"bad_request"}"#)).testPush(url: nil, language: "en")
        }
        await #expect(throws: APIError.rateLimited(retryAfter: nil)) {
            try await client(reply(429)).testPush(url: address, language: "en")
        }
        await #expect(throws: APIError.server(status: 502)) {
            try await client(reply(502, "<html>")).testPush(url: address, language: "en")
        }
    }

    @Test func theMapLiesUnderThePublicAddress() {
        for (given, expected) in [
            ("https://a.example", "https://a.example/map/"),
            ("https://a.example/", "https://a.example/map/"),
            ("https://a.example:8443/x/", "https://a.example:8443/x/map/"),
        ] {
            let client = APIClient(baseURL: URL(string: given)!, token: "t", transport: reply(200))
            #expect(client.mapAddress.absoluteString == expected)
        }
    }

    /// The cookie and the address of Bark open things for whoever has them.
    @Test func secretsAreNeverPrinted() async throws {
        let session = try await client(reply(200, #"{"cookie":"secret-cookie","maxAge":5}"#)).mapSession()
        let status = try await client(
            reply(200, #"{"methods":["bark"],"state":"on","url":"\#(address)","msg":true,"mention":true,"follow":true,"death":false,"advancement":false,"followed":[]}"#)
        ).push()
        for value in [session as Any, status as Any] {
            var dumped = ""
            dump(value, to: &dumped)
            let text = "\(value) \(String(reflecting: value)) \(dumped)"
            #expect(!text.contains("secret-cookie") && !text.contains("AbCdEf123456"), "\(text)")
        }
        // A broken answer is quoted by the decoder, which must not reach the error.
        do {
            _ = try await client(reply(200, #"{"cookie":"secret-cookie","maxAge":"x"}"#)).mapSession()
            Issue.record("should fail")
        } catch {
            #expect(!"\(error)".contains("secret-cookie"))
        }
    }
}
