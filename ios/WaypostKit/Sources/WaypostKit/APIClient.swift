import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Why a request failed. No case carries text from the request or the response, because either
/// could contain the token.
public enum APIError: Error, Equatable, Sendable {
    case badRequest
    /// Pair again.
    case unauthorized
    case notAllowed
    case unknownPlayer
    case codeExpired
    case tooLong
    case rateLimited
    case server(status: Int)
    /// The server reported success with something this app cannot read.
    case invalidResponse
    case network(URLError.Code)

    /// What an `HTTPTransport` throws from `lines` when the status is not 200.
    public init(status: Int, body: Data) {
        switch status {
        case 400: self = .badRequest
        case 401: self = .unauthorized
        case 403: self = .notAllowed
        // A wrong address also gives 404, so only the server's own code means a missing player.
        case 404 where Self.code(in: body) == "unknown_player": self = .unknownPlayer
        case 410: self = .codeExpired
        case 413: self = .tooLong
        case 429: self = .rateLimited
        default: self = .server(status: status)
        }
    }

    private static func code(in body: Data) -> String? {
        struct Body: Decodable { let error: String }
        return (try? JSONDecoder().decode(Body.self, from: body))?.error
    }
}

public protocol HTTPTransport: Sendable {
    /// Returns the body and the status, whatever the status is.
    func send(_ request: URLRequest) async throws -> (Data, Int)
    /// The lines of a streaming response. Throws `APIError(status:body:)` unless the status is
    /// 200. Cancelling the reader of the stream has to close the connection.
    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error>
}

public struct APIClient: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    private let baseURL: URL
    private let token: String?
    private let transport: any HTTPTransport
    /// Replaced by tests, so that they do not wait for real.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    public init(baseURL: URL, token: String?, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
    }

    public var description: String { "APIClient" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public func pair(code: String, deviceName: String) async throws -> PairResult {
        let request = try post("pair", ["code": code, "deviceName": deviceName], authorized: false)
        return try decode(PairResult.self, from: await perform(request, expecting: 200))
    }

    public func status() async throws -> ServerStatus {
        let request = request("GET", "status")
        return try decode(ServerStatus.self, from: await perform(request, expecting: 200))
    }

    /// Newest first. Events this version does not know or cannot read are left out.
    public func events(before: Int64?, limit: Int) async throws -> [ServerEvent] {
        /// Never fails, so that one unreadable event does not take the page with it.
        struct Element: Decodable {
            let received: ReceivedEvent?
            init(from decoder: any Decoder) { received = try? ReceivedEvent(from: decoder) }
        }
        struct Body: Decodable { let events: [Element?] }
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let before {
            query.insert(URLQueryItem(name: "before", value: String(before)), at: 0)
        }
        let request = request("GET", "events", query: query)
        return try decode(Body.self, from: await perform(request, expecting: 200))
            .events.compactMap { $0?.received?.event }
    }

    /// Events after `after`, then new ones as they happen. Reconnects by itself, waiting 1, 2, 4
    /// and up to 30 seconds. Ends with an error only when the server refuses the token.
    public func stream(after: Int64) -> AsyncThrowingStream<ServerEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var last = after
                var wait = 1
                while !Task.isCancelled {
                    do {
                        var request = request(
                            "GET", "stream",
                            query: [URLQueryItem(name: "after", value: String(last))])
                        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                        for try await line in try await transport.lines(request) {
                            guard let received = SSEParser.parse(line) else { continue }
                            last = max(last, received.seq)
                            wait = 1
                            if let event = received.event { continuation.yield(event) }
                        }
                    } catch let error as APIError where error == .unauthorized || error == .notAllowed
                    {
                        continuation.finish(throwing: error)
                        return
                    } catch {
                        // Anything else may pass, so it is retried.
                    }
                    do { try await sleep(.seconds(wait)) } catch { break }
                    wait = min(wait * 2, 30)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func sendChat(_ text: String) async throws {
        _ = try await perform(post("chat", ["text": text]), expecting: 202)
    }

    public func sendMsg(to: String, _ text: String) async throws {
        _ = try await perform(post("msg", ["to": to, "text": text]), expecting: 202)
    }

    public func unpair() async throws {
        _ = try await perform(request("DELETE", "device"), expecting: 204)
    }

    private func request(
        _ method: String, _ name: String, query: [URLQueryItem] = [], authorized: Bool = true
    ) -> URLRequest {
        var address = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) ?? URLComponents()
        // The public address may have a path of its own, with or without a trailing slash.
        var path = address.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        address.percentEncodedPath = path + "/api/v1/" + name
        address.queryItems = query.isEmpty ? nil : query
        address.fragment = nil

        var request = URLRequest(url: address.url ?? baseURL)
        request.httpMethod = method
        if authorized, let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func post(
        _ name: String, _ body: [String: String], authorized: Bool = true
    ) throws -> URLRequest {
        var request = request("POST", name, authorized: authorized)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func perform(_ request: URLRequest, expecting expected: Int) async throws -> Data {
        let response: (Data, Int)
        do {
            response = try await transport.send(request)
        } catch let error as APIError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            // `URLSession` reports a cancelled task this way. Callers check for one kind only.
            throw CancellationError()
        } catch {
            // The original error may describe the request, headers included.
            throw APIError.network((error as? URLError)?.code ?? .unknown)
        }
        let (body, status) = response
        if status == expected { return body }
        if (200..<300).contains(status) { throw APIError.invalidResponse }
        throw APIError(status: status, body: body)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            // A decoding error quotes the input, which for pairing holds the token.
            throw APIError.invalidResponse
        }
    }
}
