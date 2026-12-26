import Foundation

public enum PushState: String, Decodable, Sendable {
    case off, on
    /// The notification service no longer knows the address.
    case failed
}

/// What a device is notified about. The defaults are those of the design.
public struct PushSettings: Codable, Hashable, Sendable {
    public var msg: Bool
    public var mention: Bool
    public var follow: Bool
    public var death: Bool
    public var advancement: Bool
    public var quest: Bool
    public var followed: [Player]

    public init(
        msg: Bool = true, mention: Bool = true, follow: Bool = true, death: Bool = false,
        advancement: Bool = false, quest: Bool = false, followed: [Player] = []
    ) {
        self.msg = msg
        self.mention = mention
        self.follow = follow
        self.death = death
        self.advancement = advancement
        self.quest = quest
        self.followed = followed
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        msg = try fields.decode(Bool.self, forKey: .msg)
        mention = try fields.decode(Bool.self, forKey: .mention)
        follow = try fields.decode(Bool.self, forKey: .follow)
        death = try fields.decode(Bool.self, forKey: .death)
        advancement = try fields.decode(Bool.self, forKey: .advancement)
        // A mod from before there were quests does not have it.
        quest = try fields.decodeIfPresent(Bool.self, forKey: .quest) ?? false
        followed = try fields.decode([Player].self, forKey: .followed)
    }
}

/// The printed and reflected forms leave out the address, which lets anyone send to the phone.
public struct PushStatus: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// The ways this server can send. Apps leave out those they do not know.
    public let methods: [String]
    /// Whether the server can tell about finished quests.
    public let knowsQuests: Bool
    public let state: PushState
    public let url: String?
    /// The defaults while notifications are off, as the server has none then.
    public let settings: PushSettings

    private enum CodingKeys: CodingKey { case methods, kinds, state, url }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        methods = try fields.decode([String].self, forKey: .methods)
        knowsQuests =
            try fields.decodeIfPresent([String].self, forKey: .kinds)?.contains("quest") ?? false
        state = try fields.decode(PushState.self, forKey: .state)
        url = try fields.decodeIfPresent(String.self, forKey: .url)
        settings = state == .off ? PushSettings() : try PushSettings(from: decoder)
    }

    public var description: String { "PushStatus(state: \(state), methods: \(methods))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["methods": methods, "state": state, "settings": settings])
    }
}

/// The body of a new set of settings, or of a test, which has none.
struct PushRequest: Encodable {
    let url: String?
    let language: String
    let settings: PushSettings?

    private enum CodingKeys: CodingKey { case method, url, language }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode("bark", forKey: .method)
        // Left out, not null: the server then keeps the address it has.
        try fields.encodeIfPresent(url, forKey: .url)
        try fields.encode(language, forKey: .language)
        try settings?.encode(to: encoder)
    }
}
