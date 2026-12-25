import Foundation

public struct ServerMap: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
}

/// Where the web map shows one player.
public struct MapPlayer: Decodable, Hashable, Sendable {
    public let player: Player
    /// The `id` of the map they are on.
    public let map: String
    public let x, y, z: Double

    private enum CodingKeys: CodingKey { case map, x, y, z }

    /// The server writes the player and the place as one flat object.
    public init(from decoder: any Decoder) throws {
        player = try Player(from: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        map = try fields.decode(String.self, forKey: .map)
        x = try fields.decode(Double.self, forKey: .x)
        y = try fields.decode(Double.self, forKey: .y)
        z = try fields.decode(Double.self, forKey: .z)
    }
}

public struct MapOverview: Decodable, Sendable {
    public let maps: [ServerMap]
    public let players: [MapPlayer]
}

/// The cookie which opens `/map/`. The printed and reflected forms leave it out, so it cannot end
/// up in a log.
public struct MapSession: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let cookie: String
    /// Seconds.
    public let maxAge: Int

    public var description: String { "MapSession(maxAge: \(maxAge))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["maxAge": maxAge]) }
}
