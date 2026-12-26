import Foundation

/// An answer that is asked for again with its `etag`.
public struct Tagged<Value: Sendable>: Sendable {
    public let value: Value
    public let etag: String?
    /// As it came, to keep on the phone.
    public let data: Data
}

/// Everything needed to draw the chapters. Without the quests that are still secret.
public struct QuestBook: Decodable, Hashable, Sendable {
    public let groups: [QuestGroup]
    public let chapters: [QuestChapter]
}

public struct QuestGroup: Decodable, Hashable, Sendable {
    public let id: String
    public let title: String?
}

public struct QuestChapter: Decodable, Hashable, Sendable {
    public let id: String
    public let title: String?
    /// `nil` for the chapters that come before all groups.
    public let group: String?
    public let quests: [Quest]
    public let links: [QuestLink]

    private enum CodingKeys: CodingKey { case id, title, group, quests, links }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        title = try fields.decodeIfPresent(String.self, forKey: .title)
        group = try fields.decodeIfPresent(String.self, forKey: .group)
        quests = try fields.decode([Quest].self, forKey: .quests)
        links = try fields.decodeIfPresent([QuestLink].self, forKey: .links) ?? []
    }
}

public enum QuestShape: String, Decodable, CaseIterable, Sendable {
    case circle, square, rsquare, diamond, pentagon, hexagon, octagon, gear, heart, none

    public init(from decoder: any Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        self = QuestShape(rawValue: name) ?? .circle
    }
}

public struct Quest: Decodable, Hashable, Sendable {
    public let id: String
    public let title: String?
    /// The centre, in the units of the game. `y` grows downwards.
    public let x, y: Double
    public let size: Double
    public let shape: QuestShape
    /// The quests before this one, which can be in another chapter.
    public let needs: [String]
    /// How many of `needs` it takes. `nil` for all of them.
    public let enough: Int?
    /// Those of `needs` to draw a line to.
    public let lines: [String]
    /// The name of its picture.
    public let icon: String?

    private enum CodingKeys: CodingKey { case id, title, x, y, size, shape, needs, enough, lines, icon }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        title = try fields.decodeIfPresent(String.self, forKey: .title)
        x = try fields.decode(Double.self, forKey: .x)
        y = try fields.decode(Double.self, forKey: .y)
        size = try fields.decode(Double.self, forKey: .size)
        shape = try fields.decode(QuestShape.self, forKey: .shape)
        needs = try fields.decode([String].self, forKey: .needs)
        enough = try fields.decodeIfPresent(Int.self, forKey: .enough)
        lines = try fields.decodeIfPresent([String].self, forKey: .lines) ?? needs
        icon = try fields.decodeIfPresent(String.self, forKey: .icon)
    }
}

/// A place where a chapter shows the quest of another chapter again.
public struct QuestLink: Decodable, Hashable, Sendable {
    public let id: String
    public let quest: String
    public let x, y: Double
    public let size: Double
    public let shape: QuestShape
}

/// What the quests of one chapter say.
public struct QuestDetails: Decodable, Hashable, Sendable {
    /// The chapter.
    public let id: String
    public let quests: [QuestDetail]
}

public struct QuestDetail: Decodable, Hashable, Sendable {
    /// What the game does not show the player yet.
    public enum Hidden: String, Sendable {
        case text, all
    }

    public let id: String
    public let repeats: Bool
    public let isOptional: Bool
    public let hidden: Hidden?
    public let tasks: [QuestTask]
    public let rewards: [QuestReward]
    public let text: [QuestParagraph]

    private enum CodingKeys: String, CodingKey {
        case id, repeats = "repeat", isOptional = "optional", hidden, tasks, rewards, text
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        repeats = try fields.decodeIfPresent(Bool.self, forKey: .repeats) ?? false
        isOptional = try fields.decodeIfPresent(Bool.self, forKey: .isOptional) ?? false
        hidden = try fields.decodeIfPresent(String.self, forKey: .hidden)
            // A word of a newer server hides something too, so nothing is claimed to be all.
            .map { Hidden(rawValue: $0) ?? .all }
        tasks = try fields.decodeIfPresent([QuestTask].self, forKey: .tasks) ?? []
        rewards = try fields.decodeIfPresent([QuestReward].self, forKey: .rewards) ?? []
        text = try fields.decodeIfPresent([QuestParagraph].self, forKey: .text) ?? []
    }
}

public struct QuestTask: Decodable, Hashable, Sendable {
    public enum Kind: String, Decodable, Sendable {
        case item, kill
        /// Being somewhere.
        case go
        /// An advancement.
        case goal
        /// Ticked by the player.
        case check
        case other

        public init(from decoder: any Decoder) throws {
            let name = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: name) ?? .other
        }
    }

    public let type: Kind
    public let title: String?
    public let icon: String?
    public let max: Int64
}

public struct QuestReward: Decodable, Hashable, Sendable {
    public enum Kind: String, Decodable, Sendable {
        case item, xp, levels, random, choice, other

        public init(from decoder: any Decoder) throws {
            let name = try decoder.singleValueContainer().decode(String.self)
            self = Kind(rawValue: name) ?? .other
        }
    }

    public let type: Kind
    public let title: String?
    public let icon: String?
    public let count: Int64?
}

/// The colors a text of the game can have.
public enum GameColor: String, CaseIterable, Sendable {
    case black, darkBlue = "dark_blue", darkGreen = "dark_green", darkAqua = "dark_aqua"
    case darkRed = "dark_red", darkPurple = "dark_purple", gold, gray, darkGray = "dark_gray"
    case blue, green, aqua, red, lightPurple = "light_purple", yellow, white
}

public enum QuestParagraph: Decodable, Hashable, Sendable {
    case runs([QuestRun])
    case divider

    private enum CodingKeys: CodingKey { case runs, divider }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if try fields.decodeIfPresent(Bool.self, forKey: .divider) == true {
            self = .divider
        } else {
            self = .runs(try fields.decodeIfPresent([QuestRun].self, forKey: .runs) ?? [])
        }
    }
}

public struct QuestRun: Decodable, Hashable, Sendable {
    public let text: String
    /// `nil` for the color of the surroundings.
    public let color: GameColor?
    public let isBold: Bool
    public let isItalic: Bool

    private enum CodingKeys: String, CodingKey {
        case text = "t", color = "c", isBold = "b", isItalic = "i"
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        text = try fields.decode(String.self, forKey: .text)
        color = try fields.decodeIfPresent(String.self, forKey: .color)
            .flatMap(GameColor.init(rawValue:))
        isBold = try fields.decodeIfPresent(Bool.self, forKey: .isBold) ?? false
        isItalic = try fields.decodeIfPresent(Bool.self, forKey: .isItalic) ?? false
    }
}

/// How far the team of the player is. A quest in none of the lists cannot be started yet.
public struct QuestProgress: Decodable, Hashable, Sendable {
    public struct Half: Decodable, Hashable, Sendable {
        public let id: String
        /// 0 to 100.
        public let percent: Int
        /// Of each task, in the order of `QuestDetail.tasks`.
        public let tasks: [Int64]
        /// Something before it is still missing.
        public let isLocked: Bool

        private enum CodingKeys: String, CodingKey {
            case id, percent, tasks, isLocked = "locked"
        }

        public init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            percent = try fields.decode(Int.self, forKey: .percent)
            tasks = try fields.decode([Int64].self, forKey: .tasks)
            isLocked = try fields.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        }
    }

    /// Changes whenever the book or a chapter would be answered differently. Not an `etag`.
    public let book: String
    public let done: Set<String>
    /// Those of `done` with a reward this player has not taken yet.
    public let unclaimed: Set<String>
    public let open: Set<String>
    public let half: [Half]
}
