import Foundation
import WaypostKit

/// What a map is called in the app. The three of the game have their own words in each language.
enum MapName: Hashable {
    case overworld, nether, end
    case other(String)
}

enum MapNames {
    /// The dimension of a name BlueMap made up itself, such as `world (aether:the_aether)`.
    /// `nil` for a name the owner of the server chose, which may have brackets too, so what is in
    /// them has to read like the id of a dimension.
    static func dimension(of name: String) -> String? {
        let pattern = #/.+ \((overworld|the_nether|the_end|[a-z0-9_.\-]+:[a-z0-9_.\-/]+)\)/#
        guard let match = name.wholeMatch(of: pattern) else { return nil }
        let id = String(match.1)
        return id.hasPrefix("minecraft:") ? String(id.dropFirst("minecraft:".count)) : id
    }

    /// By the id of the map. Maps whose tidied names are the same keep their own, or they could
    /// not be told apart.
    static func show(_ maps: [ServerMap]) -> [String: MapName] {
        let tidied = maps.map(tidy)
        let counts = Dictionary(tidied.map { ($0, 1) }, uniquingKeysWith: +)
        return Dictionary(
            zip(maps, tidied).map { map, name in
                (map.id, counts[name] == 1 ? name : .other(map.name))
            },
            uniquingKeysWith: { first, _ in first })
    }

    private static func tidy(_ map: ServerMap) -> MapName {
        guard let dimension = dimension(of: map.name) else { return .other(map.name) }
        switch dimension {
        case "overworld": return .overworld
        case "the_nether": return .nether
        case "the_end": return .end
        default:
            let path = dimension.split(separator: ":").last ?? ""
            let words = path.split { $0 == "_" || $0 == "/" }
            return .other(words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " "))
        }
    }
}
