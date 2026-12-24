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

@MainActor @Observable
final class ServerStore {
    private(set) var servers: [SavedServer] = []
    private(set) var model: TimelineModel?
    private var active = false
    /// The pairing form asked for by a link or a button.
    var pairing: PairPrefill?
    /// Kept while the app runs.
    private var outboxes: [UUID: Outbox] = [:]
    /// The server limits failed pairings for everyone, so the wait is for one address.
    private var pairWait: (address: String, until: Date)?
    private let now: () -> Date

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
    }

    func select(_ id: UUID) {
        guard id != model?.server.id, let server = servers.first(where: { $0.id == id }) else { return }
        model?.stop()
        show(server)
        save()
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
        if Task.isCancelled || pairing?.id != asked {
            // The screen was closed or another link arrived, but the server has already made the
            // token. A task of its own, because a cancelled one cannot send.
            let paired = APIClient(baseURL: base, token: result.token, transport: makeTransport { _ in })
            await Task { try? await paired.unpair() }.value
            throw CancellationError()
        }
        let server = SavedServer(
            id: result.server.id, name: result.server.name, address: base, player: result.player)
        try tokens.set(result.token, for: server.id)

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
        show(server)
        save()
        pairing = nil
    }

    func remove(_ id: UUID) async {
        guard let server = servers.first(where: { $0.id == id }) else { return }
        let token = tokens.token(for: id)
        if model?.server.id == id {
            model?.discard()
            model = nil
        }
        servers.removeAll { $0.id == id }
        outboxes[id] = nil
        tokens.remove(for: id)
        deleteCache(id)
        if model == nil, let next = servers.first { show(next) }
        save()
        // Best effort: the server may be gone, which must not keep it in the list.
        let client = APIClient(baseURL: server.address, token: token, transport: makeTransport { _ in })
        try? await client.unpair()
    }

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
        self.model = model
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
