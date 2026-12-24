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

/// A server that answers from a table and keeps its streams open until the test ends them.
final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String: (Int, String)] = [:]
    private var log: [URLRequest] = []
    private var streams: [AsyncThrowingStream<String, any Error>.Continuation] = []
    private var streamStatus = 200
    private var down = false
    private var held = false

    var requests: [URLRequest] { lock.withLock { log } }

    func requests(_ method: String, _ name: String) -> [URLRequest] {
        requests.filter { $0.httpMethod == method && $0.url?.path.hasSuffix("/" + name) == true }
    }

    func reply(_ method: String, _ name: String, _ status: Int, _ body: String = "") {
        lock.withLock { replies["\(method) \(name)"] = (status, body) }
    }

    func refuseStreams(with status: Int) { lock.withLock { streamStatus = status } }

    /// Keeps requests waiting until `release`.
    func hold() { lock.withLock { held = true } }

    func release() { lock.withLock { held = false } }

    var isHeld: Bool { lock.withLock { held } }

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

        func send(_ request: URLRequest) async throws -> (Data, Int) {
            let reply: (Int, String)? = try server.lock.withLock {
                server.log.append(request)
                if server.down { throw URLError(.notConnectedToInternet) }
                let name = request.url?.lastPathComponent ?? ""
                return server.replies["\(request.httpMethod ?? "") \(name)"]
            }
            while server.isHeld { try await Task.sleep(for: .milliseconds(10)) }
            guard let reply else { throw URLError(.badServerResponse) }
            return (Data(reply.1.utf8), reply.0)
        }

        func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
            let (status, down) = server.lock.withLock {
                server.log.append(request)
                return (server.streamStatus, server.down)
            }
            if down || status != 200 {
                await report(false)
                if down { throw URLError(.notConnectedToInternet) }
                throw APIError(status: status, body: Data())
            }
            await report(true)
            let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
            server.lock.withLock { server.streams.append(continuation) }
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
        for _ in 0..<500 {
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
