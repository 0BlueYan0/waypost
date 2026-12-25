import Foundation
import Network
import WaypostKit
import XCTest

@testable import Waypost

/// A plain HTTP server on the loopback interface, so that redirects and timeouts are real.
final class LocalServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var heads: [String] = []
    private var closed = 0
    private var connections: [NWConnection] = []
    /// Written as it is. The connection stays open when `keepOpen` is set.
    private let response: String
    private let keepOpen: Bool

    var requests: [String] { lock.withLock { heads } }
    var closedConnections: Int { lock.withLock { closed } }
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }

    init(response: String, keepOpen: Bool = false) async throws {
        self.response = response
        self.keepOpen = keepOpen
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        let (ready, continuation) = AsyncStream<Void>.makeStream()
        listener.stateUpdateHandler = { if case .ready = $0 { continuation.yield() } }
        listener.start(queue: .global())
        for await _ in ready { break }
    }

    deinit {
        listener.cancel()
        for connection in connections { connection.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: .global())
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self else { return }
            lock.withLock { heads.append(String(decoding: data ?? Data(), as: UTF8.self)) }
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                if !self.keepOpen { connection.cancel() } else { self.watch(connection) }
            })
        }
    }

    private func watch(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            guard let self else { return }
            if isComplete || error != nil {
                lock.withLock { closed += 1 }
            } else {
                watch(connection)
            }
        }
    }
}

final class TransportTests: XCTestCase {
    private final class States: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        var all: [Bool] { lock.withLock { values } }
        func add(_ value: Bool) { lock.withLock { values.append(value) } }
    }

    private let states = States()

    private func transport(idle: TimeInterval = 45) -> URLSessionTransport {
        URLSessionTransport(idleTimeout: idle) { [states] in states.add($0) }
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        return request
    }

    private func response(_ status: String, _ headers: [String] = [], _ body: String = "") -> String {
        (["HTTP/1.1 \(status)", "Connection: close"] + headers).joined(separator: "\r\n") + "\r\n\r\n" + body
    }

    func testARedirectIsNotFollowed() async throws {
        let second = try await LocalServer(response: response("200 OK"))
        let first = try await LocalServer(response: response(
            "307 Temporary Redirect", ["Location: \(second.url.absoluteString)", "Content-Length: 0"]))

        let redirect = try await transport().send(request(first.url))
        XCTAssertEqual(redirect.status, 307)
        do {
            _ = try await transport().lines(request(first.url))
            XCTFail("a redirect is not a stream")
        } catch {
            XCTAssertEqual(error as? APIError, .server(status: 307))
        }
        XCTAssertEqual(first.requests.count, 2)
        XCTAssertEqual(second.requests, [])
    }

    func testNoCookiesAreKept() async throws {
        let server = try await LocalServer(response: response("200 OK", ["Set-Cookie: a=b", "Content-Length: 0"]))
        let transport = transport()
        _ = try await transport.send(request(server.url))
        _ = try await transport.send(request(server.url))
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertFalse(server.requests[1].contains("Cookie:"))
    }

    func testAStreamReportsItsStateAndGivesUpWhenSilent() async throws {
        let server = try await LocalServer(
            response: "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: 1\n\n", keepOpen: true)
        var lines: [String] = []
        do {
            for try await line in try await transport(idle: 1).lines(request(server.url)) {
                XCTAssertEqual(states.all, [true])
                lines.append(line)
            }
            XCTFail("a silent stream has to fail")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(lines, ["data: 1"])
        XCTAssertEqual(states.all, [true, false])
    }

    func testTheReplyCarriesRetryAfter() async throws {
        let server = try await LocalServer(
            response: response("429 Too Many Requests", ["Retry-After: 7", "Content-Length: 0"]))
        let reply = try await transport().send(request(server.url))
        XCTAssertEqual(reply.status, 429)
        XCTAssertEqual(reply.retryAfter, 7)
    }

    func testARefusedStreamThrowsTheStatusAndBody() async throws {
        let server = try await LocalServer(response: response("404 Not Found", [], #"{"error":"unknown_player"}"#))
        do {
            _ = try await transport().lines(request(server.url))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? APIError, .unknownPlayer)
        }
        XCTAssertEqual(states.all, [false])
    }

    @MainActor
    func testCancellingTheReaderClosesTheConnection() async throws {
        let server = try await LocalServer(
            response: "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: 1\n\n", keepOpen: true)
        let stream = try await transport().lines(request(server.url))
        let reader = Task { for try await _ in stream {} }
        try await Task.sleep(for: .milliseconds(200))
        reader.cancel()
        await waitFor("close") { server.closedConnections == 1 }
    }
}

/// The download of a head, against real redirects and lengths.
final class HeadDownloadTests: XCTestCase {
    private func answer(_ head: String, body: String = "") -> String {
        "HTTP/1.1 \(head)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
    }

    private func download(from server: LocalServer) async throws -> Data {
        try await HeadDownload().data(for: URLRequest(url: server.url))
    }

    func testABodyIsTakenFromA200Only() async throws {
        let good = try await LocalServer(response: answer("200 OK", body: "abc"))
        let data = try await download(from: good)
        XCTAssertEqual(data, Data("abc".utf8))
        XCTAssertFalse(good.requests[0].contains("Authorization"))
        XCTAssertFalse(good.requests[0].contains("Cookie"))
        for status in ["404 Not Found", "500 Internal Server Error", "204 No Content"] {
            let server = try await LocalServer(response: answer(status))
            do {
                _ = try await download(from: server)
                XCTFail(status)
            } catch {}
        }
    }

    func testARedirectIsNotFollowed() async throws {
        let target = try await LocalServer(response: answer("200 OK", body: "abc"))
        let server = try await LocalServer(
            response: answer("302 Found\r\nLocation: \(target.url.absoluteString)"))
        do {
            _ = try await download(from: server)
            XCTFail("followed")
        } catch {}
        XCTAssertEqual(target.requests, [])
    }

    func testMoreThan16KBIsGivenUp() async throws {
        let server = try await LocalServer(
            response: answer("200 OK", body: String(repeating: "a", count: 17_000)))
        do {
            _ = try await download(from: server)
            XCTFail("too much was taken")
        } catch {}
    }

    func testNothingReachesTheDisk() {
        let configuration = HeadDownload.configuration
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 15)
    }
}
