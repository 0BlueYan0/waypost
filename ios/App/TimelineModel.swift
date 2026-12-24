import Foundation
import Observation
import WaypostKit

enum LinkState: Equatable {
    case connecting, online, offline, needsPairing, notAllowed
}

enum EventCategory: String, CaseIterable {
    case chat, privateMessage, presence, death, progress

    init(_ type: EventType) {
        self =
            switch type {
            case .chat: .chat
            case .msg: .privateMessage
            case .join, .leave, .serverStart, .serverStop: .presence
            case .death: .death
            case .advancement, .quest: .progress
            }
    }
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
        _ events: [ServerEvent], hidden: Set<EventCategory>, firstNew: Int64?, upTo: Int64,
        calendar: Calendar
    ) -> [TimelineRow] {
        var rows: [TimelineRow] = []
        var day: Date?
        var days = 0
        let reached = firstNew.map { new in events.first.map { $0.seq <= new } ?? false } ?? false
        var divided = !reached
        for event in events where !hidden.contains(EventCategory(event.type)) {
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

/// The compose field of one server. It outlives the screen's model, so that switching servers or
/// pairing again neither loses the text nor lets a message still on its way be sent twice.
@MainActor @Observable
final class Composer {
    var draft = ""
    var sending = false
    var sendError: SendError?
}

enum SendError: Equatable {
    case unknownPlayer(String)
    case tooLong, rateLimited, failed
}

/// What the screen of one server shows. A new pairing or another server gets a new model, so
/// late answers for the old one cannot reach it.
@MainActor @Observable
final class TimelineModel {
    static let limit = 256
    private static let pageSize = 50
    /// How many events are laid out. All of them at once would make every update slow.
    private static let window = 200

    let server: SavedServer
    private(set) var events: [ServerEvent] = []
    private(set) var online: [Player] = []
    private(set) var link = LinkState.connecting
    private(set) var readUpTo: Int64?
    /// The highest `seq` that can count as missed. What comes after was seen as it arrived.
    private(set) var newUpTo: Int64 = 0
    private(set) var reachedStart = false
    private(set) var loadingOlder = false
    var hidden: Set<EventCategory> = []
    /// The lowest `seq` on screen.
    private var floor: Int64 = 0
    private let composer: Composer
    var draft: String {
        get { composer.draft }
        set {
            guard newValue != composer.draft else { return }
            composer.draft = newValue
            composer.sendError = nil
        }
    }
    var sending: Bool { composer.sending }
    var sendError: SendError? { composer.sendError }
    @ObservationIgnored var onServerName: ((String) -> Void)?

    private let token: String?
    private let cache: URL
    private let makeTransport: TransportFactory
    private var timeline: Timeline
    /// Pages loaded by scrolling up, and what the cache dropped since. Never written to disk.
    private var older: [ServerEvent] = []
    private var pending: [ServerEvent] = []
    private var connection: Task<Void, Never>?
    private var flushing: Task<Void, Never>?
    private var refreshing: Task<Void, Never>?
    private var statusStale = false
    /// Changes with every connect and disconnect. Work started before then is ignored.
    private var generation = 0
    private var discarded = false

    init(
        server: SavedServer, token: String?, cache: URL,
        makeTransport: @escaping TransportFactory, composer: Composer = Composer()
    ) {
        self.server = server
        self.token = token
        self.cache = cache
        self.makeTransport = makeTransport
        self.composer = composer
        timeline =
            (try? Data(contentsOf: cache)).flatMap { try? JSONDecoder().decode(Timeline.self, from: $0) }
            ?? Timeline()
        events = timeline.events
        showRecent()
        if token == nil { link = .needsPairing }
    }

    // MARK: Connection

    /// Called when the app comes to the front.
    func start() {
        guard connection == nil, !discarded, token != nil, link != .needsPairing else { return }
        generation += 1
        let generation = generation
        readUpTo = timeline.lastReadSeq
        // Until the server answers, only what is already here can have been missed.
        newUpTo = timeline.lastSeq
        link = .connecting
        let client = client { [weak self] up in await self?.connected(up, generation: generation) }
        connection = Task { [weak self] in await self?.run(client, generation: generation) }
    }

    /// Called when the app leaves the front, or another server is shown.
    func stop() {
        guard connection != nil else { return }
        generation += 1
        connection?.cancel()
        connection = nil
        refreshing?.cancel()
        refreshing = nil
        flush()
        timeline.lastReadSeq = timeline.lastSeq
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

    private func run(_ client: APIClient, generation: Int) async {
        var wait = 1
        while timeline.lastSeq == 0 {
            do {
                let page = try await client.events(before: nil, limit: Self.pageSize)
                guard generation == self.generation else { return }
                merge(page)
                break
            } catch {
                guard generation == self.generation, !refused(error) else { return }
                link = .offline
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                wait = min(wait * 2, 30)
            }
        }
        // Asked before the stream opens, so it cannot cover anything seen as it arrived. The
        // clocks of the phone and the server may disagree, so times cannot tell what was missed.
        while let readUpTo, readUpTo > 0 {
            do {
                // A whole page: newer kinds this version cannot read are left out of the answer.
                let latest = try await client.events(before: nil, limit: Self.pageSize)
                guard generation == self.generation else { return }
                newUpTo = max(newUpTo, latest.map(\.seq).max() ?? 0)
                break
            } catch {
                guard generation == self.generation, !refused(error) else { return }
                link = .offline
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                wait = min(wait * 2, 30)
            }
        }
        do {
            for try await event in client.stream(after: timeline.lastSeq) {
                guard generation == self.generation else { return }
                receive(event)
            }
        } catch {
            guard generation == self.generation else { return }
            _ = refused(error)
        }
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
        } else if link != .notAllowed {
            link = .offline
            online = []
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
                    self.onServerName?(status.server.name)
                } catch {
                    guard generation == self.generation else { return }
                    _ = self.refused(error)
                }
            }
            if let self, generation == self.generation { self.refreshing = nil }
        }
    }

    // MARK: Events

    /// A replay can bring thousands of events, so they are taken in batches.
    private func receive(_ event: ServerEvent) {
        pending.append(event)
        if event.type == .join || event.type == .leave { refreshStatus() }
        guard flushing == nil else { return }
        flushing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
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
        if let first = timeline.events.first?.seq {
            // Keeps what the 2,000 limit pushed out on screen, with no gap after older pages.
            older = TimelineLogic.merge(older, (before + new).filter { $0.seq < first })
        }
        events = TimelineLogic.merge(older, timeline.events)
        // In the foreground it is seen as it arrives, and the app may be killed without `stop`.
        // The divider uses `readUpTo`, which stays as it was.
        if connection != nil { timeline.lastReadSeq = timeline.lastSeq }
        save()
    }

    private func save() {
        guard !discarded, let data = try? JSONEncoder().encode(timeline) else { return }
        // Private messages are in here: unreadable until the phone was unlocked once.
        try? data.write(to: cache, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Every player name seen, which death messages must not translate.
    var playerNames: Set<String> {
        Set(events.flatMap { [$0.player?.name, $0.to?.name].compactMap(\.self) } + online.map(\.name))
    }

    func rows(calendar: Calendar) -> [TimelineRow] {
        // Looked for in everything held, so that the screen's window does not move the divider.
        TimelineLogic.rows(
            shown, hidden: hidden,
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
    var loadsByItself: Bool { hidden.isEmpty && !reachedStart }

    /// `whenStill` returns once rows may be put above the reader without moving what they see.
    func loadOlder(whenStill: @MainActor () async -> Void = {}) async {
        guard !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        // What is already in memory comes first.
        if let first = events.first, first.seq < floor {
            await whenStill()
            let above = events.prefix { $0.seq < floor }
            floor = above.suffix(Self.pageSize).first?.seq ?? 0
            return
        }
        guard !reachedStart, link != .needsPairing, let oldest = events.first?.seq else { return }
        do {
            let page = try await client().events(before: oldest, limit: Self.pageSize)
            await whenStill()
            if page.isEmpty { reachedStart = true }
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

    var canSend: Bool {
        link == .online && !sending && overLimit == 0 && message != nil && !unsupported
    }

    func send() async {
        guard canSend, let message else { return }
        let sent = draft
        let client = client()
        composer.sending = true
        composer.sendError = nil
        defer { composer.sending = false }
        do {
            switch message {
            case .chat(let text): try await client.sendChat(text)
            case .msg(let to, let text): try await client.sendMsg(to: to, text)
            case .unsupportedCommand: return
            }
            // What was typed while waiting stays.
            if draft == sent { draft = "" }
        } catch {
            if refused(error) { return }
            switch (error as? APIError, message) {
            case (.unknownPlayer, .msg(let to, _)): composer.sendError = .unknownPlayer(to)
            case (.tooLong, _): composer.sendError = .tooLong
            case (.rateLimited, _): composer.sendError = .rateLimited
            default: composer.sendError = .failed
            }
        }
    }
}
