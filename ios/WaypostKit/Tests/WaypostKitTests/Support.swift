import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import WaypostKit

enum Samples {
    /// Walks up from this file, so the tests work from any working directory.
    static let directory: URL = {
        var folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while folder.path != "/" {
            let candidate = folder.appendingPathComponent("protocol/samples")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            folder = folder.deletingLastPathComponent()
        }
        fatalError("protocol/samples not found above \(#filePath)")
    }()

    static func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func lines(_ name: String) throws -> [String] {
        String(decoding: try data(name), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }
}

/// Key order and UUID case carry no meaning, so both are normalized away.
func canonicalJSON(_ data: Data) throws -> String {
    let object = try JSONSerialization.jsonObject(with: data)
    let sorted = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(decoding: sorted, as: UTF8.self).lowercased()
}

func eventLine(_ seq: Int, type: String = "join") -> String {
    #"data: {"seq":\#(seq),"time":1,"type":"\#(type)"}"#
}

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    enum Connection {
        /// Delivers the lines, then ends the response, with an error if one is given.
        case lines([String], then: (any Error)? = nil)
        case fail(any Error)
        /// Stays open until the reader goes away.
        case hang([String])
    }

    private let lock = NSLock()
    private var responses: [Result<HTTPReply, any Error>]
    private var connections: [Connection]
    private var recorded: [URLRequest] = []
    private var closedCount = 0

    init(responses: [Result<HTTPReply, any Error>] = [], connections: [Connection] = []) {
        self.responses = responses
        self.connections = connections
    }

    convenience init(_ status: Int, _ body: Data = Data()) {
        self.init(responses: [.success(HTTPReply(body: body, status: status))])
    }

    var requests: [URLRequest] { lock.withLock { recorded } }
    var closed: Int { lock.withLock { closedCount } }

    func send(_ request: URLRequest) async throws -> HTTPReply {
        try lock.withLock {
            recorded.append(request)
            return responses.removeFirst()
        }.get()
    }

    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        let connection: Connection = lock.withLock {
            recorded.append(request)
            // An exhausted script ends the client's reconnect loop.
            return connections.isEmpty ? .fail(APIError.unauthorized) : connections.removeFirst()
        }
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        switch connection {
        case .fail(let error):
            throw error
        case .lines(let lines, let error):
            lines.forEach { continuation.yield($0) }
            continuation.finish(throwing: error)
        case .hang(let lines):
            continuation.onTermination = { [self] _ in lock.withLock { closedCount += 1 } }
            lines.forEach { continuation.yield($0) }
        }
        return stream
    }
}

final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []

    var durations: [Duration] { lock.withLock { recorded } }

    func sleep(_ duration: Duration) async throws {
        lock.withLock { recorded.append(duration) }
        try Task.checkCancellation()
    }
}
