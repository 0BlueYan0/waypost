import Foundation

/// A `waypost://` link. Any web page can make one, so it may only show something, never send.
public enum AppLink: Equatable, Sendable {
    case pair(base: URL, code: String)
    case chat(server: UUID, player: UUID)
    case feed(server: UUID)

    public static func parse(_ url: URL) -> AppLink? {
        if let pair = PairLink.parse(url) { return .pair(base: pair.base, code: pair.code) }
        // The server writes these links with a query only.
        guard let link = URLComponents(url: url, resolvingAgainstBaseURL: false),
            link.scheme?.lowercased() == "waypost", link.user == nil, link.password == nil,
            link.port == nil, link.path.isEmpty, link.fragment == nil
        else { return nil }
        func id(_ name: String) -> UUID? {
            link.queryItems?.first { $0.name == name }?.value.flatMap(UUID.init(uuidString:))
        }
        switch link.host {
        case "chat":
            guard let server = id("s"), let player = id("p") else { return nil }
            return .chat(server: server, player: player)
        case "feed":
            return id("s").map { .feed(server: $0) }
        default:
            return nil
        }
    }
}
