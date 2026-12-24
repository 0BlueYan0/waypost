#if DEBUG
import Foundation
import WaypostKit

/// `-sample`: the app on the files in `protocol/samples`, with no network. Also `-pair` for no
/// server yet, `-offline`, `-long` for a history to scroll through and `-live` for an event
/// that arrives a few seconds later.
enum SampleData {
    @MainActor
    static func store(arguments: [String]) -> ServerStore? {
        guard arguments.contains("-sample") else { return nil }
        let directory = URL.temporaryDirectory.appending(path: "sample")
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let tokens = MemoryTokenStore()
        let server = SampleServer(
            offline: arguments.contains("-offline"), long: arguments.contains("-long"),
            live: arguments.contains("-live"))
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
            // Offline shows what an earlier connection left behind.
            if server.offline {
                var cache = Timeline()
                cache.merge(server.events)
                cache.lastReadSeq = cache.lastSeq - 3
                let name = "timeline-\(paired.server.id.uuidString.lowercased()).json"
                try? JSONEncoder().encode(cache).write(to: directory.appending(path: name))
            }
        }
        return ServerStore(directory: directory, tokens: tokens) { report in
            SampleTransport(server: server, report: report)
        }
    }
}

private struct SampleServer: Sendable {
    let offline: Bool
    let live: Bool
    let paired: PairResult
    /// Oldest first.
    let events: [ServerEvent]

    init(offline: Bool, long: Bool, live: Bool) {
        self.offline = offline
        self.live = live
        paired = try! JSONDecoder().decode(PairResult.self, from: Self.data("pair-response.json"))
        var events = try! FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
            .filter { $0.hasPrefix("event-") }
            .map { try JSONDecoder().decode(ServerEvent.self, from: Self.data($0)) }
            .sorted { $0.seq < $1.seq }
        if long {
            let shift: Int64 = 60
            let history = (1...shift).map { number in
                Self.chat(number, time: events[0].time - (shift - number + 1) * 1000, "history \(number)")
            }
            events = history + events.map { Self.moved($0, by: shift) }
        }
        self.events = events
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

private struct SampleTransport: HTTPTransport {
    let server: SampleServer
    let report: @Sendable (Bool) async -> Void

    func send(_ request: URLRequest) async throws -> HTTPReply {
        if server.offline { throw URLError(.notConnectedToInternet) }
        switch (request.httpMethod ?? "", request.url?.lastPathComponent ?? "") {
        case ("POST", "pair"): return HTTPReply(body: SampleServer.data("pair-response.json"), status: 200)
        case ("GET", "status"): return HTTPReply(body: SampleServer.data("status-response.json"), status: 200)
        case ("GET", "events"):
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let before = query.first { $0.name == "before" }?.value.flatMap(Int64.init) ?? .max
            let page = server.events.filter { $0.seq < before }.suffix(50).reversed()
            let body = try JSONEncoder().encode(["events": Array(page)])
            return HTTPReply(body: body, status: 200)
        case ("DELETE", _): return HTTPReply(body: Data(), status: 204)
        default: return HTTPReply(body: Data(), status: 202)
        }
    }

    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        if server.offline {
            await report(false)
            throw URLError(.notConnectedToInternet)
        }
        await report(true)
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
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
