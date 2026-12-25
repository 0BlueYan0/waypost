import WaypostKit
import XCTest

@testable import Waypost

/// Pictures for the tests of the heads.
enum HeadFixtures {
    /// As mc-heads.net sent it, so this also says that a real download can be read.
    static let real = SampleData.alexHead

    static let code = String(repeating: "c", count: 64)

    static func codes(_ count: Int) -> [String] {
        (0..<count).map { String(format: "%064x", $0) }
    }

    /// `real` with a chunk of `length` bytes before its end.
    static func padded(_ length: Int) -> Data {
        var data = Data(real.dropLast(12))
        data.append(contentsOf: [0, 0, UInt8(length >> 8), UInt8(length & 255)])
        data.append(contentsOf: Array("teSt".utf8))
        data.append(Data(count: length + 4))
        data.append(real.suffix(12))
        return data
    }
}

/// Stands for the web site. Answers with a real head unless told otherwise.
private final class FakeSite: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var answer: Data? = HeadFixtures.real
    private var holding = false
    private var failures = 0
    private var error = URLError.Code.badServerResponse
    private var givesInAfter = Int.max

    var asked: [String] { lock.withLock { log } }
    /// `nil` makes every download fail.
    func reply(_ data: Data?) { lock.withLock { answer = data } }
    func failNext() { lock.withLock { failures = 1 } }
    /// Every download fails with this from now on.
    func fail(_ code: URLError.Code) {
        lock.withLock {
            answer = nil
            error = code
        }
    }
    /// Answers with a head again from the request after `count`, so that a download that never
    /// gives up ends and shows in the count instead of hanging the test.
    func giveIn(after count: Int) { lock.withLock { givesInAfter = count } }
    func hold() { lock.withLock { holding = true } }
    func release() { lock.withLock { holding = false } }

    func fetch(_ code: String) async throws -> Data {
        lock.withLock { log.append(code) }
        while lock.withLock({ holding }) { try await Task.sleep(for: .milliseconds(5)) }
        let cut = lock.withLock {
            defer { failures = max(failures - 1, 0) }
            return failures > 0
        }
        let reply = lock.withLock { log.count > givesInAfter ? HeadFixtures.real : answer }
        guard !cut, let data = reply else { throw URLError(lock.withLock { error }) }
        return data
    }
}

final class HeadPictureTests: XCTestCase {
    func testARealDownloadIsAHead() {
        XCTAssertTrue(HeadPicture.isHead(HeadFixtures.real))
        XCTAssertNotNil(HeadPicture.decode(HeadFixtures.real))
        XCTAssertTrue(HeadPicture.isHead(HeadFixtures.padded(15_000)))
        XCTAssertTrue(HeadPicture.isHead(SampleData.samHead))
        XCTAssertNotNil(HeadPicture.decode(SampleData.samHead))
    }

    func testAnythingElseIsNot() {
        var wide = HeadFixtures.real
        wide[19] = 16
        var tall = HeadFixtures.real
        tall[23] = 16
        let bad: [Data] = [
            Data(), Data("<html></html>".utf8), wide, tall,
            Data(HeadFixtures.real.prefix(33)), Data(HeadFixtures.real.dropLast(12)),
            HeadFixtures.padded(17_000),
        ]
        for data in bad {
            XCTAssertFalse(HeadPicture.isHead(data), "\(data.count) bytes")
            XCTAssertNil(HeadPicture.decode(data), "\(data.count) bytes")
        }
    }

    func testReadingStopsAtTheLimit() async {
        final class Count: @unchecked Sendable { var value = 0 }
        let count = Count()
        // Far longer than the limit, so reading all of it first would show in the count.
        let long = AsyncStream<UInt8>(unfolding: {
            count.value += 1
            return count.value > 100_000 ? nil : 0
        })
        do {
            _ = try await HeadPicture.collect(long)
            XCTFail("too much was taken")
        } catch {}
        XCTAssertEqual(count.value, HeadPicture.limit + 1)
    }

    func testWhatIsInSight() {
        let screen = CGSize(width: 390, height: 800)
        func seen(_ y: CGFloat) -> Bool {
            HeadPicture.inSight(CGRect(x: 20, y: y, width: 40, height: 40), of: screen)
        }
        XCTAssertTrue(seen(0))
        XCTAssertTrue(seen(-39))
        XCTAssertTrue(seen(799))
        XCTAssertFalse(seen(-40))
        XCTAssertFalse(seen(800))
        XCTAssertFalse(seen(3000))
        // Not in a scroll view.
        XCTAssertTrue(HeadPicture.inSight(CGRect(x: 0, y: 3000, width: 40, height: 40), of: nil))
    }

    func testTheAddressIsFixedAndCarriesNoToken() {
        let request = HeadDownload.request(for: HeadFixtures.code)
        XCTAssertEqual(
            request?.url?.absoluteString, "https://mc-heads.net/avatar/\(HeadFixtures.code)/8")
        XCTAssertEqual(request?.timeoutInterval, 15)
        XCTAssertNil(request?.value(forHTTPHeaderField: "Authorization"))
        for bad in ["", "../x", String(repeating: "a", count: 55), String(repeating: "A", count: 64)] {
            XCTAssertNil(HeadDownload.request(for: bad))
        }
    }
}

@MainActor
final class HeadsTests: XCTestCase {
    private let site = FakeSite()
    private let clock = TestClock()
    private var folder: URL!

    override func setUp() async throws { folder = temporaryFolder() }

    /// A new one on the same folder is the app after a restart.
    private func heads(active: Bool = true) -> Heads {
        let (site, clock) = (site, clock)
        let heads = Heads(folder: folder, now: { clock.now }, fetch: { try await site.fetch($0) })
        heads.setActive(active)
        return heads
    }

    private func days(_ count: Double) { clock.advance(count * 86_400) }

    func testAHeadIsDownloadedOnceAndKeptAcrossRestarts() async {
        let first = heads()
        XCTAssertNil(first.image(for: HeadFixtures.code))
        await first.load(HeadFixtures.code)
        XCTAssertNotNil(first.image(for: HeadFixtures.code))
        await first.load(HeadFixtures.code)
        let second = heads()
        await second.load(HeadFixtures.code)
        XCTAssertNotNil(second.image(for: HeadFixtures.code))
        XCTAssertEqual(site.asked, [HeadFixtures.code])
    }

    func testOneHeadWantedTenTimesAtOnceIsAskedForOnce() async {
        let heads = heads()
        site.hold()
        let all = (0..<10).map { _ in Task { await heads.load(HeadFixtures.code) } }
        await waitFor("asked") { !site.asked.isEmpty }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(site.asked.count, 1)
        site.release()
        for task in all { await task.value }
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
    }

    func testNoMoreThanFourAreDownloadedAtOnce() async {
        let heads = heads()
        site.hold()
        let all = HeadFixtures.codes(10).map { code in Task { await heads.load(code) } }
        await waitFor("asked") { site.asked.count >= 4 }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(site.asked.count, 4)
        site.release()
        for task in all { await task.value }
        XCTAssertEqual(site.asked.count, 10)
        XCTAssertTrue(HeadFixtures.codes(10).allSatisfy { heads.image(for: $0) != nil })
    }

    func testQueuedDownloadsAreNotSentInTheBackground() async {
        let heads = heads()
        site.hold()
        let all = HeadFixtures.codes(10).map { code in Task { await heads.load(code) } }
        await waitFor("asked") { site.asked.count >= 4 }
        try? await Task.sleep(for: .milliseconds(100))
        heads.setActive(false)
        site.release()
        for task in all { await task.value }
        XCTAssertEqual(site.asked.count, 4)
    }

    /// The failure of a download cut off by leaving may only arrive after the app is back.
    func testADownloadCutOffByLeavingIsTriedAgain() async {
        let heads = heads()
        site.hold()
        let loading = Task { await heads.load(HeadFixtures.code) }
        await waitFor("asked") { !site.asked.isEmpty }
        heads.setActive(false)
        heads.setActive(true)
        site.failNext()
        site.release()
        await loading.value
        XCTAssertEqual(site.asked.count, 2)
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
    }

    func testADownloadThatKeepsFailingAfterBeingCutOffIsTriedOnlyOnceMore() async {
        let heads = heads()
        site.reply(nil)
        site.giveIn(after: 5)
        site.hold()
        let loading = Task { await heads.load(HeadFixtures.code) }
        await waitFor("asked") { !site.asked.isEmpty }
        heads.setActive(false)
        heads.setActive(true)
        site.release()
        await loading.value
        XCTAssertEqual(site.asked.count, 2)
        await heads.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 2)
    }

    /// A row that scrolled away cancels its wait.
    func testAQueuedDownloadThatNobodyWaitsForIsNotSent() async {
        let heads = heads()
        site.hold()
        let codes = HeadFixtures.codes(10)
        let all = codes.map { code in (code, Task { await heads.load(code) }) }
        await waitFor("asked") { site.asked.count >= 4 }
        try? await Task.sleep(for: .milliseconds(100))
        let sent = Set(site.asked)
        for (code, task) in all where !sent.contains(code) { task.cancel() }
        site.release()
        for (_, task) in all { await task.value }
        XCTAssertEqual(site.asked.count, 4)
        // Not a failure: it is asked for as soon as someone wants it again.
        let dropped = codes.first { !sent.contains($0) }!
        await heads.load(dropped)
        XCTAssertEqual(site.asked.count, 5)
        XCTAssertNotNil(heads.image(for: dropped))
    }

    func testAQueuedDownloadThatSomeoneStillWaitsForIsSent() async {
        let heads = heads()
        site.hold()
        let first = HeadFixtures.codes(4).map { code in Task { await heads.load(code) } }
        await waitFor("asked") { site.asked.count >= 4 }
        let gone = Task { await heads.load(HeadFixtures.code) }
        let staying = Task { await heads.load(HeadFixtures.code) }
        try? await Task.sleep(for: .milliseconds(100))
        gone.cancel()
        site.release()
        for task in first + [gone, staying] { await task.value }
        XCTAssertEqual(site.asked.count, 5)
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
    }

    func testAHeadKeptFor30DaysSaysSoAndStillShows() async {
        let heads = heads()
        XCTAssertFalse(heads.isStale(HeadFixtures.code))
        await heads.load(HeadFixtures.code)
        days(29)
        XCTAssertFalse(heads.isStale(HeadFixtures.code))
        days(2)
        XCTAssertTrue(heads.isStale(HeadFixtures.code))
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
    }

    func testWithoutTheListTheFileTellsWhenItWasDownloaded() async throws {
        await heads().load(HeadFixtures.code)
        try FileManager.default.setAttributes(
            [.modificationDate: clock.now], ofItemAtPath: file(HeadFixtures.code).path)
        try FileManager.default.removeItem(at: folder.appending(path: "index.json"))
        days(29)
        await heads().load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 1)
        try FileManager.default.removeItem(at: folder.appending(path: "index.json"))
        days(2)
        await heads().load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 2)
    }

    func testACodeThatIsNoHashIsNotAskedFor() async {
        let heads = heads()
        for bad in ["", "../x", String(repeating: "a", count: 65)] { await heads.load(bad) }
        XCTAssertEqual(site.asked, [])
    }

    func testAFailureIsNotTriedAgainForTenMinutes() async {
        let heads = heads()
        site.reply(nil)
        await heads.load(HeadFixtures.code)
        XCTAssertNil(heads.image(for: HeadFixtures.code))
        site.reply(HeadFixtures.real)
        clock.advance(599)
        await heads.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 1)
        clock.advance(2)
        await heads.load(HeadFixtures.code)
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
    }

    func testWhatIsNotAHeadIsNeitherShownNorKept() async {
        let heads = heads()
        site.reply(Data("<html></html>".utf8))
        await heads.load(HeadFixtures.code)
        XCTAssertNil(heads.image(for: HeadFixtures.code))
        XCTAssertFalse(exists(HeadFixtures.code))
    }

    func testNothingIsDownloadedInTheBackground() async {
        let heads = heads(active: false)
        await heads.load(HeadFixtures.code)
        XCTAssertEqual(site.asked, [])
        let round = heads.round
        heads.setActive(true)
        // What is on screen asks again when the round changes.
        XCTAssertNotEqual(heads.round, round)
        await heads.load(HeadFixtures.code)
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
    }

    func testAKeptHeadShowsInTheBackground() async {
        await heads().load(HeadFixtures.code)
        let after = heads(active: false)
        await after.load(HeadFixtures.code)
        XCTAssertNotNil(after.image(for: HeadFixtures.code))
        XCTAssertEqual(site.asked.count, 1)
    }

    func testAfter30DaysTheHeadIsFetchedAgainAndAFailureKeepsTheOldOne() async {
        let first = heads()
        await first.load(HeadFixtures.code)
        days(29)
        await first.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 1)
        days(2)
        site.reply(nil)
        let second = heads()
        await second.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 2)
        XCTAssertNotNil(second.image(for: HeadFixtures.code))
        site.reply(HeadFixtures.padded(100))
        clock.advance(601)
        await second.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 3)
        XCTAssertEqual(try? Data(contentsOf: file(HeadFixtures.code)), HeadFixtures.padded(100))
        await heads().load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 3)
    }

    func testAHeadTheSystemRemovedOrABrokenFileIsFetchedAgain() async throws {
        await heads().load(HeadFixtures.code)
        try FileManager.default.removeItem(at: file(HeadFixtures.code))
        await heads().load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 2)
        try Data("broken".utf8).write(to: file(HeadFixtures.code))
        try Data("{".utf8).write(to: folder.appending(path: "index.json"))
        let after = heads()
        await after.load(HeadFixtures.code)
        XCTAssertNotNil(after.image(for: HeadFixtures.code))
        XCTAssertEqual(site.asked.count, 3)
    }

    func testDrawingAHeadAgainWritesNothing() async throws {
        let first = heads()
        await first.load(HeadFixtures.code)
        let index = folder.appending(path: "index.json")
        try FileManager.default.removeItem(at: index)
        clock.advance(3600)
        await first.load(HeadFixtures.code)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
        // The next day the use is noted once.
        days(1)
        await first.load(HeadFixtures.code)
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.path))
    }

    func testPastAThousandTheLongestUnusedGoes() async {
        XCTAssertEqual(HeadStore.capacity, 1000)
        let store = HeadStore(folder: folder)
        let codes = HeadFixtures.codes(1001)
        for code in codes.prefix(1000) {
            clock.advance(1)
            _ = await store.keep(HeadFixtures.real, for: code, now: clock.now)
        }
        days(2)
        // The oldest is used again, so the second oldest is now the longest unused.
        await store.use(codes[0], now: clock.now)
        _ = await store.keep(HeadFixtures.real, for: codes[1000], now: clock.now)
        XCTAssertTrue(exists(codes[0]))
        XCTAssertFalse(exists(codes[1]))
        XCTAssertTrue(exists(codes[2]))
        XCTAssertTrue(exists(codes[1000]))
    }

    // MARK: The server is back

    /// What means that the site was not reached at all.
    private static let noConnection: [URLError.Code] = [
        .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
        .dnsLookupFailed, .timedOut, .dataNotAllowed, .internationalRoamingOff,
    ]

    func testAHeadTheNetworkKeptAwayIsAskedForOnceTheServerIsBack() async {
        let heads = heads()
        let codes = HeadFixtures.codes(Self.noConnection.count)
        for (code, error) in zip(codes, Self.noConnection) {
            site.fail(error)
            await heads.load(code)
        }
        site.reply(HeadFixtures.real)
        let round = heads.round
        heads.reconnected()
        // What is on screen asks again when the round changes.
        XCTAssertNotEqual(heads.round, round)
        for (code, error) in zip(codes, Self.noConnection) {
            await heads.load(code)
            XCTAssertNotNil(heads.image(for: code), "\(error.rawValue)")
        }
        XCTAssertEqual(site.asked.count, codes.count * 2)
    }

    func testASiteThatAnsweredWronglyIsNotAskedAgainByAComeback() async {
        let heads = heads()
        let codes = HeadFixtures.codes(2)
        site.fail(.badServerResponse)
        await heads.load(codes[0])
        site.reply(Data("<html></html>".utf8))
        await heads.load(codes[1])
        site.reply(HeadFixtures.real)
        heads.reconnected()
        for code in codes { await heads.load(code) }
        XCTAssertEqual(site.asked.count, 2)
        clock.advance(601)
        await heads.load(codes[0])
        XCTAssertEqual(site.asked.count, 3)
    }

    func testComebacksAskAtMostOnceIn30Seconds() async {
        let heads = heads()
        let pauses = Pauses()
        heads.pause = pauses.pause
        site.fail(.timedOut)
        await heads.load(HeadFixtures.code)
        heads.reconnected()
        await heads.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 2)
        let round = heads.round
        clock.advance(10)
        heads.reconnected()
        heads.reconnected()
        await heads.load(HeadFixtures.code)
        XCTAssertEqual(heads.round, round)
        XCTAssertEqual(site.asked.count, 2)
        // The one that has to wait is not forgotten.
        await waitFor("pause") { pauses.durations == [.seconds(20)] }
        site.reply(HeadFixtures.real)
        clock.advance(20)
        pauses.end()
        await waitFor("asked again") { heads.round != round }
        await heads.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 3)
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
        clock.advance(30)
        let later = heads.round
        heads.reconnected()
        XCTAssertNotEqual(heads.round, later)
        XCTAssertEqual(pauses.durations, [.seconds(20)])
    }

    func testAComebackSendsNothingForAHeadThatHasAPicture() async {
        let heads = heads()
        await heads.load(HeadFixtures.code)
        days(31)
        site.fail(.notConnectedToInternet)
        await heads.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 2)
        site.reply(HeadFixtures.real)
        heads.reconnected()
        await heads.load(HeadFixtures.code)
        XCTAssertEqual(site.asked.count, 2)
    }

    /// A download may still run when the server is back, and only then give up.
    func testADownloadThatGivesUpAfterTheServerIsBackIsTriedAgain() async {
        let heads = heads()
        site.fail(.timedOut)
        site.giveIn(after: 1)
        site.hold()
        let loading = Task { await heads.load(HeadFixtures.code) }
        await waitFor("asked") { !site.asked.isEmpty }
        heads.reconnected()
        site.release()
        await loading.value
        XCTAssertEqual(site.asked.count, 2)
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
    }

    func testAnOldPictureIsNotTriedAgainWhenTheServerIsBack() async {
        let heads = heads()
        await heads.load(HeadFixtures.code)
        days(31)
        site.fail(.timedOut)
        site.hold()
        let loading = Task { await heads.load(HeadFixtures.code) }
        await waitFor("asked") { site.asked.count == 2 }
        heads.reconnected()
        site.release()
        await loading.value
        XCTAssertEqual(site.asked.count, 2)
        XCTAssertNotNil(heads.image(for: HeadFixtures.code))
    }

    func testAWrongAnswerAfterTheServerIsBackIsNotTriedAgain() async {
        let heads = heads()
        site.fail(.badServerResponse)
        site.giveIn(after: 1)
        site.hold()
        let loading = Task { await heads.load(HeadFixtures.code) }
        await waitFor("asked") { !site.asked.isEmpty }
        heads.reconnected()
        site.release()
        await loading.value
        XCTAssertEqual(site.asked.count, 1)
    }

    private func file(_ code: String) -> URL { folder.appending(path: code) }
    private func exists(_ code: String) -> Bool {
        FileManager.default.fileExists(atPath: file(code).path)
    }
}
