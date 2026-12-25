import Foundation
import Observation
import WaypostKit

struct MapPoint: Equatable {
    let x, y, z: Double
}

/// What the web page is told to do.
enum MapAction: Equatable {
    case show(map: String, at: MapPoint?)
    case follow(player: UUID, map: String)
    case unfollow

    /// A constant piece of JavaScript and its parameters. Ids of maps come from the server, so they
    /// never become part of the code.
    var script: (body: String, arguments: [String: Any]) {
        switch self {
        case .show(let map, let point):
            guard let point else { return ("window.waypost.show(map)", ["map": map]) }
            return ("window.waypost.show(map, x, y, z)", ["map": map, "x": point.x, "y": point.y, "z": point.z])
        case .follow(let player, let map):
            return ("window.waypost.follow(uuid, map)", ["uuid": player.uuidString.lowercased(), "map": map])
        case .unfollow:
            return ("window.waypost.unfollow()", [:])
        }
    }
}

/// What the web page, or the view around it, has to say.
enum MapReport: Equatable {
    case ready, unauthorized, dragged, unfollowed
    /// The two only the view knows.
    case failed, terminated

    /// From a message of the page. Any script of the page can send one, so it may be anything.
    init?(message: Any) {
        switch message as? String {
        case "ready": self = .ready
        case "unauthorized": self = .unauthorized
        case "dragged": self = .dragged
        case "unfollowed": self = .unfollowed
        default: return nil
        }
    }
}

/// Where the map of one server is, and what may be opened there.
struct MapAddress: Equatable {
    /// Ends with `/map/`.
    let base: URL

    init(_ base: URL) { self.base = base }

    /// Only pages of the map itself: not the rest of the server, and no other site.
    func allows(_ url: URL) -> Bool {
        guard let there = URLComponents(url: url, resolvingAgainstBaseURL: true),
            let here = URLComponents(url: base, resolvingAgainstBaseURL: true),
            there.user == nil, there.password == nil,
            there.scheme?.lowercased() == here.scheme?.lowercased(),
            there.host?.lowercased() == here.host?.lowercased(),
            Self.port(there) == Self.port(here)
        else { return false }
        let path = there.percentEncodedPath.lowercased()
        return there.percentEncodedPath.hasPrefix(here.percentEncodedPath)
            && !path.contains("..") && !path.contains("%2e") && !path.contains("%2f")
    }

    private static func port(_ url: URLComponents) -> Int {
        url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443)
    }

    /// A `Set-Cookie` line, so that the system reads `HttpOnly` as it does from a server. `nil`
    /// when the value has anything that could add to the line.
    func setCookie(_ value: String, maxAge: Int) -> String? {
        let allowed = value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
                || $0 == 95
        }
        guard !value.isEmpty, value.utf8.count <= 200, allowed,
            let path = URLComponents(url: base, resolvingAgainstBaseURL: true)?.percentEncodedPath,
            !path.contains(";")
        else { return nil }
        return "waypost_map=\(value); Path=\(path); Max-Age=\(maxAge); Secure; HttpOnly; SameSite=Strict"
    }

    /// BlueMap reads the map and the camera from the fragment, so it loads no other map first.
    /// With the map alone it shows where that map starts.
    func start(map: String, at point: MapPoint?) -> URL {
        var plain = CharacterSet.alphanumerics
        plain.insert(charactersIn: "_-.")
        var fragment = map.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
        if let point {
            fragment += ":\(point.x):\(point.y):\(point.z):\(Self.distance):0:0:0:0:perspective"
        }
        return URL(string: base.absoluteString + "#" + fragment) ?? base
    }

    /// How far above a player the camera starts.
    private static let distance = 250
}

/// The web page as the model sees it.
@MainActor
protocol MapWeb: AnyObject {
    /// `cookie` is a `Set-Cookie` line for the server of `url`.
    func open(_ url: URL, cookie: String)
    func renew(cookie: String)
    func run(_ action: MapAction)
    /// Throws the page and its cookie away.
    func close()
}

/// A page that can be heard.
@MainActor
protocol MapReporting: MapWeb {
    var report: (MapReport) -> Void { get set }
}

enum MapStatus: Equatable {
    case loading, ready, noMap
    /// Out of reach, or the page does not come up.
    case failed
}

/// A player in the row or the list.
struct MapPin: Equatable, Identifiable {
    let player: Player
    /// Online, but not on the web map.
    let lost: Bool
    /// Not on the map on screen.
    let away: Bool
    let selected: Bool
    let following: Bool

    var id: UUID { player.uuid }
}

struct MapGroup: Equatable, Identifiable {
    /// `nil` for those without a map.
    let mapID: String?
    let pins: [MapPin]

    var id: String { mapID ?? "" }
}

struct MapChoice: Equatable, Identifiable {
    let id: String
    let name: MapName
    let current: Bool
    let who: [Player]
}

/// Which map is shown, who is chosen and followed, and what the screen says. It knows nothing of
/// WebKit.
@MainActor @Observable
final class MapModel {
    private static let pollEvery: TimeInterval = 2
    private static let loadLimit: TimeInterval = 20
    private static let noMapEvery: TimeInterval = 30
    private static let keptAway: TimeInterval = 300
    /// Before the cookie runs out.
    private static let renewEarly: TimeInterval = 60
    private static let crashPause: TimeInterval = 60

    let me: Player

    private(set) var status = MapStatus.loading
    private(set) var maps: [ServerMap] = []
    private(set) var mapID: String?
    private(set) var following = false
    private var chosen: UUID?
    private var places: [MapPlayer] = []
    private var followed: Set<UUID> = []

    private let client: APIClient
    private let address: MapAddress
    private let online: @MainActor () -> [Player]
    /// The view shows it.
    let web: any MapWeb
    private let remembered: (get: @MainActor () -> String?, set: @MainActor (String) -> Void)
    private let now: () -> Date
    /// Off in tests, which call `tick` themselves.
    private let autoRun: Bool

    private var visible = false
    private var inFront = true
    private var discarded = false
    private var pageOpen = false
    private var opening = false
    private var polling = false
    /// Changes when the page is closed. Answers asked for before then are dropped.
    private var generation = 0
    private var leftAt = Date.distantPast
    private var openedAt = Date.distantPast
    private var askedAt: Date?
    private var renewAt = Date.distantFuture
    private var crashedAt: Date?
    private var refusedOnce = false
    private var loop: Task<Void, Never>?
    /// Asked while the page was not ready, which would drop it.
    private var owed: MapAction?

    init(
        me: Player, client: APIClient, online: @escaping @MainActor () -> [Player], web: any MapWeb,
        remembered: (get: @MainActor () -> String?, set: @MainActor (String) -> Void),
        now: @escaping () -> Date = { Date() }, autoRun: Bool = true
    ) {
        self.me = me
        self.client = client
        address = MapAddress(client.mapAddress)
        self.online = online
        self.web = web
        self.remembered = remembered
        self.now = now
        self.autoRun = autoRun
    }

    // MARK: Coming and going

    /// The map tab is on screen.
    func appear() {
        guard !discarded else { return }
        // The page may have been slowed down while away, so its time to load starts over.
        if !visible { openedAt = now() }
        visible = true
        askedAt = nil
        run()
    }

    func disappear() {
        guard visible else { return }
        visible = false
        leftAt = now()
    }

    func background() {
        inFront = false
        closePage()
    }

    func foreground() {
        inFront = true
        run()
    }

    /// For good, when another server is shown.
    func discard() {
        discarded = true
        generation += 1
        pageOpen = false
        loop?.cancel()
        loop = nil
        web.close()
    }

    func retry() {
        closePage()
        status = .loading
        refusedOnce = false
        crashedAt = nil
        run()
    }

    private func run() {
        guard autoRun, loop == nil, !discarded, visible, inFront else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                // Not held while waiting, so that a model nobody keeps can go.
                guard let self, self.pageOpen || (self.visible && self.inFront) else { break }
                await self.tick()
                try? await Task.sleep(for: .seconds(1))
            }
            self?.loop = nil
        }
    }

    /// Does whatever has become due.
    func tick() async {
        guard !discarded else { return }
        guard visible else {
            if pageOpen && now().timeIntervalSince(leftAt) >= Self.keptAway { closePage() }
            return
        }
        guard inFront else { return }
        switch status {
        case .failed: return
        case .noMap:
            if askedAt.map({ now().timeIntervalSince($0) >= Self.noMapEvery }) ?? true { await open() }
        case .loading where !pageOpen:
            await open()
        case .loading where now().timeIntervalSince(openedAt) >= Self.loadLimit:
            fail()
        case .loading, .ready:
            await renew()
            await poll()
        }
    }

    private func open() async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        let generation = generation
        askedAt = now()
        do {
            let overview = try await client.map()
            let session = try await client.mapSession()
            let push = try? await client.push()
            guard generation == self.generation, visible, inFront else { return }
            followed = Set(push?.settings.followed.map(\.uuid) ?? [])
            maps = overview.maps
            places = overview.players
            // A map picked while the page was being opened again.
            var picked: String?
            if case .show(let map, _)? = owed { picked = map }
            if case .follow(_, let map)? = owed { picked = map }
            let listed = picked.flatMap { map in maps.contains { $0.id == map } ? map : nil }
            // Forgotten with the follow that went with it, so that the map now shown is asked for.
            if picked != nil && listed == nil {
                owed = nil
                following = false
                chosen = nil
            }
            guard let first = listed ?? firstMap() else {
                status = .noMap
                return
            }
            guard let cookie = address.setCookie(session.cookie, maxAge: session.maxAge) else {
                status = .failed
                return
            }
            show(first)
            askedAt = now()
            openedAt = now()
            renewAt = now().addingTimeInterval(TimeInterval(session.maxAge) - Self.renewEarly)
            pageOpen = true
            status = .loading
            let place = point(of: me.uuid, on: first)
            // Without a place in the address BlueMap 5.3 opens its first map instead.
            if place == nil && owed == nil { owed = .show(map: first, at: nil) }
            web.open(address.start(map: first, at: place), cookie: cookie)
        } catch {
            guard generation == self.generation else { return }
            status = error as? APIError == .noMap ? .noMap : .failed
        }
    }

    /// Your own, then the one looked at last, then the overworld, then the first.
    private func firstMap() -> String? {
        let ids = Set(maps.map(\.id))
        if let mine = place(me.uuid)?.map, ids.contains(mine) { return mine }
        if let last = remembered.get(), ids.contains(last) { return last }
        let overworld =
            maps.first { MapNames.dimension(of: $0.name) == "overworld" }
            ?? maps.first { $0.id == "world" }
        return (overworld ?? maps.first)?.id
    }

    private func renew() async {
        guard pageOpen, now() >= renewAt else { return }
        let generation = generation
        guard let session = try? await client.mapSession(), generation == self.generation,
            let cookie = address.setCookie(session.cookie, maxAge: session.maxAge)
        else { return }
        renewAt = now().addingTimeInterval(TimeInterval(session.maxAge) - Self.renewEarly)
        web.renew(cookie: cookie)
    }

    private func poll() async {
        guard !polling, askedAt.map({ now().timeIntervalSince($0) >= Self.pollEvery }) ?? true else { return }
        polling = true
        defer { polling = false }
        let generation = generation
        askedAt = now()
        do {
            let overview = try await client.map()
            guard generation == self.generation else { return }
            maps = overview.maps
            places = overview.players
            keepUp()
        } catch APIError.noMap {
            guard generation == self.generation else { return }
            closePage()
            status = .noMap
        } catch {
            // One that did not arrive. The timeline says when the server is gone.
        }
    }

    /// Goes along with whoever is chosen after the places have changed.
    private func keepUp() {
        guard let chosen else { return }
        if !present.contains(where: { $0.uuid == chosen }) {
            stopFollowing()
            self.chosen = nil
        } else if following {
            guard let place = place(chosen) else { return stopFollowing() }
            if place.map != mapID {
                show(place.map)
                send(.follow(player: chosen, map: place.map))
            }
        }
    }

    private func closePage() {
        generation += 1
        following = false
        chosen = nil
        owed = nil
        if status != .failed && status != .noMap { status = .loading }
        guard pageOpen else { return }
        pageOpen = false
        web.close()
    }

    private func fail() {
        closePage()
        status = .failed
    }

    func report(_ report: MapReport) {
        guard pageOpen else { return }
        switch report {
        case .ready:
            status = .ready
            refusedOnce = false
            if let owed { web.run(owed) }
            owed = nil
        case .unauthorized:
            // A new cookie once. When that is refused too, something else is wrong.
            if refusedOnce { return fail() }
            refusedOnce = true
            closePage()
        case .failed:
            fail()
        case .terminated:
            if let crashedAt, now().timeIntervalSince(crashedAt) < Self.crashPause { return fail() }
            crashedAt = now()
            closePage()
        case .dragged:
            // Zooming with two fingers keeps the follow, so only the page can say that one ended.
            if !following { chosen = nil }
        case .unfollowed:
            guard following else { return }
            following = false
            chosen = nil
        }
    }

    // MARK: Buttons

    /// Once to look, twice to follow, three times to stop.
    func tap(_ player: Player) {
        let id = player.uuid
        guard let place = place(id) else {
            stopFollowing()
            chosen = chosen == id ? nil : id
            return
        }
        if chosen == id && !following {
            following = true
            show(place.map)
            send(.follow(player: id, map: place.map))
            return
        }
        let again = chosen == id
        stopFollowing()
        chosen = again ? nil : id
        show(place.map)
        send(.show(map: place.map, at: point(of: id, on: place.map)))
    }

    /// From the list of players: looks at one and never starts or ends their follow.
    func find(_ player: Player) {
        let id = player.uuid
        if following && chosen == id { return }
        stopFollowing()
        chosen = id
        guard let place = place(id) else { return }
        show(place.map)
        send(.show(map: place.map, at: point(of: id, on: place.map)))
    }

    func goSelf() {
        guard let place = place(me.uuid) else { return }
        stopFollowing()
        chosen = nil
        show(place.map)
        send(.show(map: place.map, at: point(of: me.uuid, on: place.map)))
    }

    func pick(map: String) {
        stopFollowing()
        chosen = nil
        show(map)
        let first = present.first { place($0.uuid)?.map == map }
        send(.show(map: map, at: first.flatMap { point(of: $0.uuid, on: map) }))
    }

    private func stopFollowing() {
        guard following else { return }
        following = false
        send(.unfollow)
    }

    /// Now, or once the page is ready. Only the last one counts.
    private func send(_ action: MapAction) {
        guard status != .ready else { return web.run(action) }
        switch action {
        case .show, .follow: owed = action
        case .unfollow:
            // The page follows nobody yet, but still has to get to that map.
            if case .follow(let player, let map)? = owed {
                owed = .show(map: map, at: point(of: player, on: map))
            }
        }
    }

    private func show(_ map: String) {
        mapID = map
        remembered.set(map)
    }

    // MARK: What the screen shows

    /// Who the server says is online, and anyone only the map knows of yet.
    private var present: [Player] {
        let told = online()
        let ids = Set(told.map(\.uuid))
        return told + places.map(\.player).filter { !ids.contains($0.uuid) }
    }

    private func place(_ id: UUID) -> MapPlayer? {
        places.first { $0.player.uuid == id }
    }

    private func point(of id: UUID, on map: String) -> MapPoint? {
        place(id).flatMap { $0.map == map ? MapPoint(x: $0.x, y: $0.y, z: $0.z) : nil }
    }

    /// Followed ones first.
    private var others: [Player] {
        let all = present.filter { $0.uuid != me.uuid }
        return all.filter { followed.contains($0.uuid) } + all.filter { !followed.contains($0.uuid) }
    }

    private func pin(_ player: Player) -> MapPin {
        let map = place(player.uuid)?.map
        let selected = chosen == player.uuid && map != nil
        return MapPin(
            player: player, lost: map == nil, away: map != mapID, selected: selected,
            following: selected && following)
    }

    /// The row of players, at most `room` cells with the one that counts the rest.
    func dock(room: Int) -> (shown: [MapPin], more: Int) {
        let all = others
        guard all.count > room else { return (all.map(pin), 0) }
        var shown = Array(all.prefix(room - 1))
        if let chosen, let player = all.first(where: { $0.uuid == chosen }), !shown.contains(player) {
            shown[shown.count - 1] = player
        }
        return (shown.map(pin), all.count - shown.count)
    }

    /// Everyone else by map: the one on screen first, those without one last.
    var groups: [MapGroup] {
        let pins = others.map(pin)
        let order = [mapID].compactMap { $0 } + maps.map(\.id).filter { $0 != mapID }
        var groups = order.compactMap { id -> MapGroup? in
            let there = pins.filter { place($0.id)?.map == id }
            return there.isEmpty ? nil : MapGroup(mapID: id, pins: there)
        }
        let lost = pins.filter { place($0.id).map { !order.contains($0.map) } ?? true }
        if !lost.isEmpty { groups.append(MapGroup(mapID: nil, pins: lost)) }
        return groups
    }

    /// The maps with players first.
    var choices: [MapChoice] {
        let names = MapNames.show(maps)
        let everyone = present
        let all = maps.map { map in
            MapChoice(
                id: map.id, name: names[map.id] ?? .other(map.name), current: map.id == mapID,
                who: everyone.filter { place($0.uuid)?.map == map.id })
        }
        return all.filter { !$0.who.isEmpty } + all.filter { $0.who.isEmpty }
    }

    func name(of map: String) -> MapName? { MapNames.show(maps)[map] }

    var mapName: MapName? { mapID.flatMap(name(of:)) }

    /// The chosen player, whether they are on the map or not.
    var selected: UUID? { chosen }

    /// Who the button above the row is about.
    var tracked: Player? {
        guard status == .ready, let chosen, place(chosen) != nil else { return nil }
        return present.first { $0.uuid == chosen }
    }

    /// The chosen player who is not on the map.
    var lost: Player? {
        guard let chosen, place(chosen) == nil else { return nil }
        return present.first { $0.uuid == chosen }
    }

    var nobody: Bool { status == .ready && present.isEmpty }
    var selfOnMap: Bool { place(me.uuid) != nil }
}

/// Keeps the map of the server on screen while other tabs are shown, and throws it away as soon as
/// another server is.
@MainActor
final class MapKeeper {
    private var held: (key: AnyObject, model: MapModel)?

    /// `key` stands for one server and pairing, and `current` says which is on screen now.
    func model(
        for key: AnyObject, current: @escaping @MainActor () -> AnyObject?, make: () -> MapModel
    ) -> MapModel {
        if let held, held.key === key { return held.model }
        held?.model.discard()
        let model = make()
        held = (key, model)
        watch(current)
        return model
    }

    func background() { held?.model.background() }
    func foreground() { held?.model.foreground() }

    private func watch(_ current: @escaping @MainActor () -> AnyObject?) {
        withObservationTracking {
            _ = current()
        } onChange: { [weak self] in
            // Told before the change, so it is looked at a moment later.
            Task { @MainActor in
                guard let self, let held = self.held else { return }
                if current() === held.key { return self.watch(current) }
                held.model.discard()
                self.held = nil
            }
        }
    }
}
