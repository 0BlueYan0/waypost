#if DEBUG
import Foundation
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
                cache.merge(server.design && !server.offline ? Array(server.events.prefix(4)) : server.events)
                cache.lastReadSeq = server.design ? 4 : cache.lastSeq - 3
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
        // The island of the demo stands for the web map, which a sample does not have.
        MapSource.page = { _ in DemoMapWeb(players: server.status.online) }
        if server.design && !server.offline {
            // The design shows the map while it follows Sam: one press looks, two follow.
            MapSource.made = { [weak store] model, page in
                (page as? DemoMapWeb)?.onReady = { [weak model, weak page] in
                    (page as? DemoMapWeb)?.onReady = {}
                    guard let sam = store?.model?.online.first(where: { $0.name == "Sam" }) else { return }
                    model?.tap(sam)
                    model?.tap(sam)
                }
            }
        }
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

    /// The players of the design, standing where those of the demo stand.
    var map: Data {
        let players = status.online.map { player in
            let place = DemoMap.place(player.name, step: 0)
            return #"{"uuid":"\#(player.uuid.uuidString)","name":"\#(player.name)","map":"\#(DemoMap.id)","x":\#(place.x),"y":64,"z":\#(place.y)}"#
        }
        return Data(
            #"{"maps":[{"id":"\#(DemoMap.id)","name":"Demo Island"}],"players":[\#(players.joined(separator: ","))]}"#
                .utf8)
    }

    /// Notifications that are set up, with Sam and someone who is away followed.
    var push: Data {
        Data(
            #"{"methods":["bark"],"state":"on","url":"https://api.day.app/AbCdEf123456","msg":true,"mention":true,"follow":true,"death":false,"advancement":false,"followed":[\#(DesignSample.sam),{"uuid":"00000000-0000-0000-0000-000000000014","name":"Mia"}]}"#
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
            paired = Self.decode(
                #"{"token":"sample","player":\#(DesignSample.me),"server":\#(DesignSample.server)}"#)
            status = Self.decode(
                #"{"server":\#(DesignSample.server),"online":[\#(empty ? "" : DesignSample.online)]}"#)
            events = empty ? [] : DesignSample.events.map(Self.decode)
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
    static let online = [alex, sam, kai].joined(separator: ",")

    /// Codes of no real skin.
    private static let alexCode = String(repeating: "a", count: 64)
    private static let samCode = String(repeating: "b", count: 64)
    static let skins = [
        UUID(uuidString: "00000000-0000-0000-0000-000000000010")!: alexCode,
        UUID(uuidString: "00000000-0000-0000-0000-000000000011")!: samCode,
    ]
    static let heads = [alexCode: SampleData.alexHead, samCode: SampleData.samHead]

    static let events = [
        event(1, 4, "join", alex),
        event(2, 10, "advancement", alex, #","text":"Acquire Hardware","key":"advancements.story.smelt_iron.title""#),
        event(
            3, 12, "death", sam,
            #","text":"Sam was blown up by Creeper","key":"death.attack.explosion.player","args":["Sam","Creeper"]"#),
        event(4, 15, "chat", sam, #","text":"等我撿東西""#),
        event(5, 20, "quest", alex, #","text":"第一台機器""#),
        event(6, 22, "msg", sam, #","text":"你要上線嗎","to":\#(me)"#),
    ]

    /// Minutes after nine in the evening of today.
    private static func event(
        _ seq: Int, _ minute: Int, _ type: String, _ player: String, _ rest: String = ""
    ) -> String {
        let date = Calendar.current.date(bySettingHour: 21, minute: minute, second: 0, of: .now)!
        let time = Int64(date.timeIntervalSince1970 * 1000)
        return #"{"seq":\#(seq),"time":\#(time),"type":"\#(type)","player":\#(player)\#(rest)}"#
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
            guard server.design else {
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
