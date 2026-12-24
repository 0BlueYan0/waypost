import Foundation
import Testing
@testable import WaypostKit

private func events(_ seqs: [Int64]) throws -> [ServerEvent] {
    try seqs.map {
        try JSONDecoder().decode(
            ServerEvent.self, from: Data(#"{"seq":\#($0),"time":1,"type":"join"}"#.utf8))
    }
}

struct TimelineTests {
    @Test func mergeSortsAndRemovesDuplicates() throws {
        var timeline = Timeline()
        timeline.merge(try events([5, 3, 4, 3]))
        // A resend after reconnecting overlaps what is already there.
        timeline.merge(try events([4, 5, 6]))
        #expect(timeline.events.map(\.seq) == [3, 4, 5, 6])
        #expect(timeline.lastSeq == 6)
    }

    @Test func olderPagesDoNotLowerLastSeq() throws {
        var timeline = Timeline()
        timeline.merge(try events([10, 11]))
        timeline.merge(try events([9, 8]))
        #expect(timeline.lastSeq == 11)
        #expect(timeline.events.map(\.seq) == [8, 9, 10, 11])
    }

    @Test func keepsTheNewestTwoThousand() throws {
        var timeline = Timeline()
        timeline.merge(try events(Array(101...2200)))
        #expect(timeline.events.count == 2000)
        #expect(timeline.events.first?.seq == 201)
        timeline.merge(try events([1, 2]))
        #expect(timeline.events.first?.seq == 201)
        #expect(timeline.lastSeq == 2200)
    }

    @Test func survivesBeingCached() throws {
        var timeline = Timeline()
        timeline.merge(try events([1, 2]))
        timeline.lastReadSeq = 1
        let copy = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(timeline))
        #expect(copy.events == timeline.events)
        #expect(copy.lastSeq == 2)
        #expect(copy.lastReadSeq == 1)
    }

    @Test func readsACacheFromBeforeReadMessagesAndLastOnline() throws {
        let old = Data(#"{"events":[{"seq":3,"time":1,"type":"join"}],"lastSeq":3,"lastReadSeq":2}"#.utf8)
        let timeline = try JSONDecoder().decode(Timeline.self, from: old)
        #expect(timeline.events.map(\.seq) == [3])
        #expect(timeline.lastReadSeq == 2)
        #expect(timeline.readMessages == nil)
        #expect(timeline.lastOnline == nil)
    }

    @Test func cachesReadMessagesAndLastOnline() throws {
        let sam = try JSONDecoder().decode(
            Player.self,
            from: Data(#"{"uuid":"b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405","name":"Sam"}"#.utf8))
        var timeline = Timeline()
        timeline.readMessages = [sam.uuid.uuidString.lowercased(): 4]
        timeline.lastOnline = [sam]
        let copy = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(timeline))
        #expect(copy.readMessages == timeline.readMessages)
        #expect(copy.lastOnline == [sam])
    }
}

struct PairLinkTests {
    private func parse(_ link: String) -> (base: URL, code: String)? {
        PairLink.parse(URL(string: link)!)
    }

    @Test(arguments: [
        ("waypost://pair?u=https%3A%2F%2Fa.example&c=ABCD2345", "https://a.example"),
        ("waypost://pair?u=https%3A%2F%2Fa.example%3A8443%2Fx%2F&c=abcd-2345", "https://a.example:8443/x/"),
        ("WAYPOST://pair?c=ABCD%202345&u=HTTPS%3A%2F%2Fa.example", "HTTPS://a.example"),
    ])
    func acceptsHTTPSAddresses(link: String, address: String) throws {
        let result = try #require(parse(link))
        #expect(result.base.absoluteString == address)
        #expect(result.code == "ABCD2345")
    }

    /// Foundation reports these hosts percent-encoded, although nothing in the address is.
    @Test(arguments: [
        "https%3A%2F%2F%E4%BE%8B%E5%AD%90.%E5%8F%B0%E7%81%A3",
        "https%3A%2F%2Fxn--fsqu00a.xn--kpry57d",
    ])
    func acceptsInternationalDomains(address: String) async throws {
        let result = try #require(parse("waypost://pair?u=\(address)&c=ABCD2345"))
        let transport = FakeTransport(200, try Samples.data("status-response.json"))
        _ = try await APIClient(baseURL: result.base, token: "t", transport: transport).status()
        #expect(
            transport.requests.first?.url?.absoluteString
                == "https://xn--fsqu00a.xn--kpry57d/api/v1/status")
    }

    @Test(arguments: [
        "waypost://pair?u=http%3A%2F%2Fa.example&c=ABCD2345",
        "waypost://pair?u=a.example&c=ABCD2345",
        "waypost://pair?u=https%3A%2F%2F&c=ABCD2345",
        "waypost://pair?u=https%3Aa.example&c=ABCD2345",
        "waypost://pair?u=https%3A%2F%2Fuser%3Apw%40a.example&c=ABCD2345",
        "waypost://pair?u=https%3A%2F%2Fuser%40a.example&c=ABCD2345",
        "waypost://pair?u=https%3A%2F%2F%40a.example&c=ABCD2345",
        "waypost://pair?u=https%3A%2F%2Fa.example%3Fk%3D1&c=ABCD2345",
        "waypost://pair?u=https%3A%2F%2Fa.example%23f&c=ABCD2345",
        // The address holds an encoded slash or at sign inside the host.
        "waypost://pair?u=https%3A%2F%2Fa.example%252F.evil.com&c=ABCD2345",
        "waypost://pair?u=https%3A%2F%2Fa.example%2540evil.com&c=ABCD2345",
        "waypost://pair?u=https%3A%2F%2Fa.example&c=ABCD234",
        "waypost://pair?u=https%3A%2F%2Fa.example&c=ABCD23456",
        "waypost://pair?u=https%3A%2F%2Fa.example&c=ABCD234O",
        "waypost://pair?u=https%3A%2F%2Fa.example&c=ABCD234%C5%BF",
        "waypost://pair?u=https%3A%2F%2Fa.example",
        "waypost://pair?c=ABCD2345",
        "waypost://other?u=https%3A%2F%2Fa.example&c=ABCD2345",
        "https://pair?u=https%3A%2F%2Fa.example&c=ABCD2345",
    ])
    func rejectsEverythingElse(link: String) {
        #expect(parse(link) == nil)
    }
}

struct InputTests {
    @Test(arguments: [
        ("/msg Alex 你要上線嗎", OutgoingMessage.msg(to: "Alex", text: "你要上線嗎")),
        ("/tell Alex hi", .msg(to: "Alex", text: "hi")),
        ("/w Alex hi", .msg(to: "Alex", text: "hi")),
        ("  /msg   Alex   two   spaces  kept  ", .msg(to: "Alex", text: "two   spaces  kept")),
        ("/kick Alex", .unsupportedCommand),
        ("/MSG Alex hi", .unsupportedCommand),
        ("/msgAlex hi", .unsupportedCommand),
        ("/", .unsupportedCommand),
        ("hello there", .chat("hello there")),
        ("  padded  ", .chat("padded")),
        ("a /msg b", .chat("a /msg b")),
        // A Chinese keyboard types a full-width slash. A command must never go out as chat.
        ("\u{FF0F}msg Alex hi", .msg(to: "Alex", text: "hi")),
        ("\u{FF0F}kick Alex", .unsupportedCommand),
        ("\u{FF0F}", .unsupportedCommand),
        ("\u{FF0F}\u{FE0F}msg Alex hi", .unsupportedCommand),
        ("\u{FEFF}/msg Alex hi", .msg(to: "Alex", text: "hi")),
        (" \u{FEFF} \u{FF0F}kick Alex", .unsupportedCommand),
        ("\u{FEFF}hello", .chat("hello")),
    ])
    func parses(input: String, expected: OutgoingMessage) {
        #expect(OutgoingMessage.parse(input) == expected)
    }

    @Test(arguments: ["", "   ", "/msg", "/msg Alex", "/msg Alex    ", "/w ", "\u{FF0F}msg Alex", "\u{FEFF}"])
    func incompleteInputIsNothing(input: String) {
        #expect(OutgoingMessage.parse(input) == nil)
    }
}
