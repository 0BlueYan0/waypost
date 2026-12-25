import Foundation
import Observation
import WaypostKit

enum LinkState: Equatable {
    case connecting, online, offline, needsPairing, notAllowed
}

/// The one kind of event the feed is narrowed to, in the order of the menu.
enum EventFilter: CaseIterable {
    case all, chat, privateMessage, progress, death, presence, server

    func shows(_ type: EventType) -> Bool {
        switch self {
        case .all: true
        case .chat: type == .chat
        case .privateMessage: type == .msg
        case .progress: type == .advancement || type == .quest
        case .death: type == .death
        case .presence: type == .join || type == .leave
        case .server: type == .serverStart || type == .serverStop
        }
    }
}

/// What is on screen, as far as reading is concerned.
enum Screen: Equatable {
    case other, feed
    case chat(UUID)
}

/// One bubble of a conversation.
enum ThreadItem: Identifiable {
    case event(ServerEvent)
    case failed(FailedMessage)

    var id: String {
        switch self {
        case .event(let event): "event-\(event.seq)"
        case .failed(let message): "failed-\(message.id)"
        }
    }
}

struct Contact: Identifiable {
    let player: Player
    /// In the game when the server last said.
    let online: Bool
    /// The latest of the conversation, if there is one.
    let last: ThreadItem?
    let unread: Int

    var id: UUID { player.uuid }
}

struct TimelineRow: Identifiable {
    enum Kind {
        case day(Date)
        /// Everything below arrived while the app was not watching.
        case new
        case event(ServerEvent)
    }

    let id: String
    let kind: Kind
}

enum TimelineLogic {
    /// Oldest first. Of two events with one `seq`, the later argument wins.
    static func merge(_ older: [ServerEvent], _ recent: [ServerEvent]) -> [ServerEvent] {
        var bySeq: [Int64: ServerEvent] = [:]
        for event in older { bySeq[event.seq] = event }
        for event in recent { bySeq[event.seq] = event }
        return bySeq.values.sorted { $0.seq < $1.seq }
    }

    /// The oldest of what was missed: after `readUpTo`, and already on the server by `upTo`.
    /// `nil` when nothing as old as `readUpTo` is held, because older ones may then be missing.
    /// Gaps in `seq` say nothing: messages between others never reach this device.
    static func firstNew(_ events: [ServerEvent], after readUpTo: Int64?, upTo: Int64) -> Int64? {
        guard let readUpTo, readUpTo > 0, let oldest = events.first, oldest.seq <= readUpTo
        else { return nil }
        return events.first { $0.seq > readUpTo && $0.seq <= upTo }?.seq
    }

    /// The divider is drawn only when `events` reach back to `firstNew`.
    static func rows(
        _ events: [ServerEvent], filter: EventFilter, firstNew: Int64?, upTo: Int64,
        calendar: Calendar
    ) -> [TimelineRow] {
        var rows: [TimelineRow] = []
        var day: Date?
        var days = 0
        let reached = firstNew.map { new in events.first.map { $0.seq <= new } ?? false } ?? false
        var divided = !reached
        for event in events where filter.shows(event.type) {
            let date = Date(timeIntervalSince1970: Double(event.time) / 1000)
            let start = calendar.startOfDay(for: date)
            if start != day {
                day = start
                days += 1
                // The count keeps ids apart if a clock was set back.
                rows.append(TimelineRow(id: "day-\(start.timeIntervalSince1970)-\(days)", kind: .day(start)))
            }
            if !divided, let firstNew, event.seq >= firstNew {
                divided = true
                if event.seq <= upTo {
                    rows.append(TimelineRow(id: "new", kind: .new))
                }
            }
            rows.append(TimelineRow(id: "event-\(event.seq)", kind: .event(event)))
        }
        return rows
    }

    /// Whom to message about an event, or `nil` for yourself, which the server refuses.
    static func recipient(of event: ServerEvent, me: Player) -> String? {
        if event.type == .msg, event.player?.uuid == me.uuid {
            return event.to?.uuid == me.uuid ? nil : event.to?.name
        }
        return event.player?.uuid == me.uuid ? nil : event.player?.name
    }

    /// The compose field after picking a player, without losing what was typed.
    static func prefill(_ draft: String, to name: String) -> String {
        let words = draft.split(maxSplits: 2, omittingEmptySubsequences: true) { $0.isWhitespace }
        guard let first = words.first else { return "/msg \(name) " }
        guard first.hasPrefix("/") else { return "/msg \(name) \(draft)" }
        let private_ = ["/msg", "/tell", "/w"].contains(String(first))
        return "/msg \(name) \(private_ && words.count == 3 ? String(words[2]) : "")"
    }
}

/// What the screen of one server shows. A new pairing or another server gets a new model, so
/// late answers for the old one cannot reach it.
@MainActor @Observable
final class TimelineModel {
    static let limit = 256
    private static let pageSize = 50
    /// Further behind than this, the latest page replaces what is held instead of a replay.
    private static let replayLimit: Int64 = 2000
    /// How many events are laid out. All of them at once would make every update slow.
    private static let window = 200
    /// Between two questions about skins that players coming in set off.
    private static let skinsPause: TimeInterval = 30

    let server: SavedServer
    private(set) var events: [ServerEvent] = []
    private(set) var online: [Player] = []
    private(set) var link = LinkState.connecting {
        didSet {
            if link == .offline { lost = true }
            guard link == .online && lost else { return }
            lost = false
            onReconnect?()
        }
    }
    /// The server could not be reached, and has not been since. Kept while the app is away.
    private var lost = false
    private(set) var readUpTo: Int64?
    /// The highest `seq` that can count as missed. What comes after was seen as it arrived.
    private(set) var newUpTo: Int64 = 0
    private(set) var reachedStart = false
    private(set) var loadingOlder = false
    var filter = EventFilter.all
    /// The codes of the players' skins, for their heads. Cached with the timeline.
    private(set) var skins: [UUID: String] = [:]
    /// Waits between two questions about skins. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    /// Set by the views. What is shown here counts as read while the app is in front.
    var screen: Screen {
        get { shownScreen }
        set {
            guard newValue != shownScreen else { return }
            // What arrived while the old screen was up is read by it, not by the new one.
            flush()
            shownScreen = newValue
            enterScreen()
        }
    }
    private var shownScreen = Screen.other
    /// The upper bound asked for on this connection.
    private var bound: Int64 = 0
    /// The lowest `seq` on screen.
    private var floor: Int64 = 0
    let outbox: Outbox
    /// The field of the feed.
    var draft: String {
        get { outbox.draft(for: .feed) }
        set { outbox.setDraft(newValue, for: .feed) }
    }
    var sending: Bool { outbox.sending }
    @ObservationIgnored var onServerName: ((String) -> Void)?
    /// Called when the server is reached again after it could not be.
    @ObservationIgnored var onReconnect: (() -> Void)?

    private let token: String?
    /// `nil` for the demo, which leaves no file.
    private let cache: URL?
    private let makeTransport: TransportFactory
    private var timeline: Timeline
    /// Pages loaded by scrolling up, and what the cache dropped since. Never written to disk.
    private var older: [ServerEvent] = []
    private(set) var pending: [ServerEvent] = []
    private var connection: Task<Void, Never>?
    private var flushing: Task<Void, Never>?
    /// How long a batch is gathered. The tests make it long enough to still hold events.
    @ObservationIgnored var batchDelay = Duration.milliseconds(100)
    private var refreshing: Task<Void, Never>?
    private var statusStale = false
    private var askingSkins: Task<Void, Never>?
    private var skinsWanted = false
    private var skinsAsked: Date?
    /// Changes with every connect and disconnect. Work started before then is ignored.
    private var generation = 0
    private var discarded = false
    /// Changes when what is held is thrown away. Pages asked for before then no longer fit.
    private var history = 0
    /// Whether the server has answered the question asked before connecting, this time in front.
    private var answered = false

    init(
        server: SavedServer, token: String?, cache: URL?, seed: Timeline = Timeline(),
        makeTransport: @escaping TransportFactory, outbox: Outbox = Outbox()
    ) {
        self.server = server
        self.token = token
        self.cache = cache
        self.makeTransport = makeTransport
        self.outbox = outbox
        timeline =
            cache.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Timeline.self, from: $0) } ?? seed
        events = timeline.events
        online = timeline.lastOnline ?? []
        skins = timeline.skins ?? [:]
        showRecent()
        if token == nil { link = .needsPairing }
    }

    // MARK: Connection

    /// Called when the app comes to the front.
    func start() {
        guard connection == nil, !discarded, token != nil, link != .needsPairing else { return }
        generation += 1
        let generation = generation
        // Taken before the screen marks anything as read.
        let wasRead = timeline.lastReadSeq
        bound = 0
        answered = false
        // Until the server answers, only what is already here can have been missed.
        newUpTo = timeline.lastSeq
        readUpTo = wasRead
        link = .connecting
        let client = client { [weak self] up in await self?.connected(up, generation: generation) }
        connection = Task { [weak self] in
            await self?.run(client, wasRead: wasRead, generation: generation)
        }
        enterScreen()
    }

    /// Called when the app leaves the front, or another server is shown.
    func stop() {
        guard connection != nil else { return }
        generation += 1
        connection?.cancel()
        connection = nil
        refreshing?.cancel()
        refreshing = nil
        askingSkins?.cancel()
        askingSkins = nil
        flush()
        // What was waiting in the batch arrived while the screen was still up.
        markRead(screen)
        save()
    }

    /// Stops for good and never writes again, for a server that is being removed or replaced.
    func discard() {
        discarded = true
        stop()
    }

    private func client(
        _ report: @escaping @Sendable (Bool) async -> Void = { _ in }
    ) -> APIClient {
        APIClient(baseURL: server.address, token: token, transport: makeTransport(report))
    }

    private func run(_ client: APIClient, wasRead: Int64, generation: Int) async {
        do {
            try await client.follow(after: timeline.lastSeq) { [weak self] last in
                guard let self else { throw CancellationError() }
                return try await self.catchUp(
                    client, after: last, wasRead: wasRead, generation: generation)
            } receive: { [weak self] event in
                await self?.receive(event, generation: generation)
            }
        } catch {
            guard generation == self.generation else { return }
            _ = refused(error)
        }
    }

    /// Run before every connection: a restored or emptied server numbers its events from further
    /// back, and would never send this phone anything again, or has numbered other events the way
    /// this phone's were. Returns what to stream after.
    private func catchUp(
        _ client: APIClient, after last: Int64, wasRead: Int64, generation: Int
    ) async throws -> Int64 {
        // A whole page: newer kinds this version cannot read are left out of the answer.
        let page = try await events(client, limit: Self.pageSize, generation: generation)
        // What is still in the batch counts towards what this phone has seen.
        flush()
        // Zero for an empty page, which says nothing: old events expire but keep their numbers.
        let newest = page.map(\.seq).max() ?? 0
        // Only the first answer is history. After it, the stream brings whatever happened.
        if timeline.lastSeq == 0 && !answered {
            merge(page)
            // The history a new pairing starts with is not news.
            if timeline.lastReadSeq == 0 {
                timeline.lastReadSeq = timeline.lastSeq
                save()
            }
        } else if !page.isEmpty {
            // Asked in this order, so that a server whose numbers went back gets no second question.
            var restored = newest < timeline.lastSeq
            if !restored {
                restored = try await replaced(client, page: page, newest: newest, generation: generation)
            }
            if restored {
                startOver(with: page, newest: newest)
                return newest
            }
        }
        // Asked before the stream opens, so it cannot cover anything seen as it arrived. The
        // clocks of the phone and the server may disagree, so times cannot tell what was missed.
        if !answered && wasRead > 0 {
            bound = newest
            newUpTo = max(newUpTo, newest)
        }
        answered = true
        if newest - timeline.lastSeq > Self.replayLimit {
            skipAhead(to: page)
            return newest
        }
        return max(last, timeline.lastSeq)
    }

    /// A question asked before connecting, so its failure counts like that of the connection.
    private func events(
        _ client: APIClient, before: Int64? = nil, limit: Int, generation: Int
    ) async throws -> [ServerEvent] {
        let page: [ServerEvent]
        do {
            page = try await client.events(before: before, limit: limit)
        } catch {
            guard generation == self.generation else { throw CancellationError() }
            // A device already turned away stays so: not reaching the server takes nothing back.
            if link != .needsPairing && link != .notAllowed { link = .offline }
            throw error
        }
        guard generation == self.generation else { throw CancellationError() }
        return page
    }

    /// Whether the server now has something else under the number of the last event held, as after
    /// a backup was restored and played past it. One event is always read the same, and old ones
    /// expire without another taking their number, so no answer says nothing.
    private func replaced(
        _ client: APIClient, page: [ServerEvent], newest: Int64, generation: Int
    ) async throws -> Bool {
        guard let held = timeline.events.last, held.seq == timeline.lastSeq,
            let oldest = page.map(\.seq).min()
        else { return false }
        func differs(_ there: ServerEvent) -> Bool {
            there.time != held.time || there.type != held.type
        }
        // The page reaches back far enough to hold it. It was read once, so this version cannot
        // have left it out as unreadable.
        if oldest <= held.seq {
            return page.first { $0.seq == held.seq }.map(differs) ?? true
        }
        // Too far behind, the page replaces what is held anyway.
        guard newest - held.seq <= Self.replayLimit,
            let there = try await events(
                client, before: held.seq + 1, limit: 1, generation: generation
            ).first
        else { return false }
        // An earlier one means that the number is now something this player does not get to see.
        return there.seq < held.seq || (there.seq == held.seq && differs(there))
    }

    /// The server's numbers went back or were used again: nothing held here belongs to it any more,
    /// and this is a first connection again.
    private func startOver(with page: [ServerEvent], newest: Int64) {
        var fresh = Timeline()
        // Not numbered, and the next status replaces it.
        fresh.lastOnline = timeline.lastOnline
        fresh.skins = timeline.skins
        fresh.skinsTag = timeline.skinsTag
        fresh.lastReadSeq = newest
        outbox.restart(at: newest)
        readUpTo = newest
        newUpTo = newest
        bound = newest
        answered = true
        replace(with: fresh, page: page)
    }

    /// Too far behind to replay. The page is all that is kept, so that there is no gap; the rest
    /// comes back by scrolling up. The numbers still hold, and so does what was read.
    private func skipAhead(to page: [ServerEvent]) {
        var fresh = Timeline()
        fresh.lastOnline = timeline.lastOnline
        fresh.lastReadSeq = timeline.lastReadSeq
        fresh.readMessages = timeline.readMessages
        fresh.skins = timeline.skins
        fresh.skinsTag = timeline.skinsTag
        replace(with: fresh, page: page)
    }

    private func replace(with fresh: Timeline, page: [ServerEvent]) {
        history += 1
        timeline = fresh
        older = []
        reachedStart = false
        merge(page)
        showRecent()
    }

    /// Whether the server turned this device away, which retrying would not change.
    private func refused(_ error: any Error) -> Bool {
        switch error as? APIError {
        case .unauthorized: link = .needsPairing
        case .notAllowed: link = .notAllowed
        default: return false
        }
        online = []
        return true
    }

    private func connected(_ up: Bool, generation: Int) {
        guard generation == self.generation, link != .needsPairing else { return }
        if up {
            link = .online
            refreshStatus()
            askSkins(atOnce: true)
        } else if link != .notAllowed {
            link = .offline
        }
    }

    /// One request at a time, however many joins a replay brings.
    private func refreshStatus() {
        statusStale = true
        guard refreshing == nil else { return }
        let generation = generation
        let client = client()
        refreshing = Task { [weak self] in
            while let self, self.statusStale, generation == self.generation {
                self.statusStale = false
                do {
                    let status = try await client.status()
                    guard generation == self.generation else { return }
                    self.online = status.online
                    self.timeline.lastOnline = status.online
                    self.save()
                    self.onServerName?(status.server.name)
                } catch {
                    guard generation == self.generation else { return }
                    _ = self.refused(error)
                }
            }
            if let self, generation == self.generation { self.refreshing = nil }
        }
    }

    /// Every connection asks at once. After that, players coming in ask at most every 30 seconds,
    /// and one who has to wait is not forgotten.
    private func askSkins(atOnce: Bool = false) {
        skinsWanted = true
        if atOnce {
            askingSkins?.cancel()
            askingSkins = nil
            skinsAsked = nil
        }
        guard askingSkins == nil else { return }
        let generation = generation
        let client = client()
        askingSkins = Task { [weak self] in
            while let self, self.skinsWanted, !Task.isCancelled {
                if let asked = self.skinsAsked {
                    let left = Self.skinsPause - self.outbox.now().timeIntervalSince(asked)
                    // Not more than the whole pause, should the clock have been set back.
                    if left > 0 {
                        try? await self.pause(.seconds(min(left, Self.skinsPause)))
                    }
                    guard !Task.isCancelled else { return }
                }
                self.skinsWanted = false
                self.skinsAsked = self.outbox.now()
                do {
                    let list = try await client.skins(etag: self.timeline.skinsTag)
                    guard !Task.isCancelled, generation == self.generation else { return }
                    if let list { self.keep(list.skins, tag: list.etag) }
                } catch {
                    guard !Task.isCancelled, generation == self.generation else { return }
                    // An older mod has no skins. Any other failure leaves what is held.
                    if error as? APIError == .server(status: 404) { self.keep([:], tag: nil) }
                    _ = self.refused(error)
                }
            }
            if let self, !Task.isCancelled { self.askingSkins = nil }
        }
    }

    private func keep(_ new: [UUID: String], tag: String?) {
        skins = new
        timeline.skins = new
        timeline.skinsTag = tag
        save()
    }

    // MARK: Events

    /// A replay can bring thousands of events, so they are taken in batches.
    private func receive(_ event: ServerEvent, generation: Int) {
        guard generation == self.generation else { return }
        pending.append(event)
        if event.type == .join || event.type == .leave { refreshStatus() }
        // Someone coming in may have no head yet, or wear another skin now.
        if event.type == .join { askSkins() }
        guard flushing == nil else { return }
        let delay = batchDelay
        flushing = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        flushing?.cancel()
        flushing = nil
        guard !pending.isEmpty else { return }
        merge(pending)
        pending = []
    }

    private func merge(_ new: [ServerEvent]) {
        let before = timeline.events
        timeline.merge(new)
        removeEchoed(new)
        if let first = timeline.events.first?.seq {
            // Keeps what the 2,000 limit pushed out on screen, with no gap after older pages.
            older = TimelineLogic.merge(older, (before + new).filter { $0.seq < first })
        }
        events = TimelineLogic.merge(older, timeline.events)
        // Seen as it arrives, and the app may be killed without `stop`. The divider uses
        // `readUpTo`, which stays as it was.
        if connection != nil { markRead(screen) }
        save()
    }

    private func save() {
        guard !discarded, let cache, let data = try? JSONEncoder().encode(timeline) else { return }
        // Private messages are in here: unreadable until the phone was unlocked once.
        try? data.write(to: cache, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Reading

    private func markRead(_ screen: Screen) {
        switch screen {
        case .other: break
        case .feed: timeline.lastReadSeq = timeline.lastSeq
        case .chat(let peer):
            guard unread(from: peer) > 0 else { return }
            var read = timeline.readMessages ?? [:]
            read[peer.uuidString.lowercased()] = timeline.lastSeq
            timeline.readMessages = read
        }
    }

    /// Nothing is read while the app is not in front, which is when there is no connection.
    private func enterScreen() {
        guard connection != nil else { return }
        if screen == .feed {
            readUpTo = timeline.lastReadSeq
            newUpTo = max(bound, timeline.lastSeq)
        }
        markRead(screen)
        save()
    }

    private func isUnread(_ event: ServerEvent) -> Bool {
        guard event.seq > timeline.lastReadSeq, event.player?.uuid != server.player.uuid else {
            return false
        }
        guard event.type == .msg, let sender = event.player?.uuid else { return true }
        return event.seq > timeline.readMessages?[sender.uuidString.lowercased()] ?? 0
    }

    /// Events not seen on the feed or, for private messages, in their conversation.
    var feedUnread: Int { events.count(where: isUnread) }

    func unread(from peer: UUID) -> Int {
        messages(with: peer).count { $0.player?.uuid == peer && isUnread($0) }
    }

    // MARK: Conversations

    /// The other side of a private message of this player, `nil` for everything else.
    private func peer(of event: ServerEvent) -> Player? {
        guard event.type == .msg, let from = event.player, let to = event.to else { return nil }
        let me = server.player.uuid
        if from.uuid == me { return to.uuid == me ? nil : to }
        return to.uuid == me ? from : nil
    }

    private func messages(with peer: UUID) -> [ServerEvent] {
        events.filter { self.peer(of: $0)?.uuid == peer }
    }

    func thread(with peer: UUID) -> [ThreadItem] {
        messages(with: peer).map(ThreadItem.event)
            + outbox.failed.filter { $0.peer == peer }.map(ThreadItem.failed)
    }

    /// Those in the game and those with a conversation, the latest conversation first.
    var contacts: [Contact] {
        var players: [UUID: Player] = [:]
        var latest: [UUID: ServerEvent] = [:]
        for event in events {
            guard let other = peer(of: event) else { continue }
            players[other.uuid] = other
            latest[other.uuid] = event
        }
        for player in online where player.uuid != server.player.uuid { players[player.uuid] = player }
        var failed: [UUID: FailedMessage] = [:]
        for message in outbox.failed {
            guard let peer = message.peer else { continue }
            failed[peer] = message
            // Someone only seen in chat or joining, who is neither online nor written with.
            if players[peer] == nil { players[peer] = seenPlayers.first { $0.uuid == peer } }
        }
        let inGame = Set(online.map(\.uuid))
        let contacts = players.values.map { player -> (Contact, Int64) in
            let event = latest[player.uuid]
            var last = event.map(ThreadItem.event)
            var at = event?.seq ?? 0
            if let message = failed[player.uuid] {
                last = .failed(message)
                at = max(at, message.after)
            }
            let contact = Contact(
                player: player, online: inGame.contains(player.uuid), last: last,
                unread: unread(from: player.uuid))
            return (contact, at)
        }
        return contacts.sorted {
            $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.player.name.lowercased() < $1.0.player.name.lowercased()
        }.map(\.0)
    }

    /// What the television of the home screen shows.
    var lastActivity: ServerEvent? { events.last { $0.type != .chat && $0.type != .msg } }

    /// Every player name seen, which death messages must not translate.
    var playerNames: Set<String> {
        Set(events.flatMap { [$0.player?.name, $0.to?.name].compactMap(\.self) } + online.map(\.name))
    }

    func rows(calendar: Calendar) -> [TimelineRow] {
        // Looked for in everything held, so that the screen's window does not move the divider.
        TimelineLogic.rows(
            shown, filter: filter,
            firstNew: TimelineLogic.firstNew(events, after: readUpTo, upTo: newUpTo), upTo: newUpTo,
            calendar: calendar)
    }

    var shown: [ServerEvent] { Array(events.drop { $0.seq < floor }) }

    /// Called for a reader at the bottom, who needs no more than the latest ones.
    func showRecent() {
        floor = events.suffix(Self.window).first?.seq ?? 0
    }

    /// Whether there is anything to show above what is on screen.
    var hasOlder: Bool {
        if let first = events.first, first.seq < floor { return true }
        return !reachedStart && link == .online && !events.isEmpty
    }

    /// Scrolling to the top loads more only without a filter. A filter can leave the top in
    /// sight however much is loaded, which would fetch the whole history.
    var loadsByItself: Bool { filter == .all && !reachedStart }

    /// `whenStill` returns once rows may be put above the reader without moving what they see.
    func loadOlder(whenStill: @MainActor () async -> Void = {}) async {
        guard !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        let history = history
        // What is already in memory comes first.
        if let first = events.first, first.seq < floor {
            await whenStill()
            guard history == self.history else { return }
            let above = events.prefix { $0.seq < floor }
            floor = above.suffix(Self.pageSize).first?.seq ?? 0
            return
        }
        guard !reachedStart, link != .needsPairing, let oldest = events.first?.seq else { return }
        do {
            let page = try await client().events(before: oldest, limit: Self.pageSize)
            await whenStill()
            guard history == self.history else { return }
            if page.isEmpty { reachedStart = true }
            // A skip ahead can leave the echo of a bubble to be found up here.
            removeEchoed(page.sorted { $0.seq < $1.seq })
            older = TimelineLogic.merge(older, page)
            events = TimelineLogic.merge(older, timeline.events)
            floor = events.first?.seq ?? 0
        } catch {
            _ = refused(error)
        }
    }

    // MARK: Sending

    private var message: OutgoingMessage? { OutgoingMessage.parse(draft) }

    var unsupported: Bool { message == .unsupportedCommand }

    /// How many UTF-16 units too many, counted like the server does.
    var overLimit: Int {
        switch message {
        case .chat(let text), .msg(_, let text): max(0, text.utf16.count - Self.limit)
        default: 0
        }
    }

    var canSend: Bool { message.map(canSend) ?? false }

    func canSend(_ message: OutgoingMessage) -> Bool {
        let parts: [String]
        switch message {
        case .chat(let text): parts = [text]
        case .msg(let to, let text): parts = [text, to]
        case .unsupportedCommand: return false
        }
        return link == .online && !sending && outbox.secondsLeft == 0
            && parts[0].utf16.count <= Self.limit
            && !parts.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Sends what is in the field of the feed.
    func send() async {
        guard let message else { return }
        await send(message, from: .feed)
    }

    /// The field of `key` is emptied once the message is sent or has become a failed one.
    func send(_ message: OutgoingMessage, from key: DraftKey) async {
        guard canSend(message) else { return }
        let outbox = outbox
        let typed = outbox.draft(for: key)
        let recipient = outbox.newRecipient
        let peer = receiver(of: message, from: key)
        // Taken before it leaves: the event it becomes can arrive before the answer does.
        let after = max(timeline.lastSeq, pending.map(\.seq).max() ?? 0)
        let restarts = outbox.restarts
        outbox.reject(key, nil)
        switch await deliver(message) {
        case .refused:
            return
        case .wait(let seconds):
            // The text stays. With a time to wait, the countdown says why.
            if seconds == nil { outbox.reject(key, .rateLimited) }
            return
        case .tooLong:
            outbox.reject(key, .tooLong)
            return
        case .failed(let failure):
            outbox.failed.append(
                FailedMessage(
                    message: message, peer: peer, origin: key, failure: failure,
                    after: outbox.restarts == restarts ? after : outbox.restartedAt))
            removeEchoed(events)
        case .sent:
            break
        }
        filter = .all
        // What was typed while waiting stays.
        guard outbox.draft(for: key) == typed else { return }
        outbox.setDraft("", for: key)
        if key == .newMessage && outbox.newRecipient == recipient { outbox.newRecipient = "" }
    }

    /// Sends a failed message again.
    func retry(_ id: UUID) async {
        let outbox = outbox
        guard let failed = outbox.failed.first(where: { $0.id == id }), canSend(failed.message)
        else { return }
        // Wherever the bubble can be seen, and where it was typed.
        var places: Set<DraftKey> = [.feed, failed.origin]
        if let peer = failed.peer { places.insert(.chat(peer)) }
        for place in places { outbox.reject(place, nil) }
        let message = failed.message
        let result = await deliver(message)
        if case .sent = result { filter = .all }
        // Its event may have taken the bubble away while the answer was still coming.
        guard let index = outbox.failed.firstIndex(where: { $0.id == id }) else { return }
        switch result {
        case .sent:
            outbox.failed.remove(at: index)
        case .failed(let failure):
            outbox.failed[index].failure = failure
        case .wait(let seconds):
            if seconds == nil { for place in places { outbox.reject(place, .rateLimited) } }
        case .tooLong:
            for place in places { outbox.reject(place, .tooLong) }
        case .refused:
            break
        }
    }

    /// Whether the bubble shown in `place` offers to send again, rather than to correct it.
    /// Someone who wrote before exists, and only has to be back.
    func retries(_ failed: FailedMessage, in place: DraftKey) -> Bool {
        switch failed.failure {
        case .undelivered: return true
        case .rejected: return false
        case .unknownPlayer:
            guard case .chat(let peer) = place else { return false }
            return messages(with: peer).contains { $0.player?.uuid == peer }
        }
    }

    /// An answer can be lost after the server took the message. Its event then comes down the
    /// stream, and the bubble would get it sent a second time.
    private func removeEchoed(_ new: [ServerEvent]) {
        for event in new
        where event.source == "app" && event.player?.uuid == server.player.uuid
            && !outbox.echoed.contains(event.seq)
        {
            guard let index = outbox.failed.firstIndex(where: { isEcho(event, of: $0) }) else { continue }
            outbox.failed.remove(at: index)
            outbox.echoed.insert(event.seq)
        }
    }

    private func isEcho(_ event: ServerEvent, of failed: FailedMessage) -> Bool {
        guard failed.failure == .undelivered, event.seq > failed.after, let echoed = event.text
        else { return false }
        let text: String
        switch failed.message {
        case .chat(let typed):
            guard event.type == .chat else { return false }
            text = typed
        case .msg(let name, let typed):
            guard event.type == .msg, let to = event.to else { return false }
            // Without a known player there is only the name to go by.
            guard failed.peer.map({ $0 == to.uuid }) ?? (to.name.lowercased() == name.lowercased())
            else { return false }
            text = typed
        case .unsupportedCommand:
            return false
        }
        return Self.cleaned(text) == Self.cleaned(echoed)
    }

    /// What the server does to a text, see `clean` in the mod: no `§`, line breaks or control
    /// characters.
    nonisolated static func cleaned(_ text: String) -> [Unicode.Scalar] {
        text.unicodeScalars.filter {
            switch $0.value {
            case 0..<0x20, 0x7F...0x9F, 0xA7, 0x2028, 0x2029: false
            default: true
            }
        }
    }

    /// Puts a failed message back into the field to correct it, and says which field.
    @discardableResult
    func edit(_ id: UUID, in place: DraftKey) -> DraftKey? {
        // While it is on its way, taking it back could get it sent twice.
        guard !sending, let index = outbox.failed.firstIndex(where: { $0.id == id }) else { return nil }
        let failed = outbox.failed.remove(at: index)
        let (message, failure) = (failed.message, failed.failure)
        switch message {
        case .chat(let text):
            outbox.setDraft(text, for: .feed)
            return .feed
        case .msg(let to, let text):
            if place == .feed {
                outbox.setDraft("/msg \(to) \(text)", for: .feed)
                return .feed
            }
            // Turned down by a conversation: the player is there, so it is corrected in place.
            if case .chat = place, failure == .rejected {
                outbox.setDraft(text, for: place)
                return place
            }
            outbox.newRecipient = to
            outbox.setDraft(text, for: .newMessage)
            return .newMessage
        case .unsupportedCommand:
            return nil
        }
    }

    /// The conversation a private message belongs to. Names are only matched here, when the
    /// message leaves; everything afterwards compares UUIDs.
    private func receiver(of message: OutgoingMessage, from key: DraftKey) -> UUID? {
        guard case .msg(let name, _) = message else { return nil }
        if case .chat(let peer) = key { return peer }
        // The server ignores case in names, so this does too.
        return seenPlayers.first {
            $0.uuid != server.player.uuid && $0.name.lowercased() == name.lowercased()
        }?.uuid
    }

    /// Everyone online or in an event, the latest name of each first.
    private var seenPlayers: [Player] {
        online + events.reversed().flatMap { [$0.player, $0.to].compactMap(\.self) }
    }

    private enum Delivery {
        case sent, refused, tooLong
        case wait(seconds: Int?)
        case failed(Failure)
    }

    private func deliver(_ message: OutgoingMessage) async -> Delivery {
        let client = client()
        let outbox = outbox
        outbox.sending = true
        defer { outbox.sending = false }
        do {
            switch message {
            case .chat(let text): try await client.sendChat(text)
            case .msg(let to, let text): try await client.sendMsg(to: to, text)
            case .unsupportedCommand: return .refused
            }
            return .sent
        } catch {
            if refused(error) { return .refused }
            switch error as? APIError {
            case .rateLimited(let seconds):
                if let seconds { outbox.availableAt = outbox.now().addingTimeInterval(Double(seconds)) }
                return .wait(seconds: seconds)
            case .tooLong: return .tooLong
            case .unknownPlayer: return .failed(.unknownPlayer)
            case .badRequest: return .failed(.rejected)
            default: return .failed(.undelivered)
            }
        }
    }
}
