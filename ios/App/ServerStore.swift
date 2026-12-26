import CryptoKit
import Foundation
import Observation
import WaypostKit

struct SavedServer: Codable, Hashable, Identifiable {
    /// `server.id`, which stays the same when the name or address changes.
    var id: UUID
    var name: String
    var address: URL
    var player: Player
}

/// A tapped notification the screen has yet to act on.
struct LinkRequest: Equatable {
    /// Tapping the same one again asks again.
    let id = UUID()
    let server: UUID
    let target: LinkTarget
}

/// The question before a saved server moves to another host.
struct AddressSwitch: Identifiable, Equatable {
    let id = UUID()
    /// The saved name, not the one the answering server claims.
    let name: String
    let from: String
    let to: String
}

@MainActor @Observable
final class ServerStore {
    private(set) var servers: [SavedServer] = []
    private(set) var model: TimelineModel?
    /// The notifications of the server on screen.
    private(set) var notice: NoticeModel?
    private(set) var linked: LinkRequest?
    /// Set while the demo is on screen. It is in no list and keeps nothing.
    private(set) var demo: DemoServer?
    @ObservationIgnored private var demoHeads: Heads?
    /// Called when the server on screen is reached again after it could not be.
    @ObservationIgnored var onReconnect: (() -> Void)?
    private var active = false
    /// The pairing form asked for by a link or a button.
    var pairing: PairPrefill? {
        // Another link, or closing the form, is a no to the question the form was asking.
        didSet { if pairing?.id != oldValue?.id { answerSwitch(false) } }
    }
    /// Set while `pair` waits for the person.
    private(set) var addressSwitch: AddressSwitch?
    private var switchAnswer: CheckedContinuation<Bool, Never>?
    /// Kept while the app runs.
    private var outboxes: [UUID: Outbox] = [:]
    /// Kept while the app runs, one for each server.
    private var notices: [UUID: NoticeModel] = [:]
    /// The server limits failed pairings for everyone, so the wait is for one address.
    private var pairWait: (address: String, until: Date)?
    private let now: () -> Date
    /// Those the Keychain did not take, for as long as the app runs.
    private var unkept: [Revocation] = []
    private var revoking: Set<UUID> = []
    /// A server that is gone for good must not be asked forever, nor the list grow without end.
    static let revocationLimit = 20
    static let revocationLifetime: TimeInterval = 90 * 24 * 3600

    private let directory: URL
    private let tokens: any TokenStore
    private let makeTransport: TransportFactory

    var selected: SavedServer? { model?.server }

    struct Saved: Codable {
        var servers: [SavedServer]
        var selected: UUID?
    }

    init(
        directory: URL, tokens: any TokenStore, makeTransport: @escaping TransportFactory,
        now: @escaping () -> Date = { Date() }
    ) {
        self.now = now
        self.directory = directory
        self.tokens = tokens
        self.makeTransport = makeTransport
        var folder = directory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The caches hold private messages, so none of this goes into a backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)

        let saved = (try? Data(contentsOf: list)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        servers = saved?.servers ?? []
        if let server = servers.first(where: { $0.id == saved?.selected }) ?? servers.first {
            show(server)
        }
    }

    func setActive(_ active: Bool) {
        self.active = active
        if active { model?.start() } else { model?.stop() }
        if active { retryRevocations() }
    }

    func select(_ id: UUID) {
        guard id != model?.server.id, let server = servers.first(where: { $0.id == id }) else { return }
        model?.stop()
        show(server)
        save()
    }

    /// A link from outside. Any web page can make one, so it only changes what is shown: a pairing
    /// link fills the form, the others show a server that is saved here.
    func follow(_ link: AppLink) {
        switch link {
        case .pair(let base, let code):
            pairing = PairPrefill(address: base.absoluteString, code: code)
        case .chat(let server, let player):
            show(.chat(player), of: server)
        case .feed(let server):
            show(.feed, of: server)
        }
    }

    private func show(_ target: LinkTarget, of server: UUID) {
        // Pairing is not interrupted.
        guard pairing == nil, servers.contains(where: { $0.id == server }) else { return }
        // What the link closes on the way is not saved.
        notice?.leave()
        select(server)
        linked = LinkRequest(server: server, target: target)
    }

    /// What a link asks to see of `server`, once.
    func takeLink(for server: UUID) -> LinkTarget? {
        guard let linked, linked.server == server else { return nil }
        self.linked = nil
        return linked.target
    }

    /// Adds the server, or replaces the token and address of one already here.
    func pair(base: URL, code: String, deviceName: String) async throws {
        let client = APIClient(baseURL: base, token: nil, transport: makeTransport { _ in })
        let asked = pairing?.id
        let result: PairResult
        do {
            result = try await client.pair(code: code, deviceName: deviceName)
        } catch APIError.rateLimited(let seconds?) {
            pairWait = (Self.key(base), now().addingTimeInterval(Double(seconds)))
            throw APIError.rateLimited(retryAfter: seconds)
        }
        // Another host may be another machine that claims the id of a saved server, and would get
        // everything typed there from then on. Nothing changes before the answer.
        var confirmed = true
        if !Task.isCancelled, pairing?.id == asked,
            let known = servers.first(where: { $0.id == result.server.id }),
            known.address.host?.lowercased() != base.host?.lowercased()
        {
            confirmed = await confirm(
                AddressSwitch(
                    name: known.name, from: known.address.host ?? "", to: base.host ?? ""))
        }
        // The server has already made the token, so one that is not kept is given back.
        if Task.isCancelled || pairing?.id != asked {
            // The screen was closed or another link arrived.
            await revoke(keep(result.token, of: result.server.id, at: base))
            throw CancellationError()
        }
        guard confirmed else {
            pairing = nil
            await revoke(keep(result.token, of: result.server.id, at: base))
            return
        }
        let server = SavedServer(
            id: result.server.id, name: result.server.name, address: base, player: result.player)
        let replaced = servers.first { $0.id == server.id }.flatMap { old in
            tokens.token(for: old.id).map { keep($0, of: old.id, at: old.address) }
        }
        do {
            try tokens.set(result.token, for: server.id)
        } catch {
            // The old one stays in use.
            if let replaced { forget(replaced.id) }
            await revoke(keep(result.token, of: server.id, at: base))
            throw error
        }
        leaveDemo()

        // The old model must not write its events back after the cache is deleted.
        if model?.server.id == server.id { model?.discard() } else { model?.stop() }
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            // Another account must not read the private messages of the previous one.
            if servers[index].player.uuid != server.player.uuid {
                deleteCache(server.id)
                outboxes[server.id] = nil
            }
            servers[index] = server
        } else {
            deleteCache(server.id)
            servers.append(server)
        }
        // Another token, and maybe another account, with settings of its own.
        notices[server.id] = nil
        show(server)
        save()
        pairing = nil
        // Only now that the new one is kept, and not waited for: the old server may be gone.
        // Others of this server may have waited for its new address.
        retryRevocations()
    }

    // MARK: Tokens to be forgotten

    /// Until the server has forgotten a token, it goes on sending notifications for it. So the
    /// token is kept, apart from those in use, and tried again whenever the app comes to the front.
    private func keep(_ token: String, of server: UUID, at address: URL) -> Revocation {
        let new = Revocation(
            id: UUID(), server: server, token: token, address: address, since: now())
        for old in revocations.dropLast(Self.revocationLimit - 1) { forget(old.id) }
        do { try tokens.keep(new) } catch { unkept.append(new) }
        return new
    }

    /// Oldest first.
    private var revocations: [Revocation] {
        (tokens.revocations() + unkept).sorted { $0.since < $1.since }
    }

    private func forget(_ id: UUID) {
        tokens.forget(id)
        unkept.removeAll { $0.id == id }
    }

    private func retryRevocations() {
        let all = revocations
        guard !all.isEmpty else { return }
        // The app may have been stopped after a token was kept and before it was out of use.
        let used = Set(servers.compactMap { tokens.token(for: $0.id) })
        for revocation in all {
            if used.contains(revocation.token)
                || now().timeIntervalSince(revocation.since) > Self.revocationLifetime
            {
                forget(revocation.id)
            } else {
                Task { await revoke(revocation) }
            }
        }
    }

    private func revoke(_ revocation: Revocation) async {
        guard revoking.insert(revocation.id).inserted else { return }
        defer { revoking.remove(revocation.id) }
        let client = APIClient(
            baseURL: revocation.address, token: revocation.token, transport: makeTransport { _ in })
        // A task of its own, because a cancelled one cannot send.
        let forgotten = await Task { () -> Bool in
            let unknown: Bool
            do {
                try await client.unpair()
                return true
            } catch {
                unknown = error as? APIError == .unauthorized
            }
            // The server may have moved, and what answers at the old address be another one. The
            // new address only gets the hash: the token would let it act as this player.
            guard let server = servers.first(where: { $0.id == revocation.server }),
                Self.key(server.address) != Self.key(revocation.address),
                let current = self.client(for: server)
            else { return unknown }
            let hash = SHA256.hash(data: Data(revocation.token.utf8))
            return (try? await current.revoke(
                tokenHash: hash.map { String(format: "%02x", $0) }.joined())) != nil
        }.value
        if forgotten { forget(revocation.id) }
    }

    var isDemo: Bool { demo != nil }

    /// Only while there is no server.
    func enterDemo(language: String = Bundle.main.preferredLocalizations.first ?? "en") {
        guard servers.isEmpty, demo == nil else { return }
        pairing = nil
        let demo = DemoServer(language: language)
        self.demo = demo
        demoHeads = Heads(pictures: DemoServer.heads)
        let model = TimelineModel(
            server: demo.server, token: DemoServer.token, cache: nil, seed: demo.seed,
            makeTransport: { demo.reporting($0) }, outbox: Outbox(now: now))
        self.model = model
        notice = client(for: demo.server).map { NoticeModel(client: $0, language: language) }
        if active { model.start() }
    }

    func leaveDemo() {
        guard demo != nil else { return }
        model?.discard()
        model = nil
        notice = nil
        demo = nil
        demoHeads = nil
    }

    /// The heads the screens of this moment show. Those of the demo never ask the web.
    func heads(over real: Heads) -> Heads {
        // Asking `demo`, which is observed, so that the screen hears of the change.
        demo == nil ? real : demoHeads ?? real
    }

    /// How to ask a server, without its token leaving here. `nil` when this device has none.
    func client(for server: SavedServer) -> APIClient? {
        if let demo, demo.server.id == server.id {
            return APIClient(baseURL: server.address, token: DemoServer.token, transport: demo)
        }
        // The saved address: the token was given out for it, and the caller may hold an old one.
        guard let saved = servers.first(where: { $0.id == server.id }) else { return nil }
        return tokens.token(for: saved.id).map {
            APIClient(baseURL: saved.address, token: $0, transport: makeTransport { _ in })
        }
    }

    func answerSwitch(_ yes: Bool) {
        addressSwitch = nil
        switchAnswer?.resume(returning: yes)
        switchAnswer = nil
    }

    /// Waits for the person. Cancelling the task that asks is a no.
    private func confirm(_ question: AddressSwitch) async -> Bool {
        answerSwitch(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: false) }
                switchAnswer = continuation
                addressSwitch = question
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                // A later question is not this one's to answer.
                if self?.addressSwitch?.id == question.id { self?.answerSwitch(false) }
            }
        }
    }

    func remove(_ id: UUID) async {
        guard let server = servers.first(where: { $0.id == id }) else { return }
        // Before anything else is gone: the app can be stopped at any time.
        let revocation = tokens.token(for: id).map { keep($0, of: id, at: server.address) }
        if model?.server.id == id {
            model?.discard()
            model = nil
            notice = nil
        }
        notices[id] = nil
        servers.removeAll { $0.id == id }
        outboxes[id] = nil
        tokens.remove(for: id)
        deleteCache(id)
        UserDefaults.standard.removeObject(forKey: Self.lastMapKey(id))
        if model == nil, let next = servers.first { show(next) }
        save()
        // The server may be gone, which must not keep it in the list.
        if let revocation { await revoke(revocation) }
    }

    /// Where the map looked at last is remembered.
    static func lastMapKey(_ server: UUID) -> String { "map.last.\(server.uuidString.lowercased())" }

    /// Whole seconds until pairing with `address` can work again.
    func pairSecondsLeft(for address: URL) -> Int {
        guard let pairWait, pairWait.address == Self.key(address) else { return 0 }
        return Outbox.seconds(until: pairWait.until, from: now())
    }

    /// The same server, however its address is written.
    static func key(_ address: URL) -> String {
        var parts = URLComponents(url: address, resolvingAgainstBaseURL: true) ?? URLComponents()
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string ?? address.absoluteString
    }

    /// The servers not on screen that answer now, for the lamps of the server menu. A server that
    /// turns this device away does not count, and nothing here touches the current connection.
    func reachableServers(timeout: Duration = .seconds(5)) async -> Set<UUID> {
        let others = servers.filter { $0.id != model?.server.id }.compactMap { server in
            tokens.token(for: server.id).map { token in
                let client = APIClient(
                    baseURL: server.address, token: token, transport: makeTransport { _ in })
                return (server.id, client)
            }
        }
        return await withTaskGroup(of: UUID?.self) { group in
            for (id, client) in others {
                group.addTask { await Self.answers(client, within: timeout) ? id : nil }
            }
            var found: Set<UUID> = []
            for await id in group {
                if let id { found.insert(id) }
            }
            return found
        }
    }

    private nonisolated static func answers(_ client: APIClient, within timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await client.status()) != nil }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            // Ends the request, or the sleep.
            group.cancelAll()
            return first
        }
    }

    private var list: URL { directory.appending(path: "servers.json") }

    private func cache(_ id: UUID) -> URL {
        directory.appending(path: "timeline-\(id.uuidString.lowercased()).json")
    }

    private func deleteCache(_ id: UUID) {
        try? FileManager.default.removeItem(at: cache(id))
    }

    private func show(_ server: SavedServer) {
        let outbox = outboxes[server.id] ?? Outbox(now: now)
        outboxes[server.id] = outbox
        let model = TimelineModel(
            server: server, token: tokens.token(for: server.id), cache: cache(server.id),
            makeTransport: makeTransport, outbox: outbox)
        model.onServerName = { [weak self] name in self?.rename(server.id, to: name) }
        model.onReconnect = { [weak self] in self?.onReconnect?() }
        self.model = model
        // Without a token there is nothing to ask, and the screen asks for pairing.
        let notice = notices[server.id] ?? client(for: server).map { NoticeModel(client: $0, now: now) }
        notices[server.id] = notice
        self.notice = notice
        if active { model.start() }
    }

    private func rename(_ id: UUID, to name: String) {
        guard let index = servers.firstIndex(where: { $0.id == id }), servers[index].name != name
        else { return }
        servers[index].name = name
        save()
    }

    private func save() {
        let saved = Saved(servers: servers, selected: model?.server.id)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: list, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
