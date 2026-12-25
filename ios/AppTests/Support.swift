import Foundation
import WaypostKit
import XCTest

@testable import Waypost

enum Fixtures {
    static let alex = player("6f1c2f5e-8f0b-4c55-9d1e-2b7a4c0d9e11", "Alex")
    static let sam = player("b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405", "Sam")
    static let serverID = "0d9f5f0e-5a3b-4d2e-9b1c-6f0a3f1f2a10"
    static let base = URL(string: "https://a.example")!

    static func player(_ uuid: String, _ name: String) -> Player {
        decode(Player.self, #"{"uuid":"\#(uuid)","name":"\#(name)"}"#)
    }

    static func event(
        _ seq: Int64, _ type: String = "chat", time: Int64? = nil, player: String = "Sam"
    ) -> ServerEvent {
        decode(
            ServerEvent.self,
            #"{"seq":\#(seq),"time":\#(time ?? seq * 1000),"type":"\#(type)","player":{"uuid":"\#(sam.uuid)","name":"\#(player)"},"text":"t\#(seq)"}"#
        )
    }

    static let kai = player("9a2e4c10-3d5b-4a8f-bb21-7e6f5d4c3b2a", "Kai")

    static func msg(
        _ seq: Int64, from: Player, to: Player, time: Int64? = nil, text: String = "hi"
    ) -> ServerEvent {
        decode(
            ServerEvent.self,
            #"{"seq":\#(seq),"time":\#(time ?? seq * 1000),"type":"msg","player":{"uuid":"\#(from.uuid)","name":"\#(from.name)"},"to":{"uuid":"\#(to.uuid)","name":"\#(to.name)"},"text":"\#(text)"}"#
        )
    }

    static func status(_ online: [Player]) -> String {
        let players = online.map { #"{"uuid":"\#($0.uuid)","name":"\#($0.name)"}"# }
        return #"{"server":{"id":"\#(serverID)","name":"S"},"online":[\#(players.joined(separator: ","))]}"#
    }

    static func json(_ event: ServerEvent) -> String {
        String(decoding: try! JSONEncoder().encode(event), as: UTF8.self)
    }

    static func page(_ events: [ServerEvent]) -> String {
        #"{"events":[\#(events.map(json).joined(separator: ","))]}"#
    }

    static func pairResponse(token: String, player: Player = alex, name: String = "Example Server", server: String = serverID) -> String {
        #"{"token":"\#(token)","player":{"uuid":"\#(player.uuid)","name":"\#(player.name)"},"server":{"id":"\#(server)","name":"\#(name)"}}"#
    }

    private static func decode<Value: Decodable>(_: Value.Type, _ json: String) -> Value {
        try! JSONDecoder().decode(Value.self, from: Data(json.utf8))
    }
}

/// The waits of what is tested, which last until the test ends them.
final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [Duration] = []
    private var open = false

    var durations: [Duration] { lock.withLock { asked } }
    func end() { lock.withLock { open = true } }

    func pause(_ duration: Duration) async throws {
        lock.withLock { asked.append(duration) }
        while !lock.withLock({ open }) { try await Task.sleep(for: .milliseconds(5)) }
    }
}

/// A server that answers from a table and keeps its streams open until the test ends them.
final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String: (status: Int, body: String, retryAfter: Int?, etag: String?)] = [:]
    private var log: [URLRequest] = []
    private var streams: [AsyncThrowingStream<String, any Error>.Continuation] = []
    private var streamStatus = 200
    private var down = false
    private var held: String?
    private var heldAddress: String?

    var requests: [URLRequest] { lock.withLock { log } }

    func requests(_ method: String, _ name: String) -> [URLRequest] {
        requests.filter { $0.httpMethod == method && $0.url?.path.hasSuffix("/" + name) == true }
    }

    /// A reply for one `host` wins over the one for every server. The name `events?before` answers
    /// only for a page of older events.
    func reply(
        _ method: String, _ name: String, _ status: Int, _ body: String = "",
        retryAfter: Int? = nil, etag: String? = nil, host: String = ""
    ) {
        lock.withLock { replies["\(host) \(method) \(name)"] = (status, body, retryAfter, etag) }
    }

    func refuseStreams(with status: Int) { lock.withLock { streamStatus = status } }

    /// Keeps requests of one method, or of all, waiting until `release`.
    func hold(_ method: String = "") { lock.withLock { held = method } }

    /// Keeps only the requests whose address contains `part` waiting until `release`.
    func hold(matching part: String) { lock.withLock { heldAddress = part } }

    func release() {
        lock.withLock {
            held = nil
            heldAddress = nil
        }
    }

    func isHeld(_ request: URLRequest) -> Bool {
        lock.withLock {
            if let heldAddress, request.url?.absoluteString.contains(heldAddress) == true { return true }
            return held == "" || (held != nil && held == request.httpMethod)
        }
    }

    func goOffline() { lock.withLock { down = true } }

    func goOnline() { lock.withLock { down = false } }

    /// Ends the open streams, which makes the client connect again.
    func dropStreams() {
        let open = lock.withLock {
            let open = streams
            streams = []
            return open
        }
        for stream in open { stream.finish() }
    }

    func push(_ line: String) {
        let open = lock.withLock { streams }
        for stream in open { stream.yield(line) }
    }

    func transport(_ report: @escaping @Sendable (Bool) async -> Void) -> any HTTPTransport {
        Transport(server: self, report: report)
    }

    private struct Transport: HTTPTransport {
        let server: FakeServer
        let report: @Sendable (Bool) async -> Void

        func send(_ request: URLRequest) async throws -> HTTPReply {
            let reply: (status: Int, body: String, retryAfter: Int?, etag: String?)? = try server.lock.withLock {
                server.log.append(request)
                if server.down { throw URLError(.notConnectedToInternet) }
                let name = request.url?.lastPathComponent ?? ""
                let key = "\(request.httpMethod ?? "") \(name)"
                if request.url?.query?.contains("before=") == true,
                    let older = server.replies[" \(key)?before"]
                {
                    return older
                }
                return server.replies["\(request.url?.host ?? "") \(key)"] ?? server.replies[" \(key)"]
            }
            while server.isHeld(request) { try await Task.sleep(for: .milliseconds(10)) }
            guard let reply else { throw URLError(.badServerResponse) }
            return HTTPReply(
                body: Data(reply.body.utf8), status: reply.status, retryAfter: reply.retryAfter,
                etag: reply.etag)
        }

        func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
            let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
            // Open before anyone can see the request or the report, or a test pushes to no stream.
            let (status, down) = server.lock.withLock {
                server.log.append(request)
                if !server.down && server.streamStatus == 200 { server.streams.append(continuation) }
                return (server.streamStatus, server.down)
            }
            if down || status != 200 {
                await report(false)
                if down { throw URLError(.notConnectedToInternet) }
                throw APIError(status: status, body: Data())
            }
            await report(true)
            return stream
        }
    }
}

extension XCTestCase {
    /// Waits for work that hops between tasks, without fixed delays.
    @MainActor
    func waitFor(
        _ what: String = "condition", file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) async {
        // Long, as a busy simulator can need seconds. Only a failure takes all of it.
        for _ in 0..<3000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }

    func temporaryFolder() -> URL {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
