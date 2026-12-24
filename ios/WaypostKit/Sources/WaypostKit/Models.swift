import Foundation

public struct Player: Codable, Hashable, Sendable {
    public let uuid: UUID
    public let name: String
}

public enum EventType: String, Codable, Sendable {
    case join, leave, death, advancement, quest, chat, msg
    case serverStart = "server_start"
    case serverStop = "server_stop"
}

/// One line of the timeline. `protocol/README.md` says which fields each type has.
public struct ServerEvent: Codable, Hashable, Identifiable, Sendable {
    public let seq: Int64
    /// Milliseconds since 1970.
    public let time: Int64
    public let type: EventType
    public let player: Player?
    public let to: Player?
    public let text: String?
    public let key: String?
    public let args: [String]?
    /// A string, so that a new source does not make the whole event unreadable.
    public let source: String?

    public var id: Int64 { seq }
}

/// An event that may be of a type added after this version of the app. Such an event still has a
/// `seq` that resuming has to count. A broken event of a known type is an error.
struct ReceivedEvent: Decodable {
    let seq: Int64
    let event: ServerEvent?

    private enum CodingKeys: CodingKey { case seq, type }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        seq = try fields.decode(Int64.self, forKey: .seq)
        let type = try fields.decode(String.self, forKey: .type)
        event = EventType(rawValue: type) == nil ? nil : try ServerEvent(from: decoder)
    }
}

public struct ServerInfo: Codable, Hashable, Sendable {
    public let id: UUID
    public let name: String
}

public struct ServerStatus: Codable, Sendable {
    public let server: ServerInfo
    public let online: [Player]
}

/// The printed and reflected forms leave out the token, so it cannot end up in a log.
public struct PairResult: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let token: String
    public let player: Player
    public let server: ServerInfo

    public var description: String { "PairResult(player: \(player.name), server: \(server.name))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["player": player, "server": server]) }
}
