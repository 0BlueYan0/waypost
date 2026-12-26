import Foundation
import Observation
import WaypostKit

/// What the notification page shows.
enum NoticePage: Equatable {
    /// The three steps.
    case setup
    /// Another address, while the old one keeps working.
    case edit
    /// The notification service no longer knows the address.
    case bad
    /// A test went out, and the person has not said yet that it arrived.
    case sent
    case on
}

enum NoticeProblem: Equatable {
    case badAddress, testFailed, notSaved
}

enum NoticeStep: Equatable {
    case waiting, current, done
}

/// What a tapped notification asks to see.
enum LinkTarget: Equatable {
    case chat(UUID)
    case feed
}

/// The notifications of one server. Every server has its own, so nothing typed or set for one can
/// reach another. The address is a secret: it stays in memory.
@MainActor @Observable
final class NoticeModel {
    static let followLimit = 50

    /// Whether there is anything to set up: not before the first answer, not with an older mod.
    private(set) var available = false
    private(set) var state = PushState.off
    /// As the switches show them, which is ahead of the server while a change is on its way.
    private(set) var settings = PushSettings()
    /// What the page says went wrong. A change nobody knows the fate of stays on it until the
    /// server says what it has.
    var problem: NoticeProblem? { failure ?? (unsure && waiting == 0 ? .notSaved : nil) }
    private var failure: NoticeProblem?
    /// Whether an answer has what the change that was not saved wanted.
    @ObservationIgnored private var hasWanted: (PushStatus) -> Bool = { _ in false }
    /// That change was the address of a test that arrived, whose page is done once it is saved.
    /// Leaving the page clears `failure`, so this never moves another one.
    private var endsFlow = false
    /// Neither a change nor the question after it was answered, so `confirmed` may be wrong.
    private var unsure = false
    /// A test, or the change that follows it, is on its way.
    private(set) var busy = false
    /// The row of another test says for a moment that it went out.
    private(set) var rowSent = false
    /// Whole seconds until the server takes another test. `refresh` counts it down.
    private(set) var secondsLeft = 0
    /// The field of the address.
    var address = "" {
        didSet { if address != oldValue { failure = nil } }
    }
    /// Waits out the moment above. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }

    private var sent = false
    private var editing = false
    /// How many of the three steps were taken.
    private var step = 0
    /// The settings and the address the server has confirmed.
    private var confirmed = PushSettings()
    private var url: String?
    /// The address the last test went to, which is the one to turn on.
    private var tested: String?
    private var turningOff = false
    private var answered = false
    private static let retries: [Duration] = [.seconds(3), .seconds(10)]
    /// Changes when the page is left, so that late answers do not move it.
    private(set) var visit = 0
    private var rows = 0
    /// Changes to the server run one after the other.
    private var chain: Task<Void, Never>?
    private var waiting = 0
    private var changes = 0

    /// The server limits the tests of a device, whatever page they are sent from.
    private var pausedUntil: Date?

    private let client: APIClient
    private let language: String
    private let now: () -> Date

    init(
        client: APIClient,
        language: String = NoticeModel.language(Bundle.main.preferredLocalizations),
        now: @escaping () -> Date = { Date() }
    ) {
        self.client = client
        self.language = language
        self.now = now
    }

    /// The language of the notifications, from the one the app is shown in.
    nonisolated static func language(_ localizations: [String]) -> String {
        localizations.first?.hasPrefix("zh") == true ? "zh-Hant" : "en"
    }

    var page: NoticePage {
        if sent { return .sent }
        switch state {
        case .off: return .setup
        case .failed: return .bad
        case .on: return editing ? .edit : .on
        }
    }

    var canTest: Bool { canRepeatTest && !trimmed.isEmpty }

    /// For a test of an address that is known already.
    var canRepeatTest: Bool { !busy && secondsLeft == 0 }

    /// Runs four times a second while the page is open.
    func refresh() {
        let left = pausedUntil.map { Outbox.seconds(until: $0, from: now()) } ?? 0
        if left == 0 { pausedUntil = nil }
        // Setting it redraws the screen, even to the same number.
        if left != secondsLeft { secondsLeft = left }
    }

    /// Whether the field has the red edge.
    var addressMarked: Bool {
        problem == .badAddress || (state == .failed && address == url)
    }

    func stepState(_ index: Int) -> NoticeStep {
        if index < 2 {
            if step > index { return .done }
            return step == index && trimmed.isEmpty ? .current : .waiting
        }
        if !trimmed.isEmpty && problem != .badAddress { return .done }
        return step >= 2 || !trimmed.isEmpty ? .current : .waiting
    }

    // MARK: Asking

    /// Asks what is set. Until the server has answered once, a failure is asked again, or the
    /// bell would be missing until the next connection.
    func load() async {
        for wait in Self.retries {
            if await ask() || answered { return }
            guard (try? await pause(wait)) != nil else { return }
        }
        _ = await ask()
    }

    /// Whether there was an answer. Out of reach, what is known stays.
    private func ask() async -> Bool {
        let before = changes
        do {
            let status = try await client.push()
            answered = true
            available = status.methods.contains("bark")
            // An answer to a question asked before a change says nothing about what is set now.
            guard before == changes, waiting == 0 else { return true }
            let notSaved = failure == .notSaved
            adopt(status)
            settings = status.settings
            // The change may have come through after all.
            if notSaved { failure = hasWanted(status) ? nil : .notSaved }
            if notSaved && failure == nil && endsFlow { finish() }
        } catch APIError.notSupported {
            answered = true
            available = false
        } catch {
            return false
        }
        return true
    }

    private func adopt(_ status: PushStatus) {
        unsure = false
        state = status.state
        url = status.url
        confirmed = status.settings
        if state == .failed && address.isEmpty { address = status.url ?? "" }
        if state != .on { editing = false }
    }

    /// A change can reach the server and its answer be lost, so what is set is asked before the
    /// change is given up. Called in the turn of that change.
    private func askAgain() async {
        guard let status = try? await client.push() else {
            unsure = true
            return
        }
        adopt(status)
    }

    private func failToSave(endsFlow: Bool = false, _ hasWanted: @escaping (PushStatus) -> Bool) {
        self.hasWanted = hasWanted
        self.endsFlow = endsFlow
        failure = .notSaved
    }

    /// Those after the change in hand still send what the switches show.
    private func showConfirmed() {
        if waiting == 1 { settings = confirmed }
    }

    // MARK: The three steps

    func tookStep(_ index: Int) {
        step = max(step, index + 1)
    }

    func paste(_ text: String?) {
        guard let text else { return }
        address = BarkAddress.find(in: text) ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
        step = 2
        failure = nil
    }

    private var trimmed: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Turns nothing on. From the page of notifications that are on, it tests the stored address.
    func sendTest() async {
        refresh()
        guard canRepeatTest else { return }
        let inline = page == .on
        let before = page
        var target: String?
        if !inline {
            guard let found = BarkAddress.find(in: address) else {
                sent = false
                failure = .badAddress
                return
            }
            target = found
        }
        failure = nil
        rowSent = false
        sent = false
        busy = true
        let asked = visit
        do {
            try await client.testPush(url: target, language: language)
            guard asked == visit else { return }
            busy = false
            if inline {
                showRowSent()
            } else {
                tested = target
                sent = true
            }
        } catch APIError.rateLimited(let seconds?) {
            // Also after the page was left: the limit is there when it is opened again.
            pausedUntil = now().addingTimeInterval(Double(seconds))
            refresh()
            guard asked == visit else { return }
            busy = false
            // The test before this one may still have arrived.
            sent = before == .sent
        } catch {
            guard asked == visit else { return }
            busy = false
            failure = error as? APIError == .badURL ? .badAddress : .testFailed
        }
    }

    private func showRowSent() {
        rows += 1
        let shown = rows
        rowSent = true
        Task {
            try? await pause(.seconds(3))
            if shown == rows { rowSent = false }
        }
    }

    /// The person has the test, so the address is turned on.
    func arrived() async {
        guard page == .sent, !busy, let target = tested else { return }
        busy = true
        failure = nil
        let asked = visit
        await enqueue { [self] in
            let wanted = settings
            do {
                try await client.setPush(url: target, language: language, settings: wanted)
                unsure = false
                state = .on
                url = target
                confirmed = wanted
            } catch {
                await askAgain()
                guard !unsure, state == .on, confirmed == wanted, url == target else {
                    showConfirmed()
                    guard asked == visit else { return }
                    busy = false
                    failToSave(endsFlow: true) {
                        $0.state == .on && $0.settings == wanted && $0.url == target
                    }
                    return
                }
            }
            guard asked == visit else { return }
            finish()
        }.value
    }

    private func finish() {
        leave()
        step = 0
    }

    // MARK: Leaving

    func changeAddress() {
        editing = true
        address = ""
        failure = nil
        rowSent = false
    }

    /// Whether the page is to close. From a change of address it goes back to the settings.
    func back() -> Bool {
        let wasEditing = editing
        leave()
        return !wasEditing
    }

    /// Drops the flow, not what is on its way to the server.
    func leave() {
        visit += 1
        busy = false
        sent = false
        editing = false
        rowSent = false
        failure = nil
        tested = nil
        if state == .on { address = "" }
    }

    // MARK: Changes

    func toggle(_ key: WritableKeyPath<PushSettings, Bool>) {
        var new = settings
        new[keyPath: key].toggle()
        change(new)
    }

    /// `opened` is the visit a list was opened in, which a link may have ended since.
    func follow(_ players: [Player], since opened: Int? = nil) {
        guard opened == nil || opened == visit else { return }
        var new = settings
        new.followed = Array(players.prefix(Self.followLimit))
        change(new)
    }

    /// The switch moves at once and is saved after those before it.
    private func change(_ new: PushSettings) {
        guard new != settings, !turningOff, state != .off else { return }
        settings = new
        failure = nil
        enqueue { [self] in
            // Whatever is shown now, so that several changes may go out as one.
            let wanted = settings
            guard wanted != confirmed || unsure, state != .off else { return }
            do {
                // No address: the server keeps the one it has.
                try await client.setPush(url: nil, language: language, settings: wanted)
                unsure = false
                confirmed = wanted
            } catch {
                await askAgain()
                // The last one in line decides what to say.
                guard waiting == 1 else { return }
                showConfirmed()
                if unsure || confirmed != wanted {
                    failToSave { $0.state != .off && $0.settings == wanted }
                }
            }
        }
    }

    func turnOff() async {
        guard !turningOff else { return }
        turningOff = true
        await enqueue { [self] in
            do {
                try await client.deletePush()
                unsure = false
                state = .off
                url = nil
                confirmed = PushSettings()
            } catch {
                await askAgain()
            }
            if state == .off {
                settings = confirmed
                leave()
                address = ""
                step = 0
            } else {
                showConfirmed()
                failToSave { $0.state == .off }
            }
            turningOff = false
        }.value
    }

    /// Returns once every change so far has been answered.
    func saved() async {
        await chain?.value
    }

    @discardableResult
    private func enqueue(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = chain
        waiting += 1
        changes += 1
        let next = Task {
            await previous?.value
            await work()
            waiting -= 1
            changes += 1
        }
        chain = next
        return next
    }
}

/// Who can be followed: those in the game, those the phone has seen lately, and whoever is chosen
/// already but is neither.
struct FollowList {
    static let recentLimit = 30

    let online: [Player]
    let recent: [Player]

    /// `events` oldest first.
    init(online: [Player], events: [ServerEvent], chosen: [Player], me: Player) {
        var listed: Set<UUID> = [me.uuid]
        self.online = online.filter { listed.insert($0.uuid).inserted }
        var recent: [Player] = []
        for event in events.reversed() {
            for player in [event.player, event.to].compactMap({ $0 }) {
                if recent.count == Self.recentLimit { break }
                if listed.insert(player.uuid).inserted { recent.append(player) }
            }
        }
        self.recent = recent + chosen.filter { listed.insert($0.uuid).inserted }
    }
}

/// The player of a tapped notification, whose name has to come from what the phone holds.
enum LinkedPlayer {
    static func find(_ uuid: UUID, online: [Player], events: [ServerEvent], me: Player) -> Player? {
        guard uuid != me.uuid else { return nil }
        if let player = online.first(where: { $0.uuid == uuid }) { return player }
        for event in events.reversed() {
            if event.player?.uuid == uuid { return event.player }
            if event.to?.uuid == uuid { return event.to }
        }
        return nil
    }
}

/// The chat of a tapped notification, waiting for the name of the other player. Not for long: any
/// web page can make such a link, and the screen must not jump to a chat some time later.
@MainActor @Observable
final class PendingChat {
    /// How long after the server is reached its timeline and who is online may take.
    static let patience = Duration.seconds(5)
    /// How long after the tap a chat may still open, whatever the connection does.
    static let limit = Duration.seconds(15)
    private(set) var peer: UUID?
    /// Tells one tap from the next, also for the same player.
    private(set) var request = 0
    /// The connection was seen trying or up since the tap.
    private var tried = false
    private var tapped = ContinuousClock.now
    /// Waits out the time above. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }

    /// Goes on while the app is away. Replaced by tests.
    @ObservationIgnored var now: () -> ContinuousClock.Instant = { .now }

    func ask(_ peer: UUID?) {
        request += 1
        tried = false
        tapped = now()
        self.peer = peer
    }

    func cancel() {
        ask(nil)
    }

    /// The player to open the chat with, once. A name the phone has opens even out of reach. One
    /// it lacks is waited for, but not while the person has a menu, the players or pairing open,
    /// nor once the server is lost, nor for longer than `limit`.
    func take(
        online: [Player], events: [ServerEvent], me: Player, link: LinkState, elsewhere: Bool
    ) -> Player? {
        guard let wanted = peer else { return nil }
        // By the clock: a timer would start over with the view or the connection.
        guard !elsewhere, tapped.duration(to: now()) < Self.limit else {
            peer = nil
            return nil
        }
        if let player = LinkedPlayer.find(wanted, online: online, events: events, me: me) {
            peer = nil
            return player
        }
        switch link {
        case .connecting, .online: tried = true
        // Back from the background the link can still say offline until the app connects again.
        case .offline: if tried { peer = nil }
        case .needsPairing, .notAllowed: peer = nil
        }
        return nil
    }

    /// Called once the server is reached: who is still not found by then is not waited for.
    func expire() async {
        let asked = request
        guard (try? await pause(Self.patience)) != nil, asked == request else { return }
        peer = nil
    }
}
