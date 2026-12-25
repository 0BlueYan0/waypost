import Foundation

/// The cached events of one server.
public struct Timeline: Codable, Sendable {
    private static let capacity = 2000

    /// Oldest first, at most 2,000.
    public private(set) var events: [ServerEvent] = []
    /// The highest `seq` seen, which is where the stream resumes.
    public var lastSeq: Int64 = 0
    public var lastReadSeq: Int64 = 0
    /// How far each conversation was read, by the other player's lowercase UUID.
    public var readMessages: [String: Int64]?
    /// Who was in the game when the server last said, to show while it cannot be reached.
    public var lastOnline: [Player]?

    /// The codes of the players' skins and the tag of that list, as the server last sent them.
    public var skins: [UUID: String]?
    public var skinsTag: String?

    public init() {}

    /// Takes events in any order, including ones already here.
    public mutating func merge(_ new: [ServerEvent]) {
        guard !new.isEmpty else { return }
        var bySeq = Dictionary(events.map { ($0.seq, $0) }, uniquingKeysWith: { _, last in last })
        for event in new {
            bySeq[event.seq] = event
            lastSeq = max(lastSeq, event.seq)
        }
        events = Array(bySeq.values.sorted { $0.seq < $1.seq }.suffix(Self.capacity))
    }
}
