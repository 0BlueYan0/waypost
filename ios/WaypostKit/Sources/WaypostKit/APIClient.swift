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
    /// There is no web map, or the mod is too old to have one.
    case noMap
    /// There are no quests, or the mod is too old to have any.
    case noQuests
    /// This chapter of quests is gone or hidden by now.
    case noChapter
    /// The mod is too old for what was asked.
    case notSupported
    /// Not an address of Bark.
    case badURL
    /// The notification service refused the test or could not be reached.
    case pushFailed
    /// How long the server says to wait, from 1 to 60 seconds, when it says so.
    case rateLimited(retryAfter: Int?)
    case server(status: Int)
    /// The server reported success with something this app cannot read.
    case invalidResponse
    case network(URLError.Code)

    /// What an `HTTPTransport` throws from `lines` when the status is not 200.
    public init(status: Int, body: Data) {
        self.init(status: status, body: body, retryAfter: nil)
    }

    init(status: Int, body: Data, retryAfter: Int?) {
        switch status {
        case 400 where Self.code(in: body) == "bad_url": self = .badURL
        case 400: self = .badRequest
        case 401: self = .unauthorized
        case 403: self = .notAllowed
        // A wrong address also gives 404, so only the server's own code means a missing player.
        case 404 where Self.code(in: body) == "unknown_player": self = .unknownPlayer
        case 404 where Self.code(in: body) == "no_map": self = .noMap
        case 404 where Self.code(in: body) == "no_quests": self = .noQuests
        case 404 where Self.code(in: body) == "no_chapter": self = .noChapter
        case 410: self = .codeExpired
        case 413: self = .tooLong
        case 429: self = .rateLimited(retryAfter: retryAfter)
        // A proxy in front of the server answers 502 too.
        case 502 where Self.code(in: body) == "push_failed": self = .pushFailed
        default: self = .server(status: status)
        }
    }

    private static func code(in body: Data) -> String? {
        struct Body: Decodable { let error: String }
        return (try? JSONDecoder().decode(Body.self, from: body))?.error
    }
}

public struct HTTPReply: Sendable {
    public let body: Data
    public let status: Int
    /// Seconds, from 1 to 60.
    public let retryAfter: Int?

    public let etag: String?

    public init(body: Data, status: Int, retryAfter: Int? = nil, etag: String? = nil) {
        self.etag = etag
        self.body = body
        self.status = status
        // The send button stays locked this long, so a proxy's large number must not count.
        self.retryAfter = retryAfter.map { min(max($0, 1), 60) }
    }

    /// The whole seconds in a `Retry-After` header. A date or anything else is `nil`.
    public static func seconds(retryAfter header: String?) -> Int? {
        let text = header?.trimmingCharacters(in: .whitespaces) ?? ""
        guard text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(text)
    }
}

public protocol HTTPTransport: Sendable {
    /// Returns the reply, whatever its status is.
    func send(_ request: URLRequest) async throws -> HTTPReply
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
                do {
                    try await follow(after: after) { $0 } receive: { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Like `stream`, for a caller that has to look at the server before every connection.
    ///
    /// `resume` gets the last `seq` received and returns the one to ask after. Its errors count
    /// like those of the connection. `receive` is awaited for each event before the next is read,
    /// so no event of an earlier connection is still on its way when `resume` runs.
    /// Returns when cancelled.
    public func follow(
        after: Int64, resume: @Sendable (Int64) async throws -> Int64,
        receive: @Sendable (ServerEvent) async -> Void
    ) async throws {
        var last = after
        var wait = 1
        while !Task.isCancelled {
            do {
                last = try await resume(last)
                var request = request(
                    "GET", "stream", query: [URLQueryItem(name: "after", value: String(last))])
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                for try await line in try await transport.lines(request) {
                    guard let received = SSEParser.parse(line) else { continue }
                    last = max(last, received.seq)
                    wait = 1
                    if let event = received.event { await receive(event) }
                }
            } catch let error as APIError where error == .unauthorized || error == .notAllowed {
                throw error
            } catch {
                // Anything else may pass, so it is retried.
            }
            do { try await sleep(.seconds(wait)) } catch { break }
            wait = min(wait * 2, 30)
        }
    }

    public func sendChat(_ text: String) async throws {
        _ = try await perform(post("chat", ["text": text]), expecting: 202)
    }

    public func sendMsg(to: String, _ text: String) async throws {
        _ = try await perform(post("msg", ["to": to, "text": text]), expecting: 202)
    }

    /// The skins of the players the server has seen. `nil` when the list is still the one `etag`
    /// names.
    public func skins(etag: String?) async throws -> SkinList? {
        var request = request("GET", "skins")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let response = try await exchange(request)
        if response.status == 304 && etag != nil { return nil }
        let data = try check(response, expecting: 200)
        struct Body: Decodable { let skins: [String: String] }
        var skins: [UUID: String] = [:]
        for (id, code) in try decode(Body.self, from: data).skins where SkinCode.isValid(code) {
            if let id = UUID(uuidString: id) { skins[id] = code }
        }
        return SkinList(skins: skins, etag: response.etag)
    }

    /// The maps of the server and who is on which.
    public func map() async throws -> MapOverview {
        try await mapAnswer(MapOverview.self, request("GET", "map"))
    }

    /// A cookie for `mapAddress`, as a web page cannot send the token with all it loads.
    public func mapSession() async throws -> MapSession {
        try await mapAnswer(MapSession.self, request("POST", "map/session"))
    }

    /// Where the web map is.
    public var mapAddress: URL { address("/map/") }

    /// All quests, in `zh-Hant` or `en`. `nil` when they are still those `etag` names.
    public func quests(language: String, etag: String?) async throws -> Tagged<QuestBook>? {
        try await questAnswer(QuestBook.self, "quests", language, etag)
    }

    /// What the quests of a chapter of the book say.
    public func questChapter(
        _ id: String, language: String, etag: String?
    ) async throws -> Tagged<QuestDetails>? {
        // The id comes from the server, and must not lead to another path.
        guard !id.isEmpty, id.utf8.allSatisfy(Self.isHex) else { throw APIError.badRequest }
        return try await questAnswer(QuestDetails.self, "quests/chapter/" + id, language, etag)
    }

    public func questProgress(
        language: String, etag: String?
    ) async throws -> Tagged<QuestProgress>? {
        try await questAnswer(QuestProgress.self, "quests/state", language, etag)
    }

    /// PNG files by name, for at most 64 names. Without those the server does not know.
    public func questIcons(_ names: [String]) async throws -> [String: Data] {
        struct Body: Decodable { let icons: [String: String] }
        let request = try send("POST", "quests/icons", ["icons": names])
        do {
            return try decode(Body.self, from: await perform(request, expecting: 200))
                .icons.compactMapValues { Data(base64Encoded: $0) }
        } catch APIError.server(status: 404) {
            throw APIError.noQuests
        }
    }

    private static func isHex(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
    }

    /// A 404 of an old mod has another code, and means the same here.
    private func questAnswer<Value: Decodable & Sendable>(
        _ type: Value.Type, _ name: String, _ language: String, _ etag: String?
    ) async throws -> Tagged<Value>? {
        var request = request("GET", name, query: [URLQueryItem(name: "lang", value: language)])
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let response = try await exchange(request)
        if response.status == 304 && etag != nil { return nil }
        do {
            let data = try check(response, expecting: 200)
            return Tagged(value: try decode(type, from: data), etag: response.etag, data: data)
        } catch APIError.server(status: 404) {
            throw APIError.noQuests
        }
    }

    public func push() async throws -> PushStatus {
        do {
            let request = request("GET", "push")
            return try decode(PushStatus.self, from: await perform(request, expecting: 200))
        } catch APIError.server(status: 404) {
            throw APIError.notSupported
        }
    }

    /// Replaces all of the settings. The first call turns notifications on. Without `url` the
    /// server keeps the address it has.
    public func setPush(url: String?, language: String, settings: PushSettings) async throws {
        let body = PushRequest(url: url, language: language, settings: settings)
        _ = try await perform(send("PUT", "push", body), expecting: 204)
    }

    /// Sends one notification, to `url` or to the stored address, and changes nothing.
    public func testPush(url: String?, language: String) async throws {
        let body = PushRequest(url: url, language: language, settings: nil)
        _ = try await perform(send("POST", "push/test", body), expecting: 204)
    }

    public func deletePush() async throws {
        _ = try await perform(request("DELETE", "push"), expecting: 204)
    }

    public func unpair() async throws {
        _ = try await perform(request("DELETE", "device"), expecting: 204)
    }

    /// Revokes another token of this server by its SHA-256 in lowercase hex.
    public func revoke(tokenHash: String) async throws {
        _ = try await perform(post("device/revoke", ["tokenHash": tokenHash]), expecting: 204)
    }

    /// A 404 of an old mod has another code, and means the same here.
    private func mapAnswer<Value: Decodable>(
        _ type: Value.Type, _ request: URLRequest
    ) async throws -> Value {
        do {
            return try decode(type, from: await perform(request, expecting: 200))
        } catch APIError.server(status: 404) {
            throw APIError.noMap
        }
    }

    private func address(_ suffix: String, query: [URLQueryItem] = []) -> URL {
        var address = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) ?? URLComponents()
        // The public address may have a path of its own, with or without a trailing slash.
        var path = address.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        address.percentEncodedPath = path + suffix
        address.queryItems = query.isEmpty ? nil : query
        address.fragment = nil

        return address.url ?? baseURL
    }

    private func request(
        _ method: String, _ name: String, query: [URLQueryItem] = [], authorized: Bool = true
    ) -> URLRequest {
        var request = URLRequest(url: address("/api/v1/" + name, query: query))
        request.httpMethod = method
        if authorized, let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func post(
        _ name: String, _ body: [String: String], authorized: Bool = true
    ) throws -> URLRequest {
        try send("POST", name, body, authorized: authorized)
    }

    private func send(
        _ method: String, _ name: String, _ body: some Encodable, authorized: Bool = true
    ) throws -> URLRequest {
        var request = request(method, name, authorized: authorized)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    private func perform(_ request: URLRequest, expecting expected: Int) async throws -> Data {
        try check(await exchange(request), expecting: expected)
    }

    private func exchange(_ request: URLRequest) async throws -> HTTPReply {
        do {
            return try await transport.send(request)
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
    }

    private func check(_ response: HTTPReply, expecting expected: Int) throws -> Data {
        let status = response.status
        if status == expected { return response.body }
        if (200..<300).contains(status) { throw APIError.invalidResponse }
        throw APIError(status: status, body: response.body, retryAfter: response.retryAfter)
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
