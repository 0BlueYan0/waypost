#if DEBUG
import Foundation
import UIKit
import WaypostKit

/// `-sample`: the app on the files in `protocol/samples`, with no network. Also `-pair` for no
/// server yet, `-offline`, `-long` for a history to scroll through and `-live` for an event
/// that arrives a few seconds later.
///
/// `-design` shows what the design was drawn with instead, to compare the two. For the states of
/// the design there are `-empty`, `-fails` (nothing can be sent), `-unknown` (nobody has that
/// name), `-busy` (wait ten seconds), `-repair` and `-blocked`.
///
/// `-switch` opens the pairing form with another address for the saved server.
///
/// The pages of the map and of the notifications are drawn for Kai, with `-kai`: then Mia and Noah
/// were in the game earlier. `-map-four` and `-map-many` put more people in it, `-map-none` nobody,
/// `-map-stray` takes Alex off the map, `-map-load` never finishes loading and `-map-nomap` has no
/// map at all.
///
/// Notifications are on, with `-design`. `-push-off`, `-push-failed` and `-push-empty` (nobody is
/// followed) change that, `-test-fails`, `-test-hangs` and `-test-limited` what
/// becomes of a test, and `-paste-short` and `-paste-address` have an address pasted already.
///
/// No sample ever asks mc-heads.net. With `-design`, Alex and Sam have heads and Kai has none.
enum SampleData {
    /// Faces for the screenshots and the tests, 8 by 8. Alex's is a file as mc-heads.net sent it,
    /// Sam's was drawn for this.
    static let alexHead = DemoServer.alexHead
    static let samHead = DemoServer.samHead

    @MainActor
    static func heads(arguments: [String]) -> Heads? {
        guard arguments.contains("-sample") else { return nil }
        let folder = URL.temporaryDirectory.appending(path: "sample-heads")
        try? FileManager.default.removeItem(at: folder)
        let drawn = arguments.contains("-design") ? DesignSample.heads : [:]
        return Heads(
            folder: folder,
            fetch: { code in
                guard let data = drawn[code] else { throw URLError(.notConnectedToInternet) }
                return data
            })
    }

    @MainActor
    static func store(arguments: [String]) -> ServerStore? {
        guard arguments.contains("-sample") else { return nil }
        let directory = URL.temporaryDirectory.appending(path: "sample")
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let tokens = MemoryTokenStore()
        let server = SampleServer(Set(arguments))
        if !arguments.contains("-pair") {
            let paired = server.paired
            let saved = ServerStore.Saved(
                servers: [
                    SavedServer(
                        id: paired.server.id, name: paired.server.name,
                        address: URL(string: "https://sample.invalid")!, player: paired.player)
                ], selected: paired.server.id)
            tokens.set(paired.token, for: paired.server.id)
            try? JSONEncoder().encode(saved).write(to: directory.appending(path: "servers.json"))
            // Offline shows what an earlier connection left behind. The design has news since then.
            if server.offline || server.design {
                var cache = Timeline()
                // In the design the last two arrived since then.
                let read = max(0, server.events.count - 2)
                cache.merge(server.design && !server.offline ? Array(server.events.prefix(read)) : server.events)
                cache.lastReadSeq = server.design ? Int64(read) : cache.lastSeq - 3
                cache.lastOnline = server.offline ? server.status.online : nil
                if server.design { cache.skins = DesignSample.skins }
                let name = "timeline-\(paired.server.id.uuidString.lowercased()).json"
                try? JSONEncoder().encode(cache).write(to: directory.appending(path: name))
            }
        }
        let store = ServerStore(directory: directory, tokens: tokens) { report in
            SampleTransport(server: server, report: report)
        }
        // The sample pairing answers with the id of the server saved above.
        if arguments.contains("-switch") {
            store.pairing = PairPrefill(address: "https://new.invalid", code: "ABCD2345")
        }
        // A drawn page stands for the web map, which a sample does not have.
        let page = server.page
        let loads = !arguments.contains("-map-load")
        MapSource.page = { _ in SampleMapPage(page, loads: loads) }
        // Which map was looked at last outlives the app, and would carry over to the next screen.
        UserDefaults.standard.removeObject(
            forKey: "map.last.\(server.paired.server.id.uuidString.lowercased())")
        if arguments.contains("-paste-address") {
            store.notice?.paste("https://api.day.app/AbCdEf123456")
        }
        if arguments.contains("-paste-short") { store.notice?.paste("api.day.app") }
        return store
    }
}

private struct SampleServer: Sendable {
    let arguments: Set<String>
    let paired: PairResult
    let status: ServerStatus
    /// Oldest first.
    let events: [ServerEvent]

    var offline: Bool { arguments.contains("-offline") }
    var live: Bool { arguments.contains("-live") }
    var design: Bool { arguments.contains("-design") }
    /// How this server turns the device away, if it does.
    var refusal: Int? { arguments.contains("-repair") ? 401 : arguments.contains("-blocked") ? 403 : nil }

    /// Who of the design is on which map, and where.
    var places: [SampleMapPage.Pin] {
        status.online.compactMap { player in
            if player.name == "Alex" && arguments.contains("-map-stray") { return nil }
            guard let place = DesignSample.places[player.name] else { return nil }
            return SampleMapPage.Pin(
                uuid: player.uuid, name: player.name, map: DesignSample.mapIDs[place.map],
                x: place.x, z: place.z)
        }
    }

    var page: SampleMapPage.World {
        // Kai, where the camera starts without yourself on the map.
        SampleMapPage.World(pins: places, x: 196, z: 236)
    }

    var map: Data {
        let maps = DesignSample.mapIDs.map { id in
            let dimension = ["overworld", "the_nether", "the_end"].contains(id) ? id : "sample:\(id)"
            return #"{"id":"\#(id)","name":"world (\#(dimension))"}"#
        }
        let players = places.map { pin in
            #"{"uuid":"\#(pin.uuid.uuidString)","name":"\#(pin.name)","map":"\#(pin.map)","x":\#(pin.x),"y":64,"z":\#(pin.z)}"#
        }
        return Data(
            #"{"maps":[\#(maps.joined(separator: ","))],"players":[\#(players.joined(separator: ","))]}"#
                .utf8)
    }

    /// Sam and Mia, who is away, are followed.
    var push: Data {
        if arguments.contains("-push-off") { return Data(#"{"methods":["bark"],"state":"off"}"#.utf8) }
        let state = arguments.contains("-push-failed") ? "failed" : "on"
        let followed = arguments.contains("-push-empty") ? "" : "\(DesignSample.sam),\(DesignSample.mia)"
        return Data(
            #"{"methods":["bark"],"state":"\#(state)","url":"https://api.day.app/AbCdEf123456","msg":true,"mention":true,"follow":true,"death":false,"advancement":false,"followed":[\#(followed)]}"#
                .utf8)
    }

    func skins() throws -> Data {
        guard design else { return Self.data("skins-response.json") }
        let skins = Dictionary(
            uniqueKeysWithValues: DesignSample.skins.map { ($0.key.uuidString, $0.value) })
        return try JSONEncoder().encode(["skins": skins])
    }

    init(_ arguments: Set<String>) {
        self.arguments = arguments
        if arguments.contains("-design") {
            let empty = arguments.contains("-empty")
            let kai = arguments.contains("-kai")
            let me = kai ? DesignSample.kai : DesignSample.me
            let server =
                arguments.contains("-map-nomap") ? DesignSample.otherServer : DesignSample.server
            var online = [DesignSample.alex, DesignSample.sam, DesignSample.kai]
            if arguments.contains("-map-four") {
                online.insert(contentsOf: [DesignSample.mia, DesignSample.noah], at: 2)
            }
            if arguments.contains("-map-many") {
                online.insert(contentsOf: [DesignSample.mia, DesignSample.noah] + DesignSample.more, at: 2)
            }
            if empty || arguments.contains("-map-none") { online = [] }
            paired = Self.decode(#"{"token":"sample","player":\#(me),"server":\#(server)}"#)
            status = Self.decode(#"{"server":\#(server),"online":[\#(online.joined(separator: ","))]}"#)
            events = empty ? [] : DesignSample.events(me: me, earlier: kai).map(Self.decode)
            return
        }
        status = try! JSONDecoder().decode(ServerStatus.self, from: Self.data("status-response.json"))
        paired = try! JSONDecoder().decode(PairResult.self, from: Self.data("pair-response.json"))
        var events = try! FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
            .filter { $0.hasPrefix("event-") }
            .map { try JSONDecoder().decode(ServerEvent.self, from: Self.data($0)) }
            .sorted { $0.seq < $1.seq }
        if arguments.contains("-long") {
            let shift: Int64 = 60
            let history = (1...shift).map { number in
                Self.chat(number, time: events[0].time - (shift - number + 1) * 1000, "history \(number)")
            }
            events = history + events.map { Self.moved($0, by: shift) }
        }
        self.events = events
    }

    private static func decode<Value: Decodable>(_ json: String) -> Value {
        try! JSONDecoder().decode(Value.self, from: Data(json.utf8))
    }

    static var folder: URL { Bundle.main.url(forResource: "samples", withExtension: nil)! }

    static func data(_ name: String) -> Data {
        try! Data(contentsOf: folder.appending(path: name))
    }

    static func chat(_ seq: Int64, time: Int64, _ text: String) -> ServerEvent {
        let json = """
            {"seq":\(seq),"time":\(time),"type":"chat","text":"\(text)",
             "player":{"uuid":"b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405","name":"Sam"}}
            """
        return try! JSONDecoder().decode(ServerEvent.self, from: Data(json.utf8))
    }

    private static func moved(_ event: ServerEvent, by shift: Int64) -> ServerEvent {
        var fields =
            try! JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as! [String: Any]
        fields["seq"] = event.seq + shift
        return try! JSONDecoder().decode(
            ServerEvent.self, from: JSONSerialization.data(withJSONObject: fields))
    }
}

/// The server, people and events of the design. The last bytes of the ids choose its colors.
private enum DesignSample {
    static let server = #"{"id":"00000000-0000-0000-0000-0000000000aa","name":"All the Mons"}"#
    static let alex = #"{"uuid":"00000000-0000-0000-0000-000000000010","name":"Alex"}"#
    static let sam = #"{"uuid":"00000000-0000-0000-0000-000000000011","name":"Sam"}"#
    static let kai = #"{"uuid":"00000000-0000-0000-0000-000000000012","name":"Kai"}"#
    static let me = #"{"uuid":"00000000-0000-0000-0000-000000000013","name":"Robin"}"#
    static let otherServer = #"{"id":"00000000-0000-0000-0000-0000000000aa","name":"Example Server"}"#
    static let mia = #"{"uuid":"00000000-0000-0000-0000-00000000001b","name":"Mia"}"#
    static let noah = #"{"uuid":"00000000-0000-0000-0000-00000000001c","name":"Noah"}"#
    static let more = [
        #"{"uuid":"00000000-0000-0000-0000-00000000001d","name":"Leo"}"#,
        #"{"uuid":"00000000-0000-0000-0000-000000000026","name":"PumpkinFarmer_07"}"#,
        #"{"uuid":"00000000-0000-0000-0000-00000000001f","name":"Ivy"}"#,
        #"{"uuid":"00000000-0000-0000-0000-000000000023","name":"Zoe"}"#,
    ]

    /// The maps of the design, in its order.
    static let mapIDs = [
        "overworld", "the_nether", "the_end", "the_aether", "undergarden", "eternal_starlight",
        "reawakening_sanctum", "compact_world", "twilight_forest", "everbright", "everdawn",
        "the_bumblezone", "otherside", "the_lost_cities", "voidscape", "mining_dimension",
        "spatial_storage",
    ]

    /// The `map` is a number in `mapIDs`.
    static let places: [String: (x: Double, z: Double, map: Int)] = [
        "Sam": (216, 214, 0), "Alex": (300, 412, 3), "Kai": (196, 236, 0), "Mia": (192, 186, 0),
        "Noah": (243, 233, 0), "PumpkinFarmer_07": (236, 184, 0), "Leo": (276, 392, 3),
        "Ivy": (256, 236, 5), "Zoe": (240, 250, 1),
    ]

    /// Codes of no real skin.
    private static let alexCode = String(repeating: "a", count: 64)
    private static let samCode = String(repeating: "b", count: 64)
    static let skins = [
        UUID(uuidString: "00000000-0000-0000-0000-000000000010")!: alexCode,
        UUID(uuidString: "00000000-0000-0000-0000-000000000011")!: samCode,
    ]
    static let heads = [alexCode: SampleData.alexHead, samCode: SampleData.samHead]

    /// With `earlier`, Noah and then Mia came before all of it.
    static func events(me: String, earlier: Bool) -> [String] {
        let shift = earlier ? 2 : 0
        let before = earlier ? [event(1, 1, "join", noah), event(2, 2, "join", mia)] : []
        return before + [
            event(shift + 1, 4, "join", alex),
            event(shift + 2, 10, "advancement", alex, #","text":"Acquire Hardware","key":"advancements.story.smelt_iron.title""#),
            event(
                shift + 3, 12, "death", sam,
                #","text":"Sam was blown up by Creeper","key":"death.attack.explosion.player","args":["Sam","Creeper"]"#),
            event(shift + 4, 15, "chat", sam, #","text":"等我撿東西""#),
            event(shift + 5, 20, "quest", alex, #","text":"第一台機器""#),
            event(shift + 6, 22, "msg", sam, #","text":"你要上線嗎","to":\#(me)"#),
        ]
    }

    /// Minutes after nine in the evening of today.
    private static func event(
        _ seq: Int, _ minute: Int, _ type: String, _ player: String, _ rest: String = ""
    ) -> String {
        let date = Calendar.current.date(bySettingHour: 21, minute: minute, second: 0, of: .now)!
        let time = Int64(date.timeIntervalSince1970 * 1000)
        return #"{"seq":\#(seq),"time":\#(time),"type":"\#(type)","player":\#(player)\#(rest)}"#
    }
}

/// The web map of a sample: flat ground in one color and a head for everyone on the map on screen,
/// placed as the design places them.
private final class SampleMapPage: MapSurface {
    struct Pin {
        let uuid: UUID
        let name: String
        let map: String
        let x, z: Double
    }

    struct World {
        let pins: [Pin]
        /// Where the camera starts when the address names no one's place.
        let x, z: Double
    }

    private let ground: SampleGround
    private let loads: Bool
    var view: UIView { ground }
    var report: (MapReport) -> Void = { _ in }

    init(_ world: World, loads: Bool) {
        ground = SampleGround(world)
        self.loads = loads
    }

    func open(_ url: URL, cookie: String) {
        let parts = (url.fragment ?? "").split(separator: ":").map(String.init)
        ground.map = parts.first ?? ""
        if parts.count > 3, let x = Double(parts[1]), let z = Double(parts[3]) {
            ground.look(x: x, z: z)
        }
        if loads { report(.ready) }
    }

    func renew(cookie: String) {}

    func run(_ action: MapAction) {
        switch action {
        case .show(let map, let point):
            ground.map = map
            if let point { ground.look(x: point.x, z: point.z) }
        case .follow(let player, let map):
            ground.map = map
            if let pin = ground.world.pins.first(where: { $0.uuid == player }) {
                ground.look(x: pin.x, z: pin.z)
            }
        case .unfollow:
            break
        }
    }

    func close() {}
}

private final class SampleGround: UIView {
    let world: SampleMapPage.World
    var map = "" {
        didSet { setNeedsDisplay() }
    }
    private var x, z: Double

    /// Points for each block, as in the design.
    private static let scale = 4.0
    private static let colors: [String: UInt32] = [
        "Alex": 0x2867CF, "Sam": 0xBF4A17, "Kai": 0x1F7F4E, "Mia": 0x8A3FA8, "Noah": 0x0F7480,
        "Leo": 0xB0306A, "Ivy": 0x5C6B12, "Zoe": 0x6B5546, "PumpkinFarmer_07": 0x95580A,
    ]

    init(_ world: SampleMapPage.World) {
        self.world = world
        (x, z) = (world.x, world.z)
        super.init(frame: .zero)
        contentMode = .redraw
        isOpaque = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func look(x: Double, z: Double) {
        (self.x, self.z) = (x, z)
        setNeedsDisplay()
    }

    private static func color(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    override func draw(_ rect: CGRect) {
        Self.color(map == "the_aether" ? 0xB0CEE8 : 0x000000).setFill()
        UIRectFill(bounds)
        let name: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: UIColor.white,
        ]
        for pin in world.pins where pin.map == map {
            let middle = CGPoint(
                x: bounds.midX + (pin.x - x) * Self.scale, y: bounds.midY + (pin.z - z) * Self.scale)
            Self.color(Self.colors[pin.name] ?? 0x555555).setFill()
            UIRectFill(CGRect(x: middle.x - 13, y: middle.y - 13, width: 26, height: 26))
            write(String(pin.name.prefix(1)), name, x: middle.x, y: middle.y)
            write(pin.name, name, x: middle.x, y: middle.y - 26)
        }
    }

    /// Around the point.
    private func write(_ text: String, _ style: [NSAttributedString.Key: Any], x: CGFloat, y: CGFloat) {
        let size = text.size(withAttributes: style)
        text.draw(at: CGPoint(x: x - size.width / 2, y: y - size.height / 2), withAttributes: style)
    }
}

private struct SampleTransport: HTTPTransport {
    let server: SampleServer
    let report: @Sendable (Bool) async -> Void

    func send(_ request: URLRequest) async throws -> HTTPReply {
        if server.offline { throw URLError(.notConnectedToInternet) }
        if let refusal = server.refusal { return HTTPReply(body: Data(), status: refusal) }
        switch (request.httpMethod ?? "", request.url?.lastPathComponent ?? "") {
        case ("POST", "pair"): return HTTPReply(body: SampleServer.data("pair-response.json"), status: 200)
        case ("GET", "status"): return HTTPReply(body: try JSONEncoder().encode(server.status), status: 200)
        case ("GET", "skins"): return HTTPReply(body: try server.skins(), status: 200)
        case ("POST", "test") where server.arguments.contains("-test-fails"):
            return HTTPReply(body: SampleServer.data("error-push-failed.json"), status: 502)
        case ("POST", "test") where server.arguments.contains("-test-hangs"):
            try await Task.sleep(for: .seconds(3600))
            return HTTPReply(body: Data(), status: 204)
        case ("POST", "test") where server.arguments.contains("-test-limited"):
            return HTTPReply(body: Data(), status: 429, retryAfter: 60)
        case ("POST", _) where server.arguments.contains("-fails"):
            return HTTPReply(body: Data(), status: 500)
        case ("POST", "msg") where server.arguments.contains("-unknown"):
            return HTTPReply(body: SampleServer.data("error-unknown-player.json"), status: 404)
        case ("POST", _) where server.arguments.contains("-busy"):
            return HTTPReply(body: Data(), status: 429, retryAfter: 10)
        case ("GET", "events"):
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let before = query.first { $0.name == "before" }?.value.flatMap(Int64.init) ?? .max
            let page = server.events.filter { $0.seq < before }.suffix(50).reversed()
            let body = try JSONEncoder().encode(["events": Array(page)])
            return HTTPReply(body: body, status: 200)
        case ("GET", "map"):
            guard server.design && !server.arguments.contains("-map-nomap") else {
                return HTTPReply(body: Data(#"{"error":"no_map"}"#.utf8), status: 404)
            }
            return HTTPReply(body: server.map, status: 200)
        case ("POST", "session"):
            return HTTPReply(body: Data(#"{"cookie":"sample","maxAge":3600}"#.utf8), status: 200)
        case ("GET", "push") where server.design: return HTTPReply(body: server.push, status: 200)
        case ("PUT", "push"), ("POST", "test"): return HTTPReply(body: Data(), status: 204)
        case ("DELETE", _): return HTTPReply(body: Data(), status: 204)
        default: return HTTPReply(body: Data(), status: 202)
        }
    }

    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        if server.offline {
            await report(false)
            throw URLError(.notConnectedToInternet)
        }
        if let refusal = server.refusal {
            await report(false)
            throw APIError(status: refusal, body: Data())
        }
        await report(true)
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let after = query.first { $0.name == "after" }?.value.flatMap(Int64.init) ?? 0
        for event in server.events where event.seq > after {
            continuation.yield("data: " + String(decoding: try JSONEncoder().encode(event), as: UTF8.self))
        }
        if server.live {
            let next = (server.events.last?.seq ?? 0) + 1
            let time = (server.events.last?.time ?? 0) + 1000
            let line = try JSONEncoder().encode(SampleServer.chat(next, time: time, "live message"))
            Task {
                try? await Task.sleep(for: .seconds(8))
                continuation.yield("data: " + String(decoding: line, as: UTF8.self))
            }
        }
        return stream
    }
}
#endif
