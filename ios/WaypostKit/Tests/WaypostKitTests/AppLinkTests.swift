import Foundation
import Testing
@testable import WaypostKit

private let server = "0d9f5f0e-5a3b-4d2e-9b1c-6f0a3f1f2a10"
private let player = "b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405"

private func parse(_ link: String) -> AppLink? {
    AppLink.parse(URL(string: link)!)
}

struct AppLinkTests {
    @Test func aChatAndTheFeed() {
        let s = UUID(uuidString: server)!, p = UUID(uuidString: player)!
        #expect(parse("waypost://chat?s=\(server)&p=\(player)") == .chat(server: s, player: p))
        #expect(parse("WAYPOST://chat?p=\(player)&s=\(server)") == .chat(server: s, player: p))
        #expect(parse("waypost://feed?s=\(server)") == .feed(server: s))
    }

    @Test func pairingLinksFollowTheirOwnRules() {
        #expect(
            parse("waypost://pair?u=https://a.example/x&c=abcd-2345")
                == .pair(base: URL(string: "https://a.example/x")!, code: "ABCD2345"))
        #expect(parse("waypost://pair?u=http://a.example&c=ABCD2345") == nil)
    }

    @Test(arguments: [
        "waypost://chat?s=\(server)",
        "waypost://chat?p=\(player)",
        "waypost://chat?s=1&p=\(player)",
        "waypost://chat?s=\(server)&p=Sam",
        "waypost://chat?s=\(server)&p=",
        "waypost://user@chat?s=\(server)&p=\(player)",
        "waypost://user:pass@chat?s=\(server)&p=\(player)",
        "waypost://:pass@feed?s=\(server)",
        "waypost://chat:80?s=\(server)&p=\(player)",
        "waypost://chat/x?s=\(server)&p=\(player)",
        "waypost://feed",
        "waypost://feed?s=",
        "waypost://feed?s=\(server)#x",
        "waypost://other?s=\(server)",
        "https://feed?s=\(server)",
        "waypost:feed?s=\(server)",
    ])
    func anythingElseIsIgnored(link: String) {
        #expect(parse(link) == nil)
    }
}
