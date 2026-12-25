import Foundation
import Observation
import Synchronization
import WaypostKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// Gets the picture of the head with this code from the web.
typealias HeadFetch = @Sendable (_ code: String) async throws -> Data

#if canImport(ImageIO)
/// A decoded head. A `CGImage` never changes, so it may cross actors.
struct HeadImage: @unchecked Sendable { let cgImage: CGImage }

extension HeadPicture {
    static func decode(_ data: Data) -> HeadImage? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard isHead(data), let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, options),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
            image.width == 8, image.height == 8,
            // Drawn here, so that broken pixels fail here and not on screen.
            let context = CGContext(
                data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return context.makeImage().map { HeadImage(cgImage: $0) }
    }
}
#endif

/// What the app takes for a head: a small, whole PNG of 8 by 8.
enum HeadPicture {
    static let limit = 16 * 1024

    struct TooLarge: Error {}

    /// Looks at the bytes before anything decodes them, so that a huge picture is never opened.
    static func isHead(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(limit + 1))
        guard bytes.count <= limit, bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            return false
        }
        var at = 8
        var pixels = false
        while at + 12 <= bytes.count {
            let length = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            let type = String(decoding: bytes[at + 4..<at + 8], as: UTF8.self)
            guard length <= bytes.count - at - 12 else { return false }
            if at == 8 {
                // The header comes first and starts with the width and the height.
                guard type == "IHDR", length == 13,
                    Array(bytes[at + 8..<at + 16]) == [0, 0, 0, 8, 0, 0, 0, 8]
                else { return false }
            }
            if type == "IDAT" { pixels = true }
            at += length + 12
            if type == "IEND" { return pixels && at == bytes.count }
        }
        return false
    }

    /// Whether a view at `frame`, in the space of its scroll view, is in the part that shows.
    /// Without a scroll view there is no such part to be outside of.
    static func inSight(_ frame: CGRect, of viewport: CGSize?) -> Bool {
        guard let viewport else { return true }
        // By hand, since rows that only touch an edge are not in sight.
        return frame.maxX > 0 && frame.minX < viewport.width
            && frame.maxY > 0 && frame.minY < viewport.height
    }

    /// Gives up as soon as there is more than a head can be, without waiting for the rest.
    static func collect<Bytes: AsyncSequence>(_ bytes: Bytes) async throws -> Data
    where Bytes.Element == UInt8 {
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw TooLarge() }
            data.append(byte)
        }
        return data
    }
}

/// The download from mc-heads.net, a third party. It gets the code of a skin and nothing else: not
/// the token, not a name, not a cookie.
struct HeadDownload: Sendable {
    private static let timeout: TimeInterval = 15

    static func request(for code: String) -> URLRequest? {
        guard SkinCode.isValid(code), let url = URL(string: "https://mc-heads.net/avatar/\(code)/8")
        else { return nil }
        return URLRequest(url: url, timeoutInterval: timeout)
    }

    #if canImport(Darwin)
    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return configuration
    }

    /// Lives as long as the app, like the one `Heads` that uses it.
    private let session = URLSession(
        configuration: HeadDownload.configuration, delegate: NoRedirects(), delegateQueue: nil)

    func head(_ code: String) async throws -> Data {
        guard let request = Self.request(for: code) else { throw URLError(.badURL) }
        return try await data(for: request)
    }

    func data(for request: URLRequest) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        // Ends the transfer when it is given up half way.
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try await HeadPicture.collect(bytes)
    }
    #endif
}

/// The heads kept on the phone, one file for each code, shared by all servers. The system may
/// empty the folder at any time.
actor HeadStore {
    static let capacity = 1000
    /// The site may have answered with a stand-in while something was wrong, so old pictures are
    /// asked for again.
    static let lifetime: TimeInterval = 30 * 86_400
    /// The last use is noted no more often than this, so that showing a head writes nothing.
    static let useStep: TimeInterval = 86_400

    private struct Entry: Codable {
        var fetched: Date
        var used: Date
    }

    private let folder: URL
    private var entries: [String: Entry]?

    init(folder: URL) {
        self.folder = folder
    }

    /// The kept picture and when it was downloaded.
    func read(_ code: String, now: Date) -> (image: HeadImage, fetched: Date)? {
        var all = load()
        guard let data = try? Data(contentsOf: file(code)), let image = HeadPicture.decode(data) else {
            if all.removeValue(forKey: code) != nil {
                try? FileManager.default.removeItem(at: file(code))
                save(all)
            }
            return nil
        }
        var entry = all[code] ?? Entry(fetched: .distantPast, used: .distantPast)
        if now.timeIntervalSince(entry.used) >= Self.useStep {
            entry.used = now
            all[code] = entry
            save(all)
        }
        return (image, entry.fetched)
    }

    /// Keeps a download. `nil`, and nothing kept, when it is not a head.
    func keep(_ data: Data, for code: String, now: Date) -> HeadImage? {
        guard let image = HeadPicture.decode(data) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var all = load()
        // A picture that cannot be written is still shown.
        guard (try? data.write(to: file(code), options: .atomic)) != nil else { return image }
        all[code] = Entry(fetched: now, used: now)
        while all.count > Self.capacity,
            let oldest = all.min(by: { ($0.value.used, $0.key) < ($1.value.used, $1.key) })?.key
        {
            all[oldest] = nil
            try? FileManager.default.removeItem(at: file(oldest))
        }
        save(all)
        return image
    }

    /// Says that a head held in memory was shown again.
    func use(_ code: String, now: Date) {
        var all = load()
        guard var entry = all[code], now.timeIntervalSince(entry.used) >= Self.useStep else { return }
        entry.used = now
        all[code] = entry
        save(all)
    }

    private var list: URL { folder.appending(path: "index.json") }

    private func file(_ code: String) -> URL { folder.appending(path: code) }

    /// The list on disk, made to agree with the files that are there.
    private func load() -> [String: Entry] {
        if let entries { return entries }
        let kept = (try? Data(contentsOf: list))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var all: [String: Entry] = [:]
        for name in names where SkinCode.isValid(name) {
            all[name] = kept[name] ?? lost(name)
        }
        entries = all
        return all
    }

    /// A file that the list lost was downloaded when it was last written.
    private func lost(_ code: String) -> Entry {
        let written = (try? file(code).resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
        return Entry(fetched: written, used: written)
    }

    private func save(_ all: [String: Entry]) {
        entries = all
        try? JSONEncoder().encode(all).write(to: list, options: .atomic)
    }
}

/// How many still wait for one head. A cancellation arrives on any thread, so the count has its
/// own lock.
private final class Waiters: Sendable {
    private let count = Mutex(0)
    var isEmpty: Bool { count.withLock { $0 == 0 } }
    func add(_ change: Int) { count.withLock { $0 += change } }
}

/// The heads for the screen: from memory, then from the phone, then from the web.
@MainActor @Observable
final class Heads {
    static let parallel = 4
    /// After a failed download.
    static let rest: TimeInterval = 600
    /// Between two times that the return of the server has the screen ask again.
    static let comebackPause: TimeInterval = 30

    /// Changes when the app comes back to the front and when the server is back, for what is on
    /// screen to ask again.
    private(set) var round = 0
    /// Times the app came back to the front.
    @ObservationIgnored private var returns = 0
    /// Times the screen was asked again because the server was back.
    @ObservationIgnored private var comebacks = 0
    @ObservationIgnored private var cameBack: Date?
    @ObservationIgnored private var waitingComeback: Task<Void, Never>?
    /// Waits between two comebacks. Replaced by tests.
    @ObservationIgnored var pause: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }
    private var images: [String: HeadImage] = [:]
    @ObservationIgnored private var active = false
    @ObservationIgnored private var fetched: [String: Date] = [:]
    @ObservationIgnored private var used: [String: Date] = [:]
    /// When a download failed, and whether the site was not reached at all.
    @ObservationIgnored private var failed: [String: (at: Date, unreached: Bool)] = [:]
    @ObservationIgnored private var running: [String: (task: Task<Void, Never>, waiters: Waiters)] = [:]
    @ObservationIgnored private var free = Heads.parallel
    @ObservationIgnored private var queue: [CheckedContinuation<Void, Never>] = []
    private let store: HeadStore
    private let now: @Sendable () -> Date
    private let fetch: HeadFetch

    init(folder: URL, now: @escaping @Sendable () -> Date = { Date() }, fetch: @escaping HeadFetch) {
        store = HeadStore(folder: folder)
        self.now = now
        self.fetch = fetch
    }

    /// For the demo: its pictures are here from the start and never age, so nothing is read,
    /// written or downloaded.
    convenience init(pictures: [String: Data]) {
        self.init(folder: URL.temporaryDirectory.appending(path: "no-heads")) { _ in
            throw URLError(.unsupportedURL)
        }
        for (code, data) in pictures {
            images[code] = HeadPicture.decode(data)
            fetched[code] = .distantFuture
        }
    }

    /// Nothing is downloaded while the app is not in front.
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        if active {
            returns += 1
            round += 1
        }
    }

    /// Called when the server is reached again after it was not. The network was likely away, so
    /// what it kept from being downloaded no longer has to rest. A server that comes and goes
    /// counts once in 30 seconds, and the one that has to wait is not forgotten.
    func reconnected() {
        guard waitingComeback == nil else { return }
        let left = cameBack.map { Self.comebackPause - now().timeIntervalSince($0) } ?? 0
        guard left > 0 else { return askAgain() }
        waitingComeback = Task {
            // Not more than the whole pause, should the clock have been set back.
            try? await pause(.seconds(min(left, Self.comebackPause)))
            waitingComeback = nil
            askAgain()
        }
    }

    private func askAgain() {
        cameBack = now()
        // A head that has a picture is not worth another request.
        failed = failed.filter { !$0.value.unreached || images[$0.key] != nil }
        comebacks += 1
        round += 1
    }

    /// Only what is in memory, so that drawing never waits.
    func image(for code: String) -> HeadImage? { images[code] }

    /// Whether the picture on screen is old enough to be asked for again.
    func isStale(_ code: String) -> Bool { images[code] != nil && stale(code) }

    /// Called when a head appears on screen. However often it is wanted, one load runs per code.
    /// Cancelling the call says that this one no longer waits.
    func load(_ code: String) async {
        guard SkinCode.isValid(code) else { return }
        let waiters: Waiters
        let task: Task<Void, Never>
        if let current = running[code] {
            (task, waiters) = current
        } else {
            if images[code] != nil && !stale(code) { return await noteUse(code) }
            let new = Waiters()
            waiters = new
            task = Task {
                await bring(code, for: new)
                running[code] = nil
            }
            running[code] = (task, new)
        }
        // Counted before the task gets to run, as both are on the main actor.
        waiters.add(1)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            waiters.add(-1)
        }
    }

    private func stale(_ code: String) -> Bool {
        fetched[code].map { now().timeIntervalSince($0) >= HeadStore.lifetime } ?? true
    }

    private func noteUse(_ code: String) async {
        let time = now()
        guard time.timeIntervalSince(used[code] ?? .distantPast) >= HeadStore.useStep else { return }
        used[code] = time
        await store.use(code, now: time)
    }

    private func bring(_ code: String, for waiters: Waiters) async {
        if images[code] == nil {
            let time = now()
            if let kept = await store.read(code, now: time) {
                images[code] = kept.image
                fetched[code] = kept.fetched
                used[code] = time
            }
        } else {
            await noteUse(code)
        }
        if images[code] != nil && !stale(code) { return }
        guard active, !resting(code) else { return }
        await takeSlot()
        defer { freeSlot() }
        // While this waited for its turn, the app may have left the front, or the rows that wanted
        // the head may have scrolled away. Then nothing is sent and nothing counts as failed.
        while active && !waiters.isEmpty {
            let started = (returns: returns, comebacks: comebacks)
            do {
                let data = try await fetch(code)
                let time = now()
                guard let image = await store.keep(data, for: code, now: time) else {
                    failed[code] = (time, false)
                    return
                }
                images[code] = image
                fetched[code] = time
                used[code] = time
                failed[code] = nil
                return
            } catch {
                // Leaving the app cuts downloads off, which says nothing about the next one, and
                // neither does a network that has come back since. Either error may only arrive
                // afterwards, and then the download is tried again here. For the network only
                // without a picture, as in `askAgain`.
                let unreached = Self.unreached(error)
                let cameBack = unreached && started.comebacks != comebacks && images[code] == nil
                if started.returns == returns && !cameBack {
                    if active { failed[code] = (now(), unreached) }
                    return
                }
            }
        }
    }

    private func resting(_ code: String) -> Bool {
        failed[code].map { now().timeIntervalSince($0.at) < Self.rest } ?? false
    }

    /// Whether the site was not reached at all, unlike an answer that cannot be used.
    private static func unreached(_ error: any Error) -> Bool {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
            .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff:
            true
        default: false
        }
    }

    private func takeSlot() async {
        if free > 0 {
            free -= 1
        } else {
            await withCheckedContinuation { queue.append($0) }
        }
    }

    private func freeSlot() {
        if queue.isEmpty { free += 1 } else { queue.removeFirst().resume() }
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension EnvironmentValues {
    /// The codes of the skins of the players of the server on screen.
    @Entry var skins: [UUID: String] = [:]
}
#endif
