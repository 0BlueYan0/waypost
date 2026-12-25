import Foundation
import WaypostKit

/// Makes the transport for one connection. The closure says whether its stream is up.
typealias TransportFactory =
    @Sendable (_ onConnection: @escaping @Sendable (Bool) async -> Void) -> any HTTPTransport

final class URLSessionTransport: HTTPTransport {
    private let session: URLSession
    private let idleTimeout: TimeInterval
    private let onConnection: @Sendable (Bool) async -> Void

    /// The server sends a ping every 15 seconds, so 45 quiet seconds mean the line is gone.
    init(
        idleTimeout: TimeInterval = 45,
        onConnection: @escaping @Sendable (Bool) async -> Void = { _ in }
    ) {
        // Ephemeral and without either store, so that nothing reaches the disk.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        self.idleTimeout = idleTimeout
        self.onConnection = onConnection
    }

    deinit {
        // The session keeps its delegate and itself alive until it is told to finish.
        session.finishTasksAndInvalidate()
    }

    func send(_ request: URLRequest) async throws -> HTTPReply {
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        return HTTPReply(
            body: data, status: http?.statusCode ?? 0,
            retryAfter: HTTPReply.seconds(retryAfter: http?.value(forHTTPHeaderField: "Retry-After")),
            etag: http?.value(forHTTPHeaderField: "ETag"))
    }

    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        var request = request
        request.timeoutInterval = idleTimeout
        let bytes: URLSession.AsyncBytes
        do {
            let (received, response) = try await session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                var body = Data()
                for try await byte in received {
                    body.append(byte)
                    if body.count >= 4096 { break }
                }
                received.task.cancel()
                throw APIError(status: status, body: body)
            }
            bytes = received
        } catch {
            await onConnection(false)
            throw error
        }
        await onConnection(true)
        let onConnection = onConnection
        return AsyncThrowingStream { continuation in
            let reader = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    await onConnection(false)
                    continuation.finish()
                } catch {
                    await onConnection(false)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                bytes.task.cancel()
            }
        }
    }
}

/// `URLSession` would repeat the `Authorization` header to wherever a redirect points, and would
/// let a picture of a head come from another site.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
