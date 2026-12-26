import WaypostKit
import XCTest

@testable import Waypost

extension XCTestCase {
    /// Runs `call` while the server holds its requests, checks how many of one kind went out, and
    /// lets everything go.
    @MainActor
    fileprivate func whileHeld(
        _ server: FakeServer, _ method: String, _ name: String, count: Int,
        file: StaticString, line: UInt, _ call: @escaping @MainActor () async -> Void
    ) async {
        let second = Task { await call() }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.requests(method, name).count, count, file: file, line: line)
        server.release()
        await second.value
    }
}

/// The time the tests move by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_000_000)

    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

@MainActor
final class TimelineModelTests: XCTestCase {
    private let server = FakeServer()

    private func whileHeld(
        _ method: String, _ name: String, count: Int, file: StaticString = #filePath,
        line: UInt = #line, _ call: @escaping @MainActor () async -> Void
    ) async {
        await whileHeld(server, method, name, count: count, file: file, line: line, call)
    }

    private var folder: URL!
    private var now = Date(timeIntervalSince1970: 1_000_000)
    private let clock = TestClock()

    override func setUp() async throws {
        folder = temporaryFolder()
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(5), Fixtures.event(4)]))
        server.reply("GET", "status", 200, #"{"server":{"id":"\#(Fixtures.serverID)","name":"S"},"online":[{"uuid":"\#(Fixtures.sam.uuid)","name":"Sam"}]}"#)
        server.reply("POST", "chat", 202)
        server.reply("POST", "msg", 202)
    }

    private func model() -> TimelineModel {
        let saved = SavedServer(
            id: UUID(uuidString: Fixtures.serverID)!, name: "S", address: Fixtures.base,
            player: Fixtures.alex)
        let model = TimelineModel(
            server: saved, token: "secret", cache: folder.appending(path: "t.json"),
            makeTransport: server.transport, outbox: Outbox(now: { self.clock.now }))
        // Most tests are about the timeline, which is read while its screen is shown.
        model.screen = .feed
        return model
    }

    private func connected() async -> TimelineModel {
        let model = model()
        model.start()
        await waitFor("stream") { model.link == .online && !server.requests("GET", "stream").isEmpty }
        return model
    }

    func testFirstConnectionLoadsTheLatestPageThenStreamsAfterIt() async {
        let model = await connected()
        await waitFor("events") { model.events.map(\.seq) == [4, 5] }
        XCTAssertEqual(server.requests("GET", "stream").first?.url?.query, "after=5")
    }

    func testAKnownServerResumesWithoutLoadingAPage() async throws {
        var cache = Timeline()
        cache.merge([Fixtures.event(9)])
        try JSONEncoder().encode(cache).write(to: folder.appending(path: "t.json"))
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(12)]))
        let model = await connected()
        // The page is only asked for its newest number: the stream brings what was missed.
        XCTAssertEqual(model.events.map(\.seq), [9])
        XCTAssertEqual(server.requests("GET", "stream").first?.url?.query, "after=9")
    }

    func testABrokenCacheStartsEmpty() throws {
        try Data("{".utf8).write(to: folder.appending(path: "t.json"))
        XCTAssertTrue(model().events.isEmpty)
    }

    func testOnlinePlayersAreLoadedOnConnectAndOnJoin() async {
        let model = await connected()
        await waitFor("online") { model.online.map(\.name) == ["Sam"] }
        server.reply("GET", "status", 200, #"{"server":{"id":"\#(Fixtures.serverID)","name":"S"},"online":[]}"#)
        server.push("data: " + Fixtures.json(Fixtures.event(6, "leave")))
        await waitFor("refresh") { model.online.isEmpty }
    }

    func testAStreamedEventIsShownAndCached() async throws {
        let model = await connected()
        server.push("data: " + Fixtures.json(Fixtures.event(6)))
        await waitFor("event") { model.events.last?.seq == 6 }
        model.stop()
        let cache = try JSONDecoder().decode(
            Timeline.self, from: Data(contentsOf: folder.appending(path: "t.json")))
        XCTAssertEqual(cache.lastSeq, 6)
        XCTAssertEqual(cache.lastReadSeq, 6)
        XCTAssertFalse(try String(contentsOf: folder.appending(path: "t.json"), encoding: .utf8).contains("secret"))
    }

    func testUnauthorizedAsksToPairAgainAndKeepsTheData() async {
        let first = await connected()
        first.stop()
        server.refuseStreams(with: 401)
        first.start()
        await waitFor("401") { first.link == .needsPairing }
        XCTAssertEqual(first.events.map(\.seq), [4, 5])
        let streams = server.requests("GET", "stream").count
        first.stop()
        first.start()
        XCTAssertEqual(first.link, .needsPairing)
        XCTAssertEqual(server.requests("GET", "stream").count, streams)
    }

    func testNotAllowedIsTriedAgainInTheForeground() async {
        server.refuseStreams(with: 403)
        let model = model()
        model.start()
        await waitFor("403") { model.link == .notAllowed }
        model.stop()
        server.refuseStreams(with: 200)
        model.start()
        await waitFor("online") { model.link == .online }
    }

    func testNothingIsWrittenAfterDiscard() async {
        let model = await connected()
        let cache = folder.appending(path: "t.json")
        model.discard()
        try? FileManager.default.removeItem(at: cache)
        server.push("data: " + Fixtures.json(Fixtures.event(6)))
        try? await Task.sleep(for: .milliseconds(300))
        model.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    /// The cache is already gone when the old model of a replaced pairing is discarded.
    func testDiscardingWritesNothing() async {
        let model = await connected()
        await waitFor("events") { model.events.count == 2 }
        let cache = folder.appending(path: "t.json")
        try? FileManager.default.removeItem(at: cache)
        model.discard()
        model.screen = .other
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testOlderPagesAreShownButNotCached() async throws {
        let model = await connected()
        await waitFor("events") { model.events.count == 2 }
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(4), Fixtures.event(3)]))
        await model.loadOlder()
        XCTAssertEqual(model.events.map(\.seq), [3, 4, 5])
        XCTAssertEqual(server.requests("GET", "events").last?.url?.query, "before=4&limit=50")
        server.reply("GET", "events", 200, Fixtures.page([]))
        await model.loadOlder()
        XCTAssertTrue(model.reachedStart)
        model.stop()
        let cache = try JSONDecoder().decode(
            Timeline.self, from: Data(contentsOf: folder.appending(path: "t.json")))
        XCTAssertEqual(cache.events.map(\.seq), [4, 5])
    }

    func testOnlyTheLatestEventsAreOnScreenUntilScrolledUp() async throws {
        var cache = Timeline()
        cache.merge((1...300).map { Fixtures.event(Int64($0)) })
        try JSONEncoder().encode(cache).write(to: folder.appending(path: "t.json"))
        let model = model()
        XCTAssertEqual(model.shown.first?.seq, 101)
        XCTAssertEqual(model.shown.count, 200)
        await model.loadOlder()
        XCTAssertEqual(model.shown.first?.seq, 51)
        XCTAssertTrue(server.requests("GET", "events").isEmpty)
        model.showRecent()
        XCTAssertEqual(model.shown.first?.seq, 101)
        XCTAssertTrue(model.hasOlder)
    }

    // MARK: The "New" divider

    private var nowMs: Int64 { Int64(now.timeIntervalSince1970 * 1000) }
    private let fiveMinutes: Int64 = 300_000

    private func kinds(_ model: TimelineModel) -> [String] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return model.rows(calendar: utc).map {
            switch $0.kind {
            case .day: "day"
            case .new: "new"
            case .event(let event): "\(event.seq)"
            }
        }
    }

    private func writeCache(_ events: [ServerEvent], read: Int64) throws {
        var cache = Timeline()
        cache.merge(events)
        cache.lastReadSeq = read
        try JSONEncoder().encode(cache).write(to: folder.appending(path: "t.json"))
    }

    private func push(_ seq: Int64, time: Int64) {
        server.push("data: " + Fixtures.json(Fixtures.event(seq, time: time)))
    }

    func testAServerClockAheadStillMarksWhatWasMissed() async throws {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        older([Fixtures.event(1, time: nowMs)])
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(3, time: nowMs + fiveMinutes)]))
        let model = await connected()
        push(2, time: nowMs + fiveMinutes)
        push(3, time: nowMs + fiveMinutes)
        await waitFor("events") { model.events.count == 3 }
        await waitFor("divider") { kinds(model) == ["day", "1", "new", "2", "3"] }
        // The bound comes from the page. The second question is only whether event 1 is still there.
        XCTAssertEqual(eventQueries, ["limit=50", "before=2&limit=1"])
    }

    func testAServerClockBehindDoesNotMarkWhatArrivesWhileWatching() async throws {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(1, time: nowMs)]))
        let model = await connected()
        try await Task.sleep(for: .milliseconds(200))
        push(2, time: nowMs - fiveMinutes)
        await waitFor("events") { model.events.count == 2 }
        XCTAssertEqual(kinds(model), ["day", "1", "2"])
    }

    func testWhatHappenedBeforeALaterFirstConnectionIsNew() async throws {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        server.goOffline()
        let model = model()
        model.start()
        await waitFor("offline") { model.link == .offline }
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(3, time: nowMs)]))
        server.goOnline()
        await waitFor("online") { model.link == .online }
        push(2, time: nowMs + 1)
        push(3, time: nowMs + 2)
        await waitFor("events") { model.events.count == 3 }
        await waitFor("divider") { kinds(model) == ["day", "1", "new", "2", "3"] }
    }

    func testReconnectingDoesNotMoveWhatCountsAsNew() async throws {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(1, time: nowMs)]))
        let model = await connected()
        try await Task.sleep(for: .milliseconds(200))
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(2, time: nowMs)]))
        server.dropStreams()
        await waitFor("reconnect") { server.requests("GET", "stream").count == 2 && model.link == .online }
        try await Task.sleep(for: .milliseconds(200))
        push(2, time: nowMs - 1)
        await waitFor("events") { model.events.count == 2 }
        XCTAssertEqual(kinds(model), ["day", "1", "2"])
    }

    func testTheDividerSurvivesAFailedBoundRequest() async throws {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        server.reply("GET", "events", 500)
        let model = model()
        model.start()
        await waitFor("first try") { !server.requests("GET", "events").isEmpty }
        await waitFor("offline") { model.link == .offline }
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(3, time: nowMs)]))
        await waitFor("online") { model.link == .online && !server.requests("GET", "stream").isEmpty }
        push(2, time: nowMs)
        push(3, time: nowMs)
        await waitFor("divider") { kinds(model) == ["day", "1", "new", "2", "3"] }
    }

    func testAFailedBoundAndAReconnectDoNotMarkWhatWasSeen() async throws {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        server.reply("GET", "events", 500)
        let model = model()
        model.start()
        await waitFor("first try") { !server.requests("GET", "events").isEmpty }
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(1, time: nowMs)]))
        await waitFor("online") { model.link == .online && !server.requests("GET", "stream").isEmpty }
        push(2, time: nowMs)
        await waitFor("seen") { model.events.count == 2 }
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(2, time: nowMs)]))
        server.dropStreams()
        await waitFor("reconnect") { server.requests("GET", "stream").count == 2 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(kinds(model), ["day", "1", "2"])
    }

    func testARefusedBoundRequestStopsThere() async throws {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        server.reply("GET", "events", 401)
        let model = model()
        model.start()
        await waitFor("401") { model.link == .needsPairing }
        XCTAssertTrue(server.requests("GET", "stream").isEmpty)
    }

    func testAnUnknownNewestKindStillLeavesADivider() async throws {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        older([Fixtures.event(1, time: nowMs)])
        let known = [3, 2].map { Fixtures.json(Fixtures.event($0, time: nowMs)) }.joined(separator: ",")
        server.reply("GET", "events", 200, #"{"events":[{"seq":4,"time":0,"type":"from_a_mod"},\#(known)]}"#)
        let model = await connected()
        push(2, time: nowMs)
        push(3, time: nowMs)
        await waitFor("divider") { kinds(model) == ["day", "1", "new", "2", "3"] }
        // The bound comes from the page. The second question is only whether event 1 is still there.
        XCTAssertEqual(eventQueries, ["limit=50", "before=2&limit=1"])
    }

    func testMoreUnreadThanTheScreenHoldsKeepsTheDividerAtTheFirstOfThem() async throws {
        try writeCache((1...500).map { Fixtures.event(Int64($0), time: nowMs) }, read: 10)
        server.goOffline()
        let model = model()
        model.start()
        XCTAssertFalse(kinds(model).contains("new"))
        await model.loadOlder()
        XCTAssertFalse(kinds(model).contains("new"))
        for _ in 0..<5 { await model.loadOlder() }
        let rows = kinds(model)
        XCTAssertEqual(rows.firstIndex(of: "new"), rows.firstIndex(of: "11").map { $0 - 1 })
    }

    func testABatchLargerThanTheCacheLosesNothing() async throws {
        var cache = Timeline()
        cache.merge((1...100).map { Fixtures.event(Int64($0), time: nowMs) })
        cache.lastReadSeq = 100
        // With no `lastSeq` the model asks for a page, which the fake server fills with all the
        // rest. That is one batch for certain, where splitting a stream into batches is timing.
        cache.lastSeq = 0
        try JSONEncoder().encode(cache).write(to: folder.appending(path: "t.json"))
        let rest = (101...5100).map { Fixtures.event(Int64($0), time: nowMs) }
        server.reply("GET", "events", 200, Fixtures.page(rest))
        let model = await connected()
        XCTAssertEqual(model.events.map(\.seq), Array(1...5100))
        let rows = kinds(model)
        XCTAssertEqual(rows.firstIndex(of: "new"), rows.firstIndex(of: "101").map { $0 - 1 })
    }

    func testNoDividerWhenTheFirstUnreadIsNoLongerHeld() throws {
        try writeCache((100...110).map { Fixtures.event(Int64($0), time: nowMs) }, read: 50)
        server.goOffline()
        let model = model()
        model.start()
        XCTAssertFalse(kinds(model).contains("new"))
    }

    func testWhatWasSeenInTheForegroundIsSavedWithoutLeaving() async throws {
        let model = await connected()
        let opened = model.readUpTo
        push(6, time: 6000)
        let file = folder.appending(path: "t.json")
        await waitFor("saved") {
            let cache = try? JSONDecoder().decode(Timeline.self, from: Data(contentsOf: file))
            return cache?.lastReadSeq == 6
        }
        XCTAssertEqual(model.readUpTo, opened)
    }

    func testAPlayerOnlyEverMessagedIsStillAPlayerName() throws {
        let sent = try JSONDecoder().decode(ServerEvent.self, from: Data(
            #"{"seq":1,"time":0,"type":"msg","player":{"uuid":"\#(Fixtures.alex.uuid)","name":"Alex"},"to":{"uuid":"\#(Fixtures.sam.uuid)","name":"Creeper"},"text":"hi"}"#.utf8))
        try writeCache([sent], read: 1)
        XCTAssertEqual(model().playerNames, ["Alex", "Creeper"])
    }

    func testOnlyAnUnfilteredListLoadsByItself() async {
        let model = await connected()
        XCTAssertTrue(model.loadsByItself)
        model.filter = .chat
        XCTAssertFalse(model.loadsByItself)
    }

    func testSendingClearsOnlyTheTextThatWasSent() async {
        let model = await connected()
        model.draft = "hello"
        await model.send()
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(server.requests("POST", "chat").count, 1)

        model.draft = "first"
        server.hold()
        let sending = Task { await model.send() }
        await waitFor("sending") { model.sending }
        model.draft = "first and more"
        await whileHeld("POST", "chat", count: 2) { await model.send() }
        await sending.value
        XCTAssertEqual(model.draft, "first and more")
        XCTAssertEqual(server.requests("POST", "chat").count, 2)
    }

    // MARK: A server whose numbers went back

    private func latest(_ seqs: Int64...) {
        server.reply("GET", "events", 200, Fixtures.page(seqs.map { Fixtures.event($0) }))
    }

    private var streamQueries: [String?] { server.requests("GET", "stream").map { $0.url?.query } }

    /// Connected with events 8 and 9 cached, against a server whose newest page is `seqs`.
    private func known(_ seqs: Int64..., read: Int64 = 8) async throws -> TimelineModel {
        try writeCache([Fixtures.event(8), Fixtures.event(9)], read: read)
        server.reply("GET", "events", 200, Fixtures.page(seqs.map { Fixtures.event($0) }))
        return await connected()
    }

    /// Ends the streams and waits until the model has connected again.
    private func reconnect(_ model: TimelineModel) async {
        let before = server.requests("GET", "stream").count
        server.dropStreams()
        await waitFor("reconnect") {
            server.requests("GET", "stream").count > before && model.link == .online
        }
    }

    func testAnEmptyPageKeepsTheCache() async throws {
        let model = try await known()
        XCTAssertEqual(model.events.map(\.seq), [8, 9])
        XCTAssertEqual(streamQueries, ["after=9"])
    }

    func testAnEqualNewestSeqKeepsTheCache() async throws {
        let model = try await known(9)
        XCTAssertEqual(model.events.map(\.seq), [8, 9])
        XCTAssertEqual(streamQueries, ["after=9"])
        XCTAssertEqual(server.requests("GET", "events").count, 1)
    }

    func testASmallerNewestSeqStartsOverAsAFirstConnection() async throws {
        var cache = Timeline()
        cache.merge([Fixtures.event(8), Fixtures.event(9)])
        cache.lastReadSeq = 8
        cache.readMessages = [Fixtures.sam.uuid.uuidString.lowercased(): 9]
        try JSONEncoder().encode(cache).write(to: folder.appending(path: "t.json"))
        latest(3, 2)
        let model = await connected()
        XCTAssertEqual(model.events.map(\.seq), [2, 3])
        XCTAssertEqual(streamQueries, ["after=3"])
        XCTAssertEqual(try cached().lastSeq, 3)
        XCTAssertEqual(try cached().lastReadSeq, 3)
        XCTAssertNil(try cached().readMessages)
        XCTAssertEqual(model.feedUnread, 0)
        XCTAssertFalse(kinds(model).contains("new"))
        await arrive([Fixtures.event(4)], at: model)
        XCTAssertEqual(model.events.map(\.seq), [2, 3, 4])
    }

    func testAReconnectFindsThatTheNumbersWentBack() async {
        let model = await connected()
        latest(2, 1)
        await reconnect(model)
        XCTAssertEqual(model.events.map(\.seq), [1, 2])
        XCTAssertEqual(streamQueries.last, "after=2")
        await arrive([Fixtures.event(3)], at: model)
        XCTAssertEqual(model.events.map(\.seq), [1, 2, 3])
    }

    func testWhatWasInTheBatchBeforeStartingOverDoesNotComeBack() async throws {
        let model = await connected()
        // Long enough that only starting over, or stopping, can empty the batch.
        model.batchDelay = .seconds(3600)
        latest(2)
        server.push("data: " + Fixtures.json(Fixtures.event(9)))
        await waitFor("batch") { model.pending.map(\.seq) == [9] }
        await reconnect(model)
        model.stop()
        XCTAssertEqual(model.events.map(\.seq), [2])
        XCTAssertEqual(try cached().lastSeq, 2)
    }

    /// Asks for an older page, starts over or skips ahead while it is out, then lets it arrive.
    private func olderPageAcrossAReconnect(_ older: [Int64], then seqs: Int64...) async -> TimelineModel {
        let model = await connected()
        server.reply("GET", "events", 200, Fixtures.page(older.map { Fixtures.event($0) }))
        server.hold(matching: "before=")
        let loading = Task { await model.loadOlder() }
        await waitFor("older") { server.requests("GET", "events").last?.url?.query == "before=4&limit=50" }
        server.reply("GET", "events", 200, Fixtures.page(seqs.map { Fixtures.event($0) }))
        await reconnect(model)
        server.release()
        await loading.value
        return model
    }

    func testAnOlderPageAskedBeforeStartingOverIsDropped() async {
        let model = await olderPageAcrossAReconnect([3], then: 2, 1)
        XCTAssertEqual(model.events.map(\.seq), [1, 2])
    }

    func testAnEmptyOlderPageAskedBeforeStartingOverDoesNotEndTheHistory() async {
        let model = await olderPageAcrossAReconnect([], then: 2, 1)
        XCTAssertFalse(model.reachedStart)
    }

    func testAFailedQuestionBeforeReconnectingIsOfflineAndRetried() async {
        let model = await connected()
        server.reply("GET", "events", 500)
        server.dropStreams()
        await waitFor("offline") { model.link == .offline }
        XCTAssertEqual(server.requests("GET", "stream").count, 1)
        latest(5)
        await waitFor("online") { model.link == .online && server.requests("GET", "stream").count == 2 }
    }

    func testARefusedQuestionBeforeReconnectingStops() async {
        let model = await connected()
        server.reply("GET", "events", 401)
        server.dropStreams()
        await waitFor("401") { model.link == .needsPairing }
        XCTAssertEqual(server.requests("GET", "stream").count, 1)
    }

    func testABubbleSurvivesStartingOverAndStillGoesForItsOwnEcho() async throws {
        try writeCache([Fixtures.event(8), Fixtures.event(9)], read: 9)
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(9)]))
        server.reply("POST", "chat", 500)
        let model = await connected()
        model.draft = "hello"
        await model.send()
        model.draft = "half typed"
        // The reloaded history has the same words from an earlier day.
        server.reply("GET", "events", 200, "{\"events\":[\(Fixtures.json(echo(3, "hello")))]}")
        await reconnect(model)
        XCTAssertEqual(failedTexts(model), [.chat("hello")])
        XCTAssertEqual(model.draft, "half typed")
        await arrive([echo(4, "hello")], at: model)
        XCTAssertEqual(failedTexts(model), [])
    }

    func testAnEventNumberUsedBeforeStartingOverCanRemoveABubbleAgain() async throws {
        try writeCache([Fixtures.event(5)], read: 5)
        latest(5)
        server.reply("POST", "chat", 500)
        let model = await connected()
        model.draft = "one"
        await model.send()
        await arrive([echo(6, "one")], at: model)
        XCTAssertEqual(failedTexts(model), [])
        latest(3)
        await reconnect(model)
        model.draft = "two"
        await model.send()
        await arrive([echo(6, "two")], at: model)
        XCTAssertEqual(failedTexts(model), [])
    }

    func testASendThatFailsAfterStartingOverStillGoesForItsEcho() async throws {
        try writeCache([Fixtures.event(9)], read: 9)
        latest(9)
        server.reply("POST", "chat", 500)
        let model = await connected()
        model.draft = "late"
        server.hold("POST")
        let sending = Task { await model.send() }
        await waitFor("sending") { model.sending }
        latest(3)
        await reconnect(model)
        server.release()
        await sending.value
        XCTAssertEqual(failedTexts(model), [.chat("late")])
        await arrive([echo(4, "late")], at: model)
        XCTAssertEqual(failedTexts(model), [])
    }

    /// The first question of a connection fails after the server has already turned the device away.
    private func refusedThenUnreachable(_ status: Int, _ refusal: LinkState) async {
        let model = await connected()
        await waitFor("online players") { !model.online.isEmpty }
        server.reply("GET", "status", status)
        server.push("data: " + Fixtures.json(Fixtures.event(6, "join")))
        await waitFor("refused") { model.link == refusal }
        let asked = server.requests("GET", "events").count
        server.goOffline()
        server.dropStreams()
        // By the second retry the failure of the first has been taken in.
        await waitFor("two retries") { server.requests("GET", "events").count >= asked + 2 }
        XCTAssertEqual(model.link, refusal)
        model.stop()
    }

    func testAnUnreachableServerDoesNotHideThatPairingIsNeeded() async {
        await refusedThenUnreachable(401, .needsPairing)
    }

    func testAnUnreachableServerDoesNotHideThatTheDeviceIsNotAllowed() async {
        await refusedThenUnreachable(403, .notAllowed)
    }

    func testWhatHappensAfterAnEmptyFirstPageIsNotHistory() async throws {
        latest()
        let model = model()
        model.screen = .other
        model.start()
        await waitFor("stream") { model.link == .online && !server.requests("GET", "stream").isEmpty }
        latest(1)
        await reconnect(model)
        XCTAssertEqual(streamQueries, ["after=0", "after=0"])
        await arrive([Fixtures.event(1)], at: model)
        XCTAssertEqual(model.feedUnread, 1)
    }

    // MARK: A backup that was played past

    private func page(_ events: [ServerEvent]) {
        server.reply("GET", "events", 200, Fixtures.page(events))
    }

    private func older(_ events: [ServerEvent], status: Int = 200) {
        server.reply("GET", "events?before", status, Fixtures.page(events))
    }

    private var eventQueries: [String?] { server.requests("GET", "events").map { $0.url?.query } }

    /// Connected with events 8 and 9 cached, against a server whose newest page is `newest`.
    private func holding(_ newest: [ServerEvent]) async throws -> TimelineModel {
        try writeCache([Fixtures.event(8), Fixtures.event(9)], read: 8)
        page(newest)
        return await connected()
    }

    private func assertStartedOver(
        _ model: TimelineModel, _ seqs: [Int64], file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(model.events.map(\.seq), seqs, file: file, line: line)
        // A first connection has nothing that was missed.
        XCTAssertEqual(model.readUpTo, seqs.last, file: file, line: line)
        XCTAssertEqual(streamQueries.last, "after=\(seqs.last!)", file: file, line: line)
    }

    private func assertKept(
        _ model: TimelineModel, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(model.events.map(\.seq), [8, 9], file: file, line: line)
        XCTAssertEqual(try cached().lastReadSeq, 9, file: file, line: line)
        XCTAssertEqual(streamQueries.last, "after=9", file: file, line: line)
    }

    func testAnotherTimeUnderTheLastNumberStartsOver() async throws {
        let model = try await holding([
            Fixtures.event(10), Fixtures.event(9, time: 99_000), Fixtures.event(8),
        ])
        try assertStartedOver(model, [8, 9, 10])
        XCTAssertEqual(model.events[1].time, 99_000)
        XCTAssertEqual(eventQueries.count, 1)
    }

    func testAnotherTypeUnderTheLastNumberStartsOver() async throws {
        let model = try await holding([Fixtures.event(9, "join"), Fixtures.event(8)])
        XCTAssertEqual(model.events.map(\.type), [.chat, .join])
        XCTAssertEqual(eventQueries.count, 1)
    }

    func testAPageThatReachesPastTheLastNumberWithoutItStartsOver() async throws {
        let model = try await holding([Fixtures.event(11), Fixtures.event(8)])
        try assertStartedOver(model, [8, 11])
        XCTAssertEqual(eventQueries.count, 1)
    }

    func testTheSameEventInThePageAsksNothingMore() async throws {
        let model = try await holding([
            Fixtures.event(10), Fixtures.event(9, player: "Samuel"), Fixtures.event(8),
        ])
        // A player who changed the name since is no other event.
        XCTAssertEqual(model.events.map(\.seq), [8, 9])
        XCTAssertEqual(streamQueries, ["after=9"])
        XCTAssertEqual(eventQueries.count, 1)
    }

    /// A newer mod may send kinds of events that this version leaves out of a page.
    func testKindsThisVersionCannotReadDoNotCountAsMissing() async throws {
        try writeCache([Fixtures.event(8), Fixtures.event(9)], read: 9)
        let unknown = #"{"seq":10,"time":10000,"type":"weather"}"#
        let known = [Fixtures.event(11), Fixtures.event(9), Fixtures.event(8)].map(Fixtures.json)
        server.reply(
            "GET", "events", 200,
            #"{"events":[\#(known[0]),\#(unknown),\#(known[1]),\#(known[2])]}"#)
        let model = await connected()
        try assertKept(model)
    }

    func testAPageOfNewerEventsAsksAboutTheLastOneAndKeepsIt() async throws {
        older([Fixtures.event(9)])
        // Far apart, as when others' private messages used the numbers in between.
        let model = try await holding([Fixtures.event(900), Fixtures.event(400)])
        XCTAssertEqual(eventQueries, ["limit=50", "before=10&limit=1"])
        XCTAssertEqual(model.events.map(\.seq), [8, 9])
        XCTAssertEqual(streamQueries, ["after=9"])
    }

    func testAnotherEventBehindAPageOfNewerOnesStartsOver() async throws {
        older([Fixtures.event(9, time: 99_000)])
        let model = try await holding([Fixtures.event(12), Fixtures.event(11)])
        try assertStartedOver(model, [11, 12])
    }

    func testNothingUnderTheLastNumberAnyMoreStartsOver() async throws {
        older([Fixtures.event(7)])
        let model = try await holding([Fixtures.event(12), Fixtures.event(11)])
        try assertStartedOver(model, [11, 12])
    }

    /// Old events expire.
    func testNoAnswerAboutTheLastOneKeepsTheCache() async throws {
        older([])
        let model = try await holding([Fixtures.event(12), Fixtures.event(11)])
        XCTAssertEqual(model.events.map(\.seq), [8, 9])
        XCTAssertEqual(streamQueries, ["after=9"])
        XCTAssertEqual(eventQueries.count, 2)
    }

    func testTooFarBehindAsksNothingMore() async throws {
        older([Fixtures.event(7)])
        let model = try await holding([Fixtures.event(3000)])
        XCTAssertEqual(model.events.map(\.seq), [3000])
        XCTAssertEqual(eventQueries.count, 1)
        // Skipped ahead, not started over: what was read still counts.
        XCTAssertEqual(model.readUpTo, 8)
    }

    func testTwoThousandBehindStillAsksAboutTheLastOne() async throws {
        older([Fixtures.event(9)])
        let model = try await holding([Fixtures.event(2009)])
        XCTAssertEqual(eventQueries, ["limit=50", "before=10&limit=1"])
        XCTAssertEqual(model.events.map(\.seq), [8, 9])
    }

    func testOneMoreThanTwoThousandBehindAsksNothingMore() async throws {
        older([Fixtures.event(9)])
        let model = try await holding([Fixtures.event(2010)])
        XCTAssertEqual(eventQueries, ["limit=50"])
        XCTAssertEqual(model.events.map(\.seq), [2010])
    }

    func testAFailedQuestionAboutTheLastEventIsOfflineAndRetried() async throws {
        try writeCache([Fixtures.event(8), Fixtures.event(9)], read: 9)
        page([Fixtures.event(12), Fixtures.event(11)])
        older([], status: 500)
        let model = model()
        model.start()
        await waitFor("offline") { model.link == .offline }
        XCTAssertEqual(streamQueries, [])
        older([Fixtures.event(9)])
        await waitFor("online") { model.link == .online && !server.requests("GET", "stream").isEmpty }
        try assertKept(model)
        model.stop()
    }

    private func refusedAboutTheLastEvent(_ status: Int, _ refusal: LinkState) async throws {
        try writeCache([Fixtures.event(8), Fixtures.event(9)], read: 9)
        page([Fixtures.event(12), Fixtures.event(11)])
        older([], status: status)
        let model = model()
        model.start()
        await waitFor("refused") { model.link == refusal }
        XCTAssertEqual(streamQueries, [])
        XCTAssertEqual(model.events.map(\.seq), [8, 9])
        model.stop()
    }

    func testARefusedQuestionAboutTheLastEventAsksToPairAgain() async throws {
        try await refusedAboutTheLastEvent(401, .needsPairing)
    }

    func testAForbiddenQuestionAboutTheLastEventSaysSo() async throws {
        try await refusedAboutTheLastEvent(403, .notAllowed)
    }

    func testAReconnectFindsABackupThatWasPlayedPast() async {
        let model = await connected()
        await arrive([Fixtures.event(6)], at: model)
        older([Fixtures.event(6, time: 99_000)])
        page([Fixtures.event(8, time: 99_100), Fixtures.event(7, time: 99_050)])
        await reconnect(model)
        XCTAssertEqual(model.events.map(\.seq), [7, 8])
        XCTAssertEqual(eventQueries.suffix(2), ["limit=50", "before=7&limit=1"])
        XCTAssertEqual(streamQueries.last, "after=8")
    }

    // MARK: Too far behind

    private func farBehind(_ newest: Int64) async throws -> TimelineModel {
        var cache = Timeline()
        cache.merge([Fixtures.event(10)])
        cache.lastReadSeq = 9
        cache.readMessages = [Fixtures.kai.uuid.uuidString.lowercased(): 7]
        try JSONEncoder().encode(cache).write(to: folder.appending(path: "t.json"))
        latest(newest, newest - 1)
        let model = model()
        model.screen = .other
        model.start()
        await waitFor("stream") { model.link == .online && !server.requests("GET", "stream").isEmpty }
        return model
    }

    func testTwoThousandBehindIsReplayed() async throws {
        let model = try await farBehind(2010)
        XCTAssertEqual(model.events.map(\.seq), [10])
        XCTAssertEqual(streamQueries, ["after=10"])
    }

    func testMoreThanTwoThousandBehindStartsAtTheLatestPage() async throws {
        let model = try await farBehind(2011)
        XCTAssertEqual(model.events.map(\.seq), [2010, 2011])
        XCTAssertEqual(streamQueries, ["after=2011"])
        XCTAssertEqual(try cached().lastSeq, 2011)
        XCTAssertEqual(try cached().lastReadSeq, 9)
        XCTAssertEqual(try cached().readMessages, [Fixtures.kai.uuid.uuidString.lowercased(): 7])
        XCTAssertEqual(model.feedUnread, 2)
        XCTAssertFalse(model.reachedStart)
        latest(2009)
        await model.loadOlder()
        XCTAssertEqual(server.requests("GET", "events").last?.url?.query, "before=2010&limit=50")
    }

    func testAReconnectFarBehindDropsWhatWasHeld() async {
        let model = await connected()
        latest(3)
        await model.loadOlder()
        server.reply("GET", "events", 200, Fixtures.page([]))
        await model.loadOlder()
        XCTAssertTrue(model.reachedStart)
        latest(3000)
        await reconnect(model)
        XCTAssertEqual(model.events.map(\.seq), [3000])
        XCTAssertEqual(model.shown.map(\.seq), [3000])
        XCTAssertEqual(streamQueries.last, "after=3000")
        XCTAssertFalse(model.reachedStart)
    }

    func testScrollingUpToASkippedEchoRemovesItsBubble() async {
        server.reply("POST", "chat", 500)
        let model = await connected()
        for text in ["sent", "earlier"] {
            model.draft = text
            await model.send()
        }
        latest(3000)
        await reconnect(model)
        // Both bubbles left after event 5, so event 3 only has the same words.
        let older = [echo(6, "sent"), echo(3, "earlier")].map(Fixtures.json).joined(separator: ",")
        server.reply("GET", "events", 200, #"{"events":[\#(older)]}"#)
        await model.loadOlder()
        XCTAssertEqual(failedTexts(model), [.chat("earlier")])
    }

    /// The page is newest first, and the newer echo would otherwise take the older bubble.
    func testScrollingUpToTwoSkippedEchoesOfOneTextRemovesBothBubbles() async {
        server.reply("POST", "chat", 500)
        let model = await connected()
        model.draft = "same"
        await model.send()
        await arrive([Fixtures.event(7)], at: model)
        model.draft = "same"
        await model.send()
        latest(3000)
        await reconnect(model)
        let older = [echo(8, "same"), echo(6, "same")].map(Fixtures.json).joined(separator: ",")
        server.reply("GET", "events", 200, #"{"events":[\#(older)]}"#)
        await model.loadOlder()
        XCTAssertEqual(failedTexts(model), [])
    }

    func testAnOlderPageAskedBeforeSkippingAheadIsDropped() async {
        let model = await olderPageAcrossAReconnect([3], then: 3000)
        XCTAssertEqual(model.events.map(\.seq), [3000])
    }

    // MARK: Back online

    private final class Count { var value = 0 }

    private func counted(_ model: TimelineModel) -> Count {
        let count = Count()
        model.onReconnect = { count.value += 1 }
        return count
    }

    func testTheFirstConnectionAndAReconnectThatNeverWentOfflineAreNoComeback() async {
        let model = model()
        let comebacks = counted(model)
        model.start()
        await waitFor("stream") { model.link == .online && !server.requests("GET", "stream").isEmpty }
        await reconnect(model)
        XCTAssertEqual(comebacks.value, 0)
        model.stop()
    }

    func testReachingTheServerAfterLosingItIsAComeback() async {
        let model = await connected()
        let comebacks = counted(model)
        server.goOffline()
        server.dropStreams()
        await waitFor("offline") { model.link == .offline }
        server.goOnline()
        await waitFor("online") { model.link == .online }
        XCTAssertEqual(comebacks.value, 1)
        model.stop()
    }

    func testAnAppOpenedOfflineCountsTheServerAsBackEvenAfterLeaving() async {
        server.goOffline()
        let model = model()
        let comebacks = counted(model)
        model.start()
        await waitFor("offline") { model.link == .offline }
        model.stop()
        server.goOnline()
        model.start()
        await waitFor("online") { model.link == .online }
        XCTAssertEqual(comebacks.value, 1)
        model.stop()
    }

    // MARK: Skins

    private static let alexCode = String(repeating: "a", count: 64)
    private static let samCode = String(repeating: "b", count: 56)

    private func skinList(_ codes: [Player: String], tag: String = "v1") {
        let entries = codes.map { #""\#($0.key.uuid)":"\#($0.value)""# }.joined(separator: ",")
        server.reply("GET", "skins", 200, #"{"skins":{\#(entries)}}"#, etag: tag)
    }

    private var skinRequests: [URLRequest] { server.requests("GET", "skins") }

    private func connectedWithSkins() async -> (TimelineModel, Pauses) {
        skinList([Fixtures.alex: Self.alexCode])
        let pauses = Pauses()
        let model = model()
        model.pause = pauses.pause
        model.start()
        await waitFor("skins") { model.skins == [Fixtures.alex.uuid: Self.alexCode] }
        return (model, pauses)
    }

    private func arrivals(_ seq: Int64, _ type: String = "join") {
        server.push("data: " + Fixtures.json(Fixtures.event(seq, type)))
    }

    func testTheSkinsAreAskedForOnConnectAndKeptWithTheCache() async throws {
        let (first, _) = await connectedWithSkins()
        XCTAssertNil(skinRequests.first?.value(forHTTPHeaderField: "If-None-Match"))
        first.stop()
        server.reply("GET", "skins", 304)
        let second = model()
        // Known before the server is asked, so that faces show without it.
        XCTAssertEqual(second.skins, [Fixtures.alex.uuid: Self.alexCode])
        second.start()
        await waitFor("asked again") { skinRequests.count == 2 }
        XCTAssertEqual(skinRequests.last?.value(forHTTPHeaderField: "If-None-Match"), "v1")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(second.skins, [Fixtures.alex.uuid: Self.alexCode])
    }

    func testEveryConnectionAsksForTheSkinsAtOnce() async {
        let (model, pauses) = await connectedWithSkins()
        skinList([Fixtures.alex: Self.samCode], tag: "v2")
        await reconnect(model)
        await waitFor("new list") { model.skins == [Fixtures.alex.uuid: Self.samCode] }
        XCTAssertEqual(pauses.durations, [])
    }

    func testPlayersComingInWithin30SecondsAreAskedAboutOnceAfterTheWait() async {
        let (model, pauses) = await connectedWithSkins()
        clock.advance(10)
        skinList([Fixtures.alex: Self.alexCode, Fixtures.sam: Self.samCode], tag: "v2")
        arrivals(6)
        arrivals(7)
        await waitFor("events") { model.events.last?.seq == 7 }
        XCTAssertEqual(skinRequests.count, 1)
        XCTAssertEqual(pauses.durations, [.seconds(20)])
        clock.advance(20)
        pauses.end()
        await waitFor("asked") { model.skins[Fixtures.sam.uuid] == Self.samCode }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(skinRequests.count, 2)
    }

    func testAPlayerComingInLaterIsAskedAboutAtOnce() async {
        let (_, pauses) = await connectedWithSkins()
        clock.advance(31)
        arrivals(6)
        await waitFor("asked") { skinRequests.count == 2 }
        XCTAssertEqual(pauses.durations, [])
    }

    func testAPlayerComingInWhileTheQuestionIsOnItsWayIsAskedAboutAfterIt() async {
        let (model, pauses) = await connectedWithSkins()
        clock.advance(31)
        server.hold(matching: "/skins")
        arrivals(6)
        await waitFor("asking") { skinRequests.count == 2 }
        arrivals(7)
        await waitFor("events") { model.events.last?.seq == 7 }
        pauses.end()
        server.release()
        await waitFor("asked once more") { skinRequests.count == 3 }
        XCTAssertEqual(pauses.durations, [.seconds(30)])
    }

    func testLeavingAsksNothingAboutSkins() async {
        let (model, _) = await connectedWithSkins()
        clock.advance(31)
        arrivals(6, "leave")
        await waitFor("events") { model.events.last?.seq == 6 }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(skinRequests.count, 1)
    }

    /// An older mod has no such path.
    func testAServerWithoutSkinsShowsNoErrorAndNoFaces() async {
        let (first, _) = await connectedWithSkins()
        first.stop()
        server.reply("GET", "skins", 404, #"{"error":"not_found"}"#)
        let model = await connected()
        await waitFor("forgotten") { model.skins.isEmpty }
        await waitFor("online") { model.online.map(\.name) == ["Sam"] }
        XCTAssertEqual(model.link, .online)
        XCTAssertEqual(model.events.map(\.seq), [4, 5])
    }

    func testAFailedQuestionAboutSkinsChangesNothingElse() async {
        let (first, _) = await connectedWithSkins()
        first.stop()
        server.reply("GET", "skins", 500)
        let model = await connected()
        await waitFor("asked") { skinRequests.count == 2 }
        await waitFor("online") { model.online.map(\.name) == ["Sam"] }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.skins, [Fixtures.alex.uuid: Self.alexCode])
        XCTAssertEqual(model.link, .online)
    }

    func testARefusedQuestionAboutSkinsAsksToPairAgain() async {
        server.reply("GET", "skins", 401)
        server.reply("GET", "status", 500)
        let model = model()
        model.start()
        await waitFor("refused") { model.link == .needsPairing }
    }

    func testTheSkinsOutliveARestartOfTheServersNumbers() async throws {
        let (model, _) = await connectedWithSkins()
        server.reply("GET", "skins", 304)
        latest(3000)
        await reconnect(model)
        XCTAssertEqual(try cached().skins, [Fixtures.alex.uuid: Self.alexCode])
        latest(3)
        await reconnect(model)
        XCTAssertEqual(try cached().skins, [Fixtures.alex.uuid: Self.alexCode])
        XCTAssertEqual(try cached().skinsTag, "v1")
    }

    // MARK: Unread

    private func cached() throws -> Timeline {
        try JSONDecoder().decode(
            Timeline.self, from: Data(contentsOf: folder.appending(path: "t.json")))
    }

    /// Connected with the home screen shown and event 1 read.
    private func atHome() async throws -> TimelineModel {
        try writeCache([Fixtures.event(1, time: nowMs)], read: 1)
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(1, time: nowMs)]))
        let model = model()
        model.screen = .other
        model.start()
        await waitFor("online") { model.link == .online && !server.requests("GET", "stream").isEmpty }
        return model
    }

    private func arrive(_ events: [ServerEvent], at model: TimelineModel) async {
        for event in events { server.push("data: " + Fixtures.json(event)) }
        await waitFor("events") { model.events.last?.seq == events.last?.seq }
    }

    /// Until the event is in the batch. On a slow machine it may already be past it.
    private func reachTheBatch(_ event: ServerEvent, of model: TimelineModel) async {
        server.push("data: " + Fixtures.json(event))
        await waitFor("batch") {
            model.pending.last?.seq == event.seq || model.events.last?.seq == event.seq
        }
    }

    func testWhatArrivesOnTheHomeScreenIsNewOnTheFeed() async throws {
        let model = try await atHome()
        await arrive([Fixtures.event(2, time: nowMs), Fixtures.event(3, time: nowMs)], at: model)
        XCTAssertEqual(model.feedUnread, 2)
        XCTAssertEqual(try cached().lastReadSeq, 1)
        model.screen = .feed
        XCTAssertEqual(kinds(model), ["day", "1", "new", "2", "3"])
        XCTAssertEqual(model.feedUnread, 0)
        XCTAssertEqual(try cached().lastReadSeq, 3)
    }

    func testWhatArrivesWhileTheFeedIsOpenIsNotNew() async throws {
        let model = try await atHome()
        model.screen = .feed
        await arrive([Fixtures.event(2, time: nowMs)], at: model)
        XCTAssertEqual(model.feedUnread, 0)
        XCTAssertEqual(kinds(model), ["day", "1", "2"])
        model.screen = .other
        await arrive([Fixtures.event(3, time: nowMs)], at: model)
        XCTAssertEqual(model.feedUnread, 1)
        model.screen = .feed
        XCTAssertEqual(kinds(model), ["day", "1", "2", "new", "3"])
    }

    /// Still in the batch of 100 milliseconds when the screen changes.
    func testWhatWasSeenJustBeforeLeavingTheFeedIsRead() async throws {
        let model = try await atHome()
        model.screen = .feed
        await reachTheBatch(Fixtures.event(2, time: nowMs), of: model)
        model.screen = .other
        await waitFor("event") { model.events.last?.seq == 2 }
        XCTAssertEqual(model.feedUnread, 0)
    }

    private func leaveAndReturn(_ model: TimelineModel, missing event: ServerEvent) async {
        model.stop()
        server.reply("GET", "events", 200, Fixtures.page([event]))
        model.start()
        await waitFor("online") { model.link == .online && server.requests("GET", "stream").count == 2 }
        await arrive([event], at: model)
    }

    func testWhatWasMissedInTheBackgroundIsNewOnAnOpenFeed() async throws {
        let model = try await atHome()
        model.screen = .feed
        await leaveAndReturn(model, missing: Fixtures.event(2, time: nowMs))
        XCTAssertEqual(kinds(model), ["day", "1", "new", "2"])
        XCTAssertEqual(model.feedUnread, 0)
    }

    func testWhatWasMissedInTheBackgroundIsNewWhenTheFeedOpensLater() async throws {
        let model = try await atHome()
        await leaveAndReturn(model, missing: Fixtures.event(2, time: nowMs))
        XCTAssertEqual(model.feedUnread, 1)
        model.screen = .feed
        XCTAssertEqual(kinds(model), ["day", "1", "new", "2"])
    }

    func testNothingIsReadWhileTheAppIsNotInFront() throws {
        try writeCache([Fixtures.event(1), Fixtures.event(2)], read: 1)
        let model = model()
        XCTAssertEqual(model.screen, .feed)
        XCTAssertEqual(model.feedUnread, 1)
    }

    func testTheFirstPageAfterPairingIsRead() async {
        let model = model()
        model.screen = .other
        model.start()
        await waitFor("events") { model.events.count == 2 }
        XCTAssertEqual(model.feedUnread, 0)
    }

    func testOwnEventsAreNeverUnread() async throws {
        let model = try await atHome()
        let own = try JSONDecoder().decode(ServerEvent.self, from: Data(
            #"{"seq":2,"time":0,"type":"chat","player":{"uuid":"\#(Fixtures.alex.uuid)","name":"Alex"},"text":"me"}"#.utf8))
        await arrive([own, Fixtures.msg(3, from: Fixtures.alex, to: Fixtures.sam)], at: model)
        XCTAssertEqual(model.feedUnread, 0)
        XCTAssertEqual(model.unread(from: Fixtures.sam.uuid), 0)
    }

    func testPrivateMessagesAreReadByOpeningTheirChat() async throws {
        let model = try await atHome()
        let (alex, sam, kai) = (Fixtures.alex, Fixtures.sam, Fixtures.kai)
        await arrive(
            [Fixtures.msg(2, from: sam, to: alex), Fixtures.msg(3, from: kai, to: alex),
             Fixtures.msg(4, from: sam, to: alex)], at: model)
        XCTAssertEqual(model.unread(from: sam.uuid), 2)
        XCTAssertEqual(model.unread(from: kai.uuid), 1)
        XCTAssertEqual(model.feedUnread, 3)

        model.screen = .chat(sam.uuid)
        XCTAssertEqual(model.unread(from: sam.uuid), 0)
        XCTAssertEqual(model.unread(from: kai.uuid), 1)
        XCTAssertEqual(model.feedUnread, 1)
        await arrive([Fixtures.msg(5, from: sam, to: alex)], at: model)
        XCTAssertEqual(model.unread(from: sam.uuid), 0)
        XCTAssertEqual(try cached().readMessages, [sam.uuid.uuidString.lowercased(): 5])

        model.screen = .feed
        XCTAssertEqual(model.unread(from: kai.uuid), 0)
    }

    func testAChatIsNotReadInTheBackground() async throws {
        let model = try await atHome()
        await arrive([Fixtures.msg(2, from: Fixtures.sam, to: Fixtures.alex)], at: model)
        model.stop()
        model.screen = .chat(Fixtures.sam.uuid)
        XCTAssertEqual(model.unread(from: Fixtures.sam.uuid), 1)
        XCTAssertNil(try cached().readMessages)
    }

    func testOpeningTheFeedWhileCatchingUpReadsWhatWasMissed() async throws {
        let model = try await atHome()
        model.stop()
        let missed = [Fixtures.event(2, time: nowMs), Fixtures.event(3, time: nowMs)]
        server.reply("GET", "events", 200, Fixtures.page(missed))
        model.start()
        await waitFor("stream") { server.requests("GET", "stream").count == 2 }
        // Opened before the stream has brought any of it.
        model.screen = .feed
        await arrive(missed, at: model)
        XCTAssertEqual(kinds(model), ["day", "1", "new", "2", "3"])
    }

    func testWhatIsStillInTheBatchWhenTheAppLeavesIsRead() async throws {
        let model = try await atHome()
        model.screen = .feed
        await reachTheBatch(Fixtures.event(2, time: nowMs), of: model)
        model.stop()
        XCTAssertEqual(try cached().lastSeq, 2)
        XCTAssertEqual(try cached().lastReadSeq, 2)
    }

    func testAChatOpenOnReturnIsRead() async throws {
        let model = try await atHome()
        model.screen = .chat(Fixtures.sam.uuid)
        await leaveAndReturn(model, missing: Fixtures.msg(2, from: Fixtures.sam, to: Fixtures.alex))
        XCTAssertEqual(model.unread(from: Fixtures.sam.uuid), 0)
    }

    // MARK: Conversations

    private func seqs(_ items: [ThreadItem]) -> [Int64] {
        items.compactMap { if case .event(let event) = $0 { event.seq } else { nil } }
    }

    func testAPrivateMessageOnlyShowsInItsOwnConversation() throws {
        let (alex, sam, kai) = (Fixtures.alex, Fixtures.sam, Fixtures.kai)
        try writeCache(
            [Fixtures.msg(1, from: sam, to: alex), Fixtures.msg(2, from: alex, to: kai),
             // The server never sends this one here. It must not show even so.
             Fixtures.msg(3, from: kai, to: sam), Fixtures.event(4)], read: 0)
        let model = model()
        XCTAssertEqual(seqs(model.thread(with: sam.uuid)), [1])
        XCTAssertEqual(seqs(model.thread(with: kai.uuid)), [2])
        XCTAssertEqual(seqs(model.thread(with: alex.uuid)), [])
    }

    func testARenamedPlayerKeepsOneConversation() throws {
        let renamed = Fixtures.player(Fixtures.sam.uuid.uuidString, "Sammy")
        try writeCache(
            [Fixtures.msg(1, from: Fixtures.sam, to: Fixtures.alex),
             Fixtures.msg(2, from: renamed, to: Fixtures.alex)], read: 0)
        let model = model()
        XCTAssertEqual(seqs(model.thread(with: renamed.uuid)), [1, 2])
        XCTAssertEqual(model.contacts.map(\.player.name), ["Sammy"])
    }

    func testContactsAreThoseOnlineAndThoseWrittenWithTheLatestFirst() async throws {
        let (alex, sam, kai) = (Fixtures.alex, Fixtures.sam, Fixtures.kai)
        let mia = Fixtures.player("5b1d9e70-2c4a-4f36-9a58-0d7c6b5a4e3f", "Mia")
        try writeCache([Fixtures.msg(1, from: mia, to: alex), Fixtures.msg(2, from: alex, to: kai)], read: 0)
        server.reply("GET", "status", 200, Fixtures.status([alex, sam, kai]))
        let model = await connected()
        await waitFor("online") { model.online.count == 3 }
        XCTAssertEqual(model.contacts.map(\.player.name), ["Kai", "Mia", "Sam"])
        XCTAssertEqual(model.contacts.map(\.online), [true, false, true])
        XCTAssertNil(model.contacts[2].last)
    }

    func testTheLastActivityIsNeverChatOrAPrivateMessage() throws {
        try writeCache(
            [Fixtures.event(1, "join"), Fixtures.event(2), Fixtures.msg(3, from: Fixtures.sam, to: Fixtures.alex)],
            read: 0)
        XCTAssertEqual(model().lastActivity?.seq, 1)
    }

    // MARK: Who is online

    func testTheLastKnownPlayersStayWhileOfflineAndAfterARestart() async {
        let model = await connected()
        await waitFor("online") { model.online.map(\.name) == ["Sam"] }
        server.goOffline()
        server.dropStreams()
        await waitFor("offline") { model.link == .offline }
        XCTAssertEqual(model.online.map(\.name), ["Sam"])
        model.stop()
        XCTAssertEqual(self.model().online.map(\.name), ["Sam"])
    }

    // MARK: Failed messages

    private func failedTexts(_ model: TimelineModel) -> [OutgoingMessage] {
        model.outbox.failed.map(\.message)
    }

    func testAFailedMessageLeavesTheFieldAndCanBeSentAgain() async {
        server.reply("POST", "chat", 500)
        let model = await connected()
        model.filter = .death
        model.draft = "hello"
        await model.send()
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.filter, .all)
        XCTAssertEqual(failedTexts(model), [.chat("hello")])

        server.reply("POST", "chat", 202)
        let id = model.outbox.failed[0].id
        server.hold()
        let first = Task { await model.retry(id) }
        await waitFor("sending") { model.sending }
        await whileHeld("POST", "chat", count: 2) { await model.retry(id) }
        await first.value
        XCTAssertEqual(server.requests("POST", "chat").count, 2)
        XCTAssertTrue(model.outbox.failed.isEmpty)
        // It comes back on the stream, so the app adds no copy.
        XCTAssertEqual(model.events.map(\.seq), [4, 5])
    }

    func testAMessageThatFailsAgainStaysOnce() async {
        server.reply("POST", "chat", 500)
        let model = await connected()
        model.draft = "hello"
        await model.send()
        await model.retry(model.outbox.failed[0].id)
        XCTAssertEqual(failedTexts(model), [.chat("hello")])
    }

    func testTextTypedWhileASendFailsStays() async {
        server.reply("POST", "chat", 500)
        let model = await connected()
        model.draft = "first"
        server.hold()
        let sending = Task { await model.send() }
        await waitFor("sending") { model.sending }
        model.draft = "second"
        server.release()
        await sending.value
        XCTAssertEqual(model.draft, "second")
        XCTAssertEqual(failedTexts(model), [.chat("first")])
    }

    func testAFailedPrivateMessageShowsAtTheEndOfItsConversation() async throws {
        try writeCache([Fixtures.msg(1, from: Fixtures.sam, to: Fixtures.alex)], read: 1)
        server.reply("POST", "msg", 500)
        let model = await connected()
        // Typed on the feed with a name, and matched to the player whatever the case.
        model.draft = "/msg sam hi"
        await model.send()
        XCTAssertEqual(model.outbox.failed.map(\.peer), [Fixtures.sam.uuid])
        let thread = model.thread(with: Fixtures.sam.uuid)
        XCTAssertEqual(thread.count, 2)
        guard case .failed = thread.last else { return XCTFail("the failed one is last") }
        XCTAssertEqual(model.thread(with: Fixtures.kai.uuid).count, 0)
    }

    func testAnUnknownPlayerCanOnlyBeCorrectedUnlessTheyWroteBefore() async throws {
        try writeCache([Fixtures.msg(1, from: Fixtures.sam, to: Fixtures.alex)], read: 1)
        server.reply("POST", "msg", 404, #"{"error":"unknown_player"}"#)
        let model = await connected()
        await model.send(.msg(to: "Sam", text: "hi"), from: .chat(Fixtures.sam.uuid))
        await model.send(.msg(to: "Nobody", text: "yo"), from: .newMessage)
        let failed = model.outbox.failed
        XCTAssertEqual(failed.map(\.failure), [.unknownPlayer, .unknownPlayer])
        XCTAssertEqual(failed.map(\.origin), [.chat(Fixtures.sam.uuid), .newMessage])
        XCTAssertEqual(failed.map(\.peer), [Fixtures.sam.uuid, nil])
        XCTAssertTrue(model.retries(failed[0], in: .chat(Fixtures.sam.uuid)))
        XCTAssertFalse(model.retries(failed[0], in: .feed))
        XCTAssertFalse(model.retries(failed[1], in: .newMessage))

        XCTAssertEqual(model.edit(failed[1].id, in: .newMessage), .newMessage)
        XCTAssertEqual(model.outbox.newRecipient, "Nobody")
        XCTAssertEqual(model.outbox.draft(for: .newMessage), "yo")
        XCTAssertEqual(model.edit(failed[0].id, in: .feed), .feed)
        XCTAssertEqual(model.draft, "/msg Sam hi")
        XCTAssertTrue(model.outbox.failed.isEmpty)
    }

    func testARejectedMessageOfAConversationGoesBackToItsField() async throws {
        try writeCache([Fixtures.msg(1, from: Fixtures.sam, to: Fixtures.alex)], read: 1)
        server.reply("POST", "msg", 400, #"{"error":"bad_request"}"#)
        let model = await connected()
        let chat = DraftKey.chat(Fixtures.sam.uuid)
        await model.send(.msg(to: "Sam", text: "hi"), from: chat)
        XCTAssertEqual(model.outbox.failed.map(\.failure), [.rejected])

        XCTAssertEqual(model.edit(model.outbox.failed[0].id, in: chat), chat)
        XCTAssertEqual(model.outbox.draft(for: chat), "hi")
        XCTAssertEqual(model.outbox.newRecipient, "")
        XCTAssertTrue(model.outbox.failed.isEmpty)
    }

    func testSomeoneWhoOnlyHasAFailedMessageIsAContact() async throws {
        try writeCache([Fixtures.event(1)], read: 1)
        server.reply("GET", "status", 200, Fixtures.status([]))
        server.reply("POST", "msg", 500)
        let model = await connected()
        await model.send(.msg(to: "Sam", text: "hi"), from: .newMessage)
        XCTAssertEqual(model.contacts.map(\.player.uuid), [Fixtures.sam.uuid])
    }

    func testAMessageToYourOwnNameOpensNoConversation() async {
        server.reply("POST", "msg", 400, #"{"error":"bad_request"}"#)
        server.reply("GET", "status", 200, Fixtures.status([Fixtures.alex]))
        let model = await connected()
        await waitFor("online") { !model.online.isEmpty }
        await model.send(.msg(to: "Alex", text: "me"), from: .feed)
        XCTAssertEqual(model.outbox.failed.map(\.peer), [nil])
        XCTAssertTrue(model.contacts.isEmpty)
    }

    func testAMessageBeingSentAgainCannotBeEdited() async {
        server.reply("POST", "chat", 500)
        let model = await connected()
        await model.send(.chat("hello"), from: .feed)
        let id = model.outbox.failed[0].id
        server.reply("POST", "chat", 202)
        server.hold("POST")
        let retrying = Task { await model.retry(id) }
        await waitFor("sending") { model.sending }
        XCTAssertNil(model.edit(id, in: .feed))
        XCTAssertEqual(model.draft, "")
        server.release()
        await retrying.value
        XCTAssertTrue(model.outbox.failed.isEmpty)
    }

    func testARetryToldToWaitWithoutSecondsSaysSo() async {
        server.reply("POST", "msg", 500)
        let model = await connected()
        await model.send(.msg(to: "Sam", text: "hi"), from: .chat(Fixtures.sam.uuid))
        server.reply("POST", "msg", 429)
        await model.retry(model.outbox.failed[0].id)
        XCTAssertEqual(model.outbox.rejection(for: .feed), .rateLimited)
        XCTAssertEqual(model.outbox.rejection(for: .chat(Fixtures.sam.uuid)), .rateLimited)
        server.reply("POST", "msg", 202)
        await model.retry(model.outbox.failed[0].id)
        XCTAssertNil(model.outbox.rejection(for: .feed))
        XCTAssertNil(model.outbox.rejection(for: .chat(Fixtures.sam.uuid)))
    }

    // MARK: What cannot be sent again

    func testAMessageTheServerRejectsCanOnlyBeCorrected() async {
        server.reply("POST", "chat", 400, #"{"error":"bad_request"}"#)
        let model = await connected()
        await model.send(.chat("hello"), from: .feed)
        XCTAssertEqual(model.outbox.failed.map { model.retries($0, in: .feed) }, [false])
    }

    func testARetryThatIsRejectedCanOnlyBeCorrected() async {
        server.reply("POST", "chat", 500)
        let model = await connected()
        await model.send(.chat("hello"), from: .feed)
        server.reply("POST", "chat", 400, #"{"error":"bad_request"}"#)
        await model.retry(model.outbox.failed[0].id)
        XCTAssertEqual(model.outbox.failed.map { model.retries($0, in: .feed) }, [false])
    }

    func testAnEmptyMessageCannotBeSent() async {
        let model = await connected()
        for message: OutgoingMessage in [
            .chat(" \n"), .msg(to: "Sam", text: "  "), .msg(to: "", text: "x"), .msg(to: " ", text: "x"),
        ] {
            XCTAssertFalse(model.canSend(message), "\(message)")
            await model.send(message, from: .newMessage)
        }
        XCTAssertTrue(server.requests("POST", "chat").isEmpty)
        XCTAssertTrue(server.requests("POST", "msg").isEmpty)
    }

    func testARetryToldToWaitMarksWhereItCameFrom() async {
        server.reply("POST", "msg", 500)
        let model = await connected()
        await model.send(.msg(to: "Nobody", text: "hi"), from: .newMessage)
        server.reply("POST", "msg", 429)
        await model.retry(model.outbox.failed[0].id)
        XCTAssertEqual(model.outbox.rejection(for: .newMessage), .rateLimited)
    }

    // MARK: The answer that got lost

    /// This player's message coming back from the server.
    private func echo(
        _ seq: Int64, _ text: String, to: Player? = nil, from: Player = Fixtures.alex,
        source: String = "app"
    ) -> ServerEvent {
        var fields: [String: Any] = [
            "seq": seq, "time": nowMs, "type": to == nil ? "chat" : "msg", "text": text,
            "source": source,
            "player": ["uuid": from.uuid.uuidString, "name": from.name],
        ]
        if let to { fields["to"] = ["uuid": to.uuid.uuidString, "name": to.name] }
        return try! JSONDecoder().decode(
            ServerEvent.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func failing(_ messages: OutgoingMessage...) async throws -> TimelineModel {
        server.reply("POST", "chat", 500)
        server.reply("POST", "msg", 500)
        let model = try await atHome()
        for message in messages { await model.send(message, from: .feed) }
        XCTAssertEqual(model.outbox.failed.count, messages.count)
        return model
    }

    func testAnEchoRemovesOneBubble() async throws {
        let model = try await failing(.chat("hi"), .chat("hi"))
        await arrive([echo(2, "hi")], at: model)
        XCTAssertEqual(model.outbox.failed.count, 1)
        // The same event again, as after a reconnect.
        await arrive([echo(2, "hi")], at: model)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.outbox.failed.count, 1)
    }

    /// The server takes out line breaks, control characters and the section sign.
    func testAnEchoIsComparedAsTheServerCleanedIt() async throws {
        let model = try await failing(.chat("a§b\nc\u{7}d\u{2028}e\u{85}f"))
        await arrive([echo(2, "abcdef")], at: model)
        XCTAssertTrue(model.outbox.failed.isEmpty)
    }

    func testOnlyTheMatchingEchoRemovesABubble() async throws {
        let (sam, kai) = (Fixtures.sam, Fixtures.kai)
        let model = try await failing(.msg(to: "Sam", text: "hi"))
        await arrive(
            [echo(2, "hi"), echo(3, "hi", to: kai), echo(4, "ho", to: sam),
             echo(5, "hi", to: sam, source: "game"), echo(6, "hi", to: Fixtures.alex, from: sam)],
            at: model)
        XCTAssertEqual(model.outbox.failed.count, 1)
        await arrive([echo(7, "hi", to: sam)], at: model)
        XCTAssertTrue(model.outbox.failed.isEmpty)
    }

    func testAnEarlierEventWithTheSameTextKeepsTheBubble() async throws {
        try writeCache([echo(1, "hi")], read: 1)
        server.reply("POST", "chat", 500)
        let model = await connected()
        await model.send(.chat("hi"), from: .feed)
        await arrive([echo(2, "other")], at: model)
        XCTAssertEqual(model.outbox.failed.count, 1)
    }

    func testARejectedMessageIsNotRemovedByAnEcho() async throws {
        server.reply("POST", "chat", 400, #"{"error":"bad_request"}"#)
        let model = try await atHome()
        await model.send(.chat("hi"), from: .feed)
        await arrive([echo(2, "hi")], at: model)
        XCTAssertEqual(model.outbox.failed.count, 1)
    }

    func testAnEchoThatArrivesBeforeTheFailureLeavesNoBubble() async throws {
        server.reply("POST", "chat", 500)
        let model = try await atHome()
        model.draft = "hi"
        server.hold("POST")
        let sending = Task { await model.send() }
        await waitFor("request") { !server.requests("POST", "chat").isEmpty }
        await arrive([echo(2, "hi")], at: model)
        server.release()
        await sending.value
        XCTAssertTrue(model.outbox.failed.isEmpty)
        XCTAssertEqual(model.draft, "")
    }

    func testAnEchoWhileSendingAgainRemovesTheBubble() async throws {
        let model = try await failing(.chat("hi"))
        server.hold("POST")
        let retrying = Task { await model.retry(model.outbox.failed[0].id) }
        await waitFor("request") { server.requests("POST", "chat").count == 2 }
        await arrive([echo(2, "hi")], at: model)
        XCTAssertTrue(model.outbox.failed.isEmpty)
        server.release()
        await retrying.value
        XCTAssertTrue(model.outbox.failed.isEmpty)
    }

    func testAnEventThatRemovedABubbleDoesNotRemoveTheNextOne() async throws {
        let model = try await failing(.chat("hi"))
        server.hold("POST")
        let sending = Task { await model.send(.chat("hi"), from: .feed) }
        await waitFor("request") { server.requests("POST", "chat").count == 2 }
        await arrive([echo(2, "hi")], at: model)
        server.release()
        await sending.value
        XCTAssertEqual(model.outbox.failed.count, 1)
    }

    func testAClockSetBackDoesNotLockForMoreThanAMinute() async {
        server.reply("POST", "chat", 429, retryAfter: 8)
        let model = await connected()
        await model.send(.chat("hi"), from: .feed)
        clock.advance(-3600)
        XCTAssertEqual(model.outbox.secondsLeft, 60)
    }

    func testEachConversationKeepsItsDraft() async {
        let model = await connected()
        model.draft = "for the feed"
        model.outbox.setDraft("for Sam", for: .chat(Fixtures.sam.uuid))
        model.outbox.setDraft("for someone new", for: .newMessage)
        await model.send(.msg(to: "Sam", text: "for Sam"), from: .chat(Fixtures.sam.uuid))
        XCTAssertEqual(model.outbox.draft(for: .chat(Fixtures.sam.uuid)), "")
        XCTAssertEqual(model.outbox.draft(for: .chat(Fixtures.kai.uuid)), "")
        XCTAssertEqual(model.outbox.draft(for: .newMessage), "for someone new")
        XCTAssertEqual(model.draft, "for the feed")
    }

    func testOneMessageIsSentAtATime() async {
        let model = await connected()
        server.hold()
        let first = Task { await model.send(.chat("a"), from: .feed) }
        await waitFor("sending") { model.sending }
        await whileHeld("POST", "msg", count: 0) {
            await model.send(.msg(to: "Sam", text: "b"), from: .chat(Fixtures.sam.uuid))
        }
        await first.value
    }

    // MARK: Waiting

    func testAWaitKeepsTheTextAndLocksSendingUntilItIsOver() async {
        server.reply("POST", "chat", 429, retryAfter: 8)
        let model = await connected()
        model.filter = .chat
        model.draft = "hello"
        await model.send()
        XCTAssertEqual(model.draft, "hello")
        XCTAssertEqual(model.filter, .chat)
        XCTAssertTrue(model.outbox.failed.isEmpty)
        XCTAssertNil(model.outbox.rejection(for: .feed))
        XCTAssertEqual(model.outbox.secondsLeft, 8)
        XCTAssertFalse(model.canSend)
        clock.advance(7.5)
        XCTAssertEqual(model.outbox.secondsLeft, 1)
        await model.send()
        XCTAssertEqual(server.requests("POST", "chat").count, 1)
        clock.advance(0.5)
        XCTAssertEqual(model.outbox.secondsLeft, 0)
        XCTAssertTrue(model.canSend)
    }

    func testAWaitWithoutSecondsDoesNotLock() async {
        server.reply("POST", "chat", 429)
        let model = await connected()
        model.draft = "hello"
        await model.send()
        XCTAssertEqual(model.outbox.rejection(for: .feed), .rateLimited)
        XCTAssertNil(model.outbox.rejection(for: .newMessage))
        XCTAssertEqual(model.outbox.secondsLeft, 0)
        XCTAssertTrue(model.canSend)
        model.draft = "hello!"
        XCTAssertNil(model.outbox.rejection(for: .feed))
    }

    func testARetryWaitsToo() async {
        server.reply("POST", "chat", 500)
        let model = await connected()
        model.draft = "hello"
        await model.send()
        server.reply("POST", "chat", 429, retryAfter: 3)
        let id = model.outbox.failed[0].id
        await model.retry(id)
        await model.retry(id)
        XCTAssertEqual(server.requests("POST", "chat").count, 2)
        XCTAssertEqual(failedTexts(model), [.chat("hello")])
        XCTAssertEqual(model.outbox.secondsLeft, 3)
    }

    func testNothingIsSentWhileOfflineOrTooLong() async {
        let model = model()
        model.draft = "hi"
        XCTAssertFalse(model.canSend)
        model.start()
        await waitFor("online") { model.link == .online }
        XCTAssertTrue(model.canSend)
        model.draft = String(repeating: "a", count: 257)
        XCTAssertEqual(model.overLimit, 1)
        XCTAssertFalse(model.canSend)
        model.draft = "/msg Sam " + String(repeating: "😀", count: 129)
        XCTAssertEqual(model.overLimit, 2)
        model.draft = "/kick Sam"
        XCTAssertTrue(model.unsupported)
        XCTAssertFalse(model.canSend)
    }
}

final class TimelineLogicTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func kinds(_ rows: [TimelineRow]) -> [String] {
        rows.map {
            switch $0.kind {
            case .day: "day"
            case .new: "new"
            case .event(let event): "\(event.seq)"
            }
        }
    }

    private func rows(
        _ events: [ServerEvent], filter: EventFilter = .all, after: Int64? = nil,
        upTo: Int64 = .max
    ) -> [String] {
        let new = TimelineLogic.firstNew(events, after: after, upTo: upTo)
        return kinds(TimelineLogic.rows(events, filter: filter, firstNew: new, upTo: upTo, calendar: utc))
    }

    func testMergeSortsAndDropsDuplicates() {
        let merged = TimelineLogic.merge(
            [Fixtures.event(3), Fixtures.event(1)], [Fixtures.event(3), Fixtures.event(2)])
        XCTAssertEqual(merged.map(\.seq), [1, 2, 3])
    }

    func testADateStandsBeforeEachDay() {
        let day: Int64 = 86_400_000
        let events = [Fixtures.event(1, time: 0), Fixtures.event(2, time: 1), Fixtures.event(3, time: day)]
        XCTAssertEqual(rows(events), ["day", "1", "2", "day", "3"])
        XCTAssertEqual(Set(TimelineLogic.rows(events, filter: .all, firstNew: nil, upTo: 0, calendar: utc).map(\.id)).count, 5)
    }

    func testTheDividerStandsBeforeWhatWasMissed() {
        let events = [Fixtures.event(1), Fixtures.event(2), Fixtures.event(3)]
        XCTAssertEqual(rows(events, after: 1), ["day", "1", "new", "2", "3"])
        XCTAssertEqual(rows(events, after: 3), ["day", "1", "2", "3"])
        XCTAssertEqual(rows(events, after: 0), ["day", "1", "2", "3"])
    }

    func testAnEventThatArrivesWhileWatchingIsNotCalledNew() {
        let events = [Fixtures.event(1), Fixtures.event(2)]
        XCTAssertEqual(rows(events, after: 1, upTo: 1), ["day", "1", "2"])
    }

    func testTheDividerStandsBeforeTheNextEventThatIsShown() {
        let events = [Fixtures.event(1), Fixtures.event(2, "join"), Fixtures.event(3)]
        XCTAssertEqual(rows(events, filter: .chat, after: 1), ["day", "1", "new", "3"])
        XCTAssertEqual(rows(events, filter: .chat, after: 1, upTo: 2), ["day", "1", "3"])
    }

    func testEachFilterShowsItsKindsOnly() {
        let types = [
            "chat", "msg", "advancement", "quest", "death", "join", "leave", "server_start", "server_stop",
        ]
        let events = types.enumerated().map { Fixtures.event(Int64($0.offset + 1), $0.element) }
        let shown = EventFilter.allCases.map { rows(events, filter: $0).filter { $0 != "day" } }
        XCTAssertEqual(shown, [
            (1...9).map(String.init), ["1"], ["2"], ["3", "4"], ["5"], ["6", "7"], ["8", "9"],
        ])
    }

    func testPrefillKeepsWhatWasTyped() {
        XCTAssertEqual(TimelineLogic.prefill("", to: "Sam"), "/msg Sam ")
        XCTAssertEqual(TimelineLogic.prefill("see you", to: "Sam"), "/msg Sam see you")
        XCTAssertEqual(TimelineLogic.prefill("/msg Alex see you", to: "Sam"), "/msg Sam see you")
        XCTAssertEqual(TimelineLogic.prefill("/w Alex", to: "Sam"), "/msg Sam ")
        XCTAssertEqual(TimelineLogic.prefill("/kick Alex", to: "Sam"), "/msg Sam ")
    }

    func testARowPrefillsTheOtherPlayerAndNeverYourself() {
        let me = Fixtures.alex
        let received = Fixtures.event(1, "msg")
        XCTAssertEqual(TimelineLogic.recipient(of: received, me: me), "Sam")
        XCTAssertNil(TimelineLogic.recipient(of: Fixtures.event(2, "chat"), me: Fixtures.sam))
        let sent = try! JSONDecoder().decode(ServerEvent.self, from: Data(
            #"{"seq":3,"time":0,"type":"msg","player":{"uuid":"\#(me.uuid)","name":"Alex"},"to":{"uuid":"\#(Fixtures.sam.uuid)","name":"Sam"},"text":"hi"}"#.utf8))
        XCTAssertEqual(TimelineLogic.recipient(of: sent, me: me), "Sam")
    }
}

@MainActor
final class ServerStoreTests: XCTestCase {
    private let server = FakeServer()

    private func whileHeld(
        _ method: String, _ name: String, count: Int, file: StaticString = #filePath,
        line: UInt = #line, _ call: @escaping @MainActor () async -> Void
    ) async {
        await whileHeld(server, method, name, count: count, file: file, line: line, call)
    }

    private let tokens = MemoryTokenStore()
    private var folder: URL!
    private var id: UUID { UUID(uuidString: Fixtures.serverID)! }

    override func setUp() async throws {
        folder = temporaryFolder()
        server.reply("DELETE", "device", 204)
    }

    private let clock = TestClock()

    private func store() -> ServerStore {
        ServerStore(
            directory: folder, tokens: tokens, makeTransport: server.transport,
            now: { [clock] in clock.now })
    }

    private func pair(_ store: ServerStore, token: String, player: Player = Fixtures.alex, base: URL = Fixtures.base) async throws {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: token, player: player))
        try await store.pair(base: base, code: "ABCD2345", deviceName: "Test phone")
    }

    private var cache: URL { folder.appending(path: "timeline-\(Fixtures.serverID).json") }

    private func writeCache() throws {
        var timeline = Timeline()
        timeline.merge([Fixtures.event(1, "msg")])
        try JSONEncoder().encode(timeline).write(to: cache)
    }

    func testPairingAddsAServerWhoseTokenIsOnlyInTheTokenStore() async throws {
        let first = store()
        try await pair(first, token: "secret-one")
        XCTAssertEqual(first.servers.map(\.id), [id])
        XCTAssertEqual(first.selected?.id, id)
        XCTAssertEqual(tokens.token(for: id), "secret-one")
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("secret-one"))
        }
        XCTAssertEqual(store().servers, first.servers)
    }

    func testPairingAgainReplacesTheTokenAndAddress() async throws {
        let store = store()
        try await pair(store, token: "one")
        try writeCache()
        let moving = Task { try await pair(store, token: "two", base: URL(string: "https://b.example")!) }
        await waitFor("question") { store.addressSwitch != nil }
        store.answerSwitch(true)
        try await moving.value
        XCTAssertEqual(store.servers.count, 1)
        XCTAssertEqual(store.servers[0].address.host, "b.example")
        XCTAssertEqual(tokens.token(for: id), "two")
        XCTAssertEqual(store.model?.events.map(\.seq), [1])
    }

    func testAnotherPlayerDoesNotSeeTheOldTimeline() async throws {
        let store = store()
        try await pair(store, token: "one")
        try writeCache()
        try await pair(store, token: "two", player: Fixtures.sam)
        XCTAssertEqual(store.model?.events.count, 0)
    }

    func testRemovingDeletesTheTokenAndCacheEvenWhenTheServerCannotBeReached() async throws {
        let store = store()
        try await pair(store, token: "one")
        try writeCache()
        server.goOffline()
        await store.remove(id)
        XCTAssertEqual(server.requests("DELETE", "device").count, 1)
        XCTAssertTrue(store.servers.isEmpty)
        XCTAssertNil(store.model)
        XCTAssertNil(tokens.token(for: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testRemovingForgetsWhichMapWasLookedAt() async throws {
        let key = "map.last.\(Fixtures.serverID)"
        let store = store()
        try await pair(store, token: "one")
        UserDefaults.standard.set("world", forKey: key)
        await store.remove(id)
        XCTAssertNil(UserDefaults.standard.string(forKey: key))
    }

    func testPairingClosesThePairingForm() async throws {
        let store = store()
        store.pairing = PairPrefill()
        try await pair(store, token: "one")
        XCTAssertNil(store.pairing)
    }

    func testAFailedPairingKeepsTheForm() async throws {
        let store = store()
        store.pairing = PairPrefill()
        server.reply("POST", "pair", 410)
        try? await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
        XCTAssertNotNil(store.pairing)
    }

    func testPairingAgainAsTheSamePlayerKeepsTheDraft() async throws {
        let store = store()
        try await pair(store, token: "one")
        store.model?.draft = "half typed"
        try await pair(store, token: "two")
        XCTAssertEqual(store.model?.draft, "half typed")
        try await pair(store, token: "three", player: Fixtures.sam)
        XCTAssertEqual(store.model?.draft, "")
    }

    private let otherID = "1e8a6a1f-6b4c-4e3f-8c2d-7a1b4c2d3e4f"

    private func pairOther(_ store: ServerStore) async throws {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "other", server: otherID))
        try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
    }

    func testEachServerKeepsItsDraft() async throws {
        let store = store()
        try await pair(store, token: "one")
        store.model?.draft = "for the first"
        try await pairOther(store)
        XCTAssertEqual(store.model?.draft, "")
        store.model?.draft = "for the second"
        store.select(id)
        XCTAssertEqual(store.model?.draft, "for the first")
        store.select(UUID(uuidString: otherID)!)
        XCTAssertEqual(store.model?.draft, "for the second")
    }

    /// Both servers paired, the first one on screen and connected.
    private func twoServers(chatStatus: Int) async throws -> ServerStore {
        server.reply("GET", "events", 200, Fixtures.page([]))
        server.reply("GET", "status", 200, #"{"server":{"id":"\#(Fixtures.serverID)","name":"S"},"online":[]}"#)
        server.reply("POST", "chat", chatStatus)
        let store = store()
        store.setActive(true)
        try await pair(store, token: "one")
        try await pairOther(store)
        store.select(id)
        await waitFor("online") { store.model?.link == .online }
        return store
    }

    func testAFailedMessageStaysWithItsServer() async throws {
        let store = try await twoServers(chatStatus: 500)
        let first = try XCTUnwrap(store.model)
        first.draft = "once"
        server.hold()
        let sending = Task { await first.send() }
        await waitFor("sending") { first.sending }
        store.select(UUID(uuidString: otherID)!)
        server.release()
        await sending.value
        XCTAssertEqual(store.model?.outbox.failed.count, 0)
        store.select(id)
        XCTAssertEqual(store.model?.outbox.failed.map(\.message), [.chat("once")])
        store.setActive(false)
    }

    func testASendStillRunningAfterSwitchingIsNotSentTwice() async throws {
        let store = try await twoServers(chatStatus: 202)
        let first = try XCTUnwrap(store.model)
        first.draft = "once"
        server.hold("POST")
        let sending = Task { await first.send() }
        await waitFor("sending") { first.sending }
        store.select(UUID(uuidString: otherID)!)
        store.select(id)
        await waitFor("online") { store.model?.link == .online }
        XCTAssertEqual(store.model?.draft, "once")
        XCTAssertEqual(store.model?.sending, true)
        await whileHeld("POST", "chat", count: 1) { await store.model?.send() }
        await sending.value
        XCTAssertEqual(store.model?.draft, "")
        XCTAssertEqual(server.requests("POST", "chat").count, 1)
        store.setActive(false)
    }

    func testARetryStillRunningAfterSwitchingIsNotSentTwice() async throws {
        let store = try await twoServers(chatStatus: 500)
        store.model?.draft = "once"
        await store.model?.send()
        server.reply("POST", "chat", 202)
        let first = try XCTUnwrap(store.model)
        let message = try XCTUnwrap(first.outbox.failed.first)
        server.hold("POST")
        let retrying = Task { await first.retry(message.id) }
        await waitFor("sending") { first.sending }
        store.select(UUID(uuidString: otherID)!)
        store.select(id)
        await waitFor("online") { store.model?.link == .online }
        await whileHeld("POST", "chat", count: 2) { await store.model?.retry(message.id) }
        await retrying.value
        XCTAssertEqual(server.requests("POST", "chat").count, 2)
        XCTAssertEqual(store.model?.outbox.failed.count, 0)
        store.setActive(false)
    }

    /// Read marks, a failed message and drafts for the server on screen.
    private func leaveTraces(_ store: ServerStore) async throws {
        store.setActive(true)
        await waitFor("online") { store.model?.link == .online }
        store.model?.screen = .chat(Fixtures.sam.uuid)
        server.reply("POST", "chat", 500)
        await store.model?.send(.chat("lost"), from: .feed)
        store.model?.outbox.setDraft("half", for: .chat(Fixtures.sam.uuid))
        store.model?.outbox.setDraft("new", for: .newMessage)
        store.model?.outbox.newRecipient = "Sam"
    }

    private func assertNoTraces(_ store: ServerStore, line: UInt = #line) {
        XCTAssertEqual(store.model?.outbox.failed.count, 0, line: line)
        XCTAssertEqual(store.model?.outbox.draft(for: .chat(Fixtures.sam.uuid)), "", line: line)
        XCTAssertEqual(store.model?.outbox.draft(for: .newMessage), "", line: line)
        XCTAssertEqual(store.model?.outbox.newRecipient, "", line: line)
    }

    func testAnotherPlayerGetsNothingOfTheOldOne() async throws {
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.msg(1, from: Fixtures.sam, to: Fixtures.alex)]))
        server.reply("GET", "status", 200, Fixtures.status([]))
        let store = store()
        try await pair(store, token: "one")
        try await leaveTraces(store)
        store.setActive(false)
        try await pair(store, token: "two", player: Fixtures.kai)
        assertNoTraces(store)
        XCTAssertEqual(store.model?.feedUnread, 0)
        XCTAssertEqual(store.model?.events.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
    }

    func testRemovingForgetsWhatWasNotSent() async throws {
        server.reply("GET", "events", 200, Fixtures.page([]))
        server.reply("GET", "status", 200, Fixtures.status([]))
        let store = store()
        try await pair(store, token: "one")
        try await leaveTraces(store)
        store.setActive(false)
        await store.remove(id)
        try await pair(store, token: "two")
        assertNoTraces(store)
    }

    // MARK: Skins

    private let skinCode = String(repeating: "a", count: 64)

    /// A store that is connected and holds one skin.
    private func storeWithASkin() async throws -> ServerStore {
        server.reply("GET", "events", 200, Fixtures.page([]))
        server.reply("GET", "status", 200, Fixtures.status([]))
        server.reply("GET", "skins", 200, #"{"skins":{"\#(Fixtures.sam.uuid)":"\#(skinCode)"}}"#, etag: "v1")
        let store = store()
        store.setActive(true)
        try await pair(store, token: "one")
        await waitFor("skins") { store.model?.skins == [Fixtures.sam.uuid: self.skinCode] }
        return store
    }

    private var skinRequests: [URLRequest] { server.requests("GET", "skins") }

    func testRemovingForgetsTheSkinsEvenWhileTheyAreAskedFor() async throws {
        let store = try await storeWithASkin()
        server.hold(matching: "/skins")
        // Connecting again asks again, with the tag.
        store.setActive(false)
        store.setActive(true)
        await waitFor("asking") { self.skinRequests.count == 2 }
        XCTAssertEqual(skinRequests.last?.value(forHTTPHeaderField: "If-None-Match"), "v1")
        await store.remove(id)
        server.release()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        server.hold(matching: "/skins")
        try await pair(store, token: "two")
        XCTAssertEqual(store.model?.skins, [:])
        await waitFor("asking anew") { self.skinRequests.count == 3 }
        XCTAssertNil(skinRequests.last?.value(forHTTPHeaderField: "If-None-Match"))
        server.release()
        store.setActive(false)
    }

    func testAnotherPlayerGetsNoSkinsOfTheOldOne() async throws {
        let store = try await storeWithASkin()
        server.hold(matching: "/skins")
        try await pair(store, token: "two", player: Fixtures.kai)
        XCTAssertEqual(store.model?.skins, [:])
        await waitFor("asking anew") { self.skinRequests.count == 2 }
        XCTAssertNil(skinRequests.last?.value(forHTTPHeaderField: "If-None-Match"))
        server.release()
        store.setActive(false)
    }

    func testTheStoreTellsWhenItsServerIsBack() async throws {
        let store = try await storeWithASkin()
        var comebacks = 0
        store.onReconnect = { comebacks += 1 }
        server.goOffline()
        server.dropStreams()
        await waitFor("offline") { store.model?.link == .offline }
        server.goOnline()
        await waitFor("online") { store.model?.link == .online }
        XCTAssertEqual(comebacks, 1)
        // Another pairing is a first connection.
        try await pair(store, token: "two", player: Fixtures.kai)
        await waitFor("online anew") { store.model?.link == .online }
        XCTAssertEqual(comebacks, 1)
        store.setActive(false)
    }

    // MARK: Cancelled pairing

    /// Cancels as the reply is handed over, after the check inside the transport.
    private struct CancelledAfterReply: HTTPTransport {
        let base: any HTTPTransport

        func send(_ request: URLRequest) async throws -> HTTPReply {
            try Task.checkCancellation()
            let reply = try await base.send(request)
            if request.httpMethod == "POST" { withUnsafeCurrentTask { $0?.cancel() } }
            return reply
        }

        func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
            try await base.lines(request)
        }
    }

    func testATokenThatArrivesAfterCancellingIsGivenBackAndNotKept() async throws {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "late"))
        let store = ServerStore(
            directory: folder, tokens: tokens,
            makeTransport: { [server] report in CancelledAfterReply(base: server.transport(report)) })
        store.pairing = PairPrefill()
        let request = Task {
            try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
        }
        do {
            try await request.value
            XCTFail("a cancelled pairing succeeded")
        } catch is CancellationError {}
        XCTAssertEqual(store.servers, [])
        XCTAssertNil(store.model)
        XCTAssertNil(tokens.token(for: id))
        XCTAssertNotNil(store.pairing)
        XCTAssertEqual(
            server.requests("DELETE", "device").map { $0.value(forHTTPHeaderField: "Authorization") },
            ["Bearer late"])
    }

    // MARK: Waiting to pair

    func testTheWaitToPairBelongsToOneAddress() async throws {
        let store = store()
        server.reply("POST", "pair", 429, retryAfter: 30)
        try? await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
        XCTAssertEqual(store.pairSecondsLeft(for: Fixtures.base), 30)
        clock.advance(-3600)
        XCTAssertEqual(store.pairSecondsLeft(for: Fixtures.base), 60)
        clock.advance(3600)
        XCTAssertEqual(store.pairSecondsLeft(for: URL(string: "HTTPS://A.example/")!), 30)
        XCTAssertEqual(store.pairSecondsLeft(for: URL(string: "https://b.example")!), 0)
        XCTAssertEqual(store.pairSecondsLeft(for: URL(string: "https://a.example/mc")!), 0)
        clock.advance(30)
        XCTAssertEqual(store.pairSecondsLeft(for: Fixtures.base), 0)
    }

    // MARK: Which servers answer

    private func threeServers() async throws -> ServerStore {
        let store = store()
        for (index, host) in ["a", "b", "c"].enumerated() {
            let server = index == 0 ? Fixtures.serverID : "1e8a6a1f-6b4c-4e3f-8c2d-7a1b4c2d3e4\(index)"
            self.server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "token-\(host)", server: server))
            try await store.pair(
                base: URL(string: "https://\(host).example")!, code: "ABCD2345", deviceName: "Test phone")
        }
        store.select(id)
        return store
    }

    func testOnlyOtherServersThatAnswerAreReachable() async throws {
        let store = try await threeServers()
        let others = store.servers.filter { $0.id != id }.map(\.id)
        server.reply("GET", "status", 200, Fixtures.status([]), host: "b.example")
        server.reply("GET", "status", 401, host: "c.example")
        let link = store.model?.link
        let reachable = await store.reachableServers()
        XCTAssertEqual(reachable, [others[0]])
        XCTAssertEqual(store.model?.link, link)
        XCTAssertEqual(
            Set(server.requests("GET", "status").map {
                "\($0.url?.host ?? "") \($0.value(forHTTPHeaderField: "Authorization") ?? "")"
            }),
            ["b.example Bearer token-b", "c.example Bearer token-c"])
        server.reply("GET", "status", 403, host: "b.example")
        let after = await store.reachableServers()
        XCTAssertEqual(after, [])
    }

    func testAServerThatDoesNotAnswerInTimeIsNotReachable() async throws {
        let store = try await threeServers()
        server.reply("GET", "status", 200, Fixtures.status([]))
        server.hold()
        let reachable = await store.reachableServers(timeout: .milliseconds(100))
        server.release()
        XCTAssertEqual(reachable, [])
    }

    // MARK: Another host

    private let elsewhere = URL(string: "https://b.example")!

    private var revoked: [String] {
        server.requests("DELETE", "device").map {
            "\($0.url?.host ?? "") \($0.value(forHTTPHeaderField: "Authorization") ?? "")"
        }
    }

    /// Paired once, with a cache, a draft, and another pairing waiting for the answer.
    private func asked(player: Player = Fixtures.alex) async throws -> (ServerStore, Task<Void, any Error>) {
        let store = store()
        try await pair(store, token: "one")
        try writeCache()
        store.model?.draft = "half typed"
        store.pairing = PairPrefill()
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "two", player: player, name: "Impostor"))
        let request = Task { [elsewhere] in
            try await store.pair(base: elsewhere, code: "ABCD2345", deviceName: "Test phone")
        }
        await waitFor("question") { store.addressSwitch != nil }
        return (store, request)
    }

    private func assertUntouched(_ store: ServerStore, _ model: TimelineModel?, line: UInt = #line) {
        XCTAssertEqual(store.servers.map(\.address), [Fixtures.base], line: line)
        XCTAssertEqual(store.servers.map(\.name), ["Example Server"], line: line)
        XCTAssertEqual(store.servers.map(\.player), [Fixtures.alex], line: line)
        XCTAssertEqual(tokens.token(for: id), "one", line: line)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path), line: line)
        XCTAssertEqual(store.model?.draft, "half typed", line: line)
        XCTAssertTrue(store.model === model, line: line)
    }

    func testAnotherHostAsksBeforeAnythingChanges() async throws {
        let (store, request) = try await asked()
        let question = store.addressSwitch
        XCTAssertEqual(question?.name, "Example Server")
        XCTAssertEqual(question?.from, "a.example")
        XCTAssertEqual(question?.to, "b.example")
        assertUntouched(store, store.model)
        XCTAssertEqual(revoked, [])
        store.answerSwitch(false)
        try await request.value
    }

    func testCancellingKeepsTheServerAndGivesTheNewTokenBack() async throws {
        let (store, request) = try await asked()
        let model = store.model
        store.answerSwitch(false)
        try await request.value
        assertUntouched(store, model)
        XCTAssertEqual(revoked, ["b.example Bearer two"])
        XCTAssertNil(store.pairing)
        XCTAssertNil(store.addressSwitch)
    }

    func testSwitchingMovesTheServerAndRevokesTheOldToken() async throws {
        let (store, request) = try await asked()
        store.answerSwitch(true)
        try await request.value
        XCTAssertEqual(store.servers.map(\.address), [elsewhere])
        XCTAssertEqual(tokens.token(for: id), "two")
        XCTAssertNil(store.pairing)
        XCTAssertNil(store.addressSwitch)
        await waitFor("revoke") { !revoked.isEmpty }
        XCTAssertEqual(revoked, ["a.example Bearer one"])
    }

    func testAnotherPlayerOnAnotherHostIsAskedToo() async throws {
        let (store, request) = try await asked(player: Fixtures.sam)
        assertUntouched(store, store.model)
        store.answerSwitch(false)
        try await request.value
        assertUntouched(store, store.model)
    }

    func testAnotherLinkWhileAskingCancels() async throws {
        let (store, request) = try await asked()
        let model = store.model
        let next = PairPrefill(address: "https://c.example")
        store.pairing = next
        await waitFor("question gone") { store.addressSwitch == nil }
        store.answerSwitch(false)
        _ = await request.result
        assertUntouched(store, model)
        XCTAssertEqual(revoked, ["b.example Bearer two"])
        XCTAssertEqual(store.pairing?.id, next.id)
    }

    func testTheSameHostIsNotAsked() async throws {
        let store = store()
        try await pair(store, token: "one")
        let moved = URL(string: "https://A.Example:8443/mc")!
        try await pair(store, token: "two", base: moved)
        XCTAssertNil(store.addressSwitch)
        XCTAssertEqual(store.servers.map(\.address), [moved])
    }

    // MARK: The old token

    func testPairingAgainRevokesTheOldTokenWithoutWaitingForIt() async throws {
        let store = store()
        try await pair(store, token: "one", base: URL(string: "https://a.example/old")!)
        XCTAssertEqual(revoked, [])
        server.hold("DELETE")
        var done = false
        let request = Task {
            try await pair(store, token: "two")
            done = true
        }
        await waitFor("paired while the old server is silent") { done }
        await waitFor("revoke") { !revoked.isEmpty }
        XCTAssertEqual(server.requests("DELETE", "device").first?.url?.path, "/old/api/v1/device")
        XCTAssertEqual(revoked, ["a.example Bearer one"])
        server.release()
        try await request.value
    }

    func testAFailedRevokeDoesNotFailThePairing() async throws {
        let store = store()
        try await pair(store, token: "one")
        server.reply("DELETE", "device", 500)
        try await pair(store, token: "two")
        XCTAssertEqual(tokens.token(for: id), "two")
    }

    // MARK: Tokens a server has not forgotten yet

    /// Removed while out of reach, so the server still has the token.
    private func removedOffline() async throws {
        let store = store()
        try await pair(store, token: "one")
        server.goOffline()
        await store.remove(id)
        XCTAssertEqual(revoked, ["a.example Bearer one"])
        server.goOnline()
    }

    /// Long enough for a request that should not be sent.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(100)) }

    func testATokenIsRevokedLaterEvenAfterTheAppWasClosed() async throws {
        try await removedOffline()
        XCTAssertEqual(tokens.revocations().map(\.token), ["one"])
        let store = store()
        XCTAssertEqual(revoked.count, 1)
        store.setActive(true)
        await waitFor("the second try") { tokens.revocations().isEmpty }
        XCTAssertEqual(revoked, Array(repeating: "a.example Bearer one", count: 2))
        store.setActive(false)
        store.setActive(true)
        try await settle()
        XCTAssertEqual(revoked.count, 2, "it is done")
    }

    func testOnlyAServerThatHasForgottenTheTokenEndsTheTries() async throws {
        for (status, done) in [(204, true), (401, true), (200, false), (403, false), (404, false), (500, false)] {
            let store = store()
            server.reply("DELETE", "device", status)
            try await pair(store, token: "one")
            await store.remove(id)
            XCTAssertEqual(tokens.revocations().isEmpty, done, "\(status)")
            for left in tokens.revocations() { tokens.forget(left.id) }
        }
    }

    func testTheTokenOfAnotherPairingIsNotRevoked() async throws {
        try await removedOffline()
        let store = store()
        try await pair(store, token: "two")
        store.setActive(true)
        defer { store.setActive(false) }
        await waitFor("the old token") { tokens.revocations().isEmpty }
        XCTAssertEqual(revoked, Array(repeating: "a.example Bearer one", count: 2))
        XCTAssertEqual(tokens.token(for: id), "two")
    }

    func testAReplacedTokenIsTriedAgainToo() async throws {
        let store = store()
        try await pair(store, token: "one")
        server.reply("DELETE", "device", 500)
        try await pair(store, token: "two")
        await waitFor("the first try") { revoked.count == 1 }
        XCTAssertEqual(tokens.revocations().map(\.token), ["one"])
        try await settle()
        server.reply("DELETE", "device", 204)
        store.setActive(true)
        defer { store.setActive(false) }
        await waitFor("the second try") { tokens.revocations().isEmpty }
        XCTAssertEqual(revoked, Array(repeating: "a.example Bearer one", count: 2))
    }

    /// The app can be stopped after the token was kept and before the server left the list.
    func testATokenInUseIsNeverRevoked() async throws {
        let store = store()
        try await pair(store, token: "one")
        tokens.keep(
            Revocation(id: UUID(), server: id, token: "one", address: Fixtures.base, since: clock.now))
        store.setActive(true)
        defer { store.setActive(false) }
        try await settle()
        XCTAssertEqual(revoked, [])
        XCTAssertEqual(tokens.revocations().count, 0)
    }

    func testATryStillRunningIsNotSentTwice() async throws {
        try await removedOffline()
        let store = store()
        server.hold("DELETE")
        store.setActive(true)
        defer { store.setActive(false) }
        await waitFor("the second try") { revoked.count == 2 }
        store.setActive(true)
        try await settle()
        XCTAssertEqual(revoked.count, 2)
        server.release()
        await waitFor("the answer") { tokens.revocations().isEmpty }
    }

    func testAServerThatIsGoneIsGivenUpAfterNinetyDays() async throws {
        try await removedOffline()
        server.goOffline()
        let store = store()
        defer { store.setActive(false) }
        clock.advance(90 * 24 * 3600)
        store.setActive(true)
        await waitFor("the last try") { revoked.count == 2 }
        try await settle()
        XCTAssertEqual(tokens.revocations().count, 1)
        clock.advance(1)
        store.setActive(true)
        try await settle()
        XCTAssertEqual(revoked.count, 2)
        XCTAssertEqual(tokens.revocations().count, 0)
    }

    func testOnlyTheNewestTwentyAreKept() async throws {
        let store = store()
        server.reply("DELETE", "device", 500)
        for number in 1...22 {
            try await pair(store, token: "t\(number)")
            await store.remove(id)
            clock.advance(1)
        }
        XCTAssertEqual(
            tokens.revocations().sorted { $0.since < $1.since }.map(\.token), (3...22).map { "t\($0)" })
    }

    // MARK: A server that has moved

    /// The SHA-256 of "one".
    private let hashOfOne = "7692c3ad3540bb803c020b3aee66cd8887123234ea0c6e7143c0add73ff431ed"

    /// What each host was asked to revoke by its hash, with which token.
    private var revokedByHash: [String] {
        server.requests("POST", "revoke").map { request in
            let body = request.httpBody.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: String]
            }
            return "\(request.url?.host ?? "") "
                + "\(request.value(forHTTPHeaderField: "Authorization") ?? "") \(body?["tokenHash"] ?? "")"
        }
    }

    private func pairElsewhere(_ store: ServerStore, token: String) async throws {
        let request = Task { try await pair(store, token: token, base: elsewhere) }
        await waitFor("question") { store.addressSwitch != nil }
        store.answerSwitch(true)
        try await request.value
    }

    /// 401 because the old address can be another server by now.
    func testTheNewAddressForgetsTheOldTokenByItsHash() async throws {
        for status in [500, 401] {
            server.reply("DELETE", "device", status, host: "a.example")
            server.reply("POST", "revoke", 204, host: "b.example")
            let store = store()
            try await pair(store, token: "one")
            try await pairElsewhere(store, token: "two")
            await waitFor("the new address") { tokens.revocations().isEmpty }
            XCTAssertEqual(revokedByHash.last, "b.example Bearer two \(hashOfOne)")
            XCTAssertEqual(tokens.token(for: id), "two")
            // The token itself goes to the old address only.
            XCTAssertFalse(revoked.contains("b.example Bearer one"))
            await store.remove(id)
            for left in tokens.revocations() { tokens.forget(left.id) }
        }
    }

    func testANewAddressThatDoesNotAnswerIsAskedAgain() async throws {
        server.reply("DELETE", "device", 401, host: "a.example")
        server.reply("POST", "revoke", 404, #"{"error":"not_found"}"#)
        let store = store()
        try await pair(store, token: "one")
        try await pairElsewhere(store, token: "two")
        await waitFor("the first try") { revokedByHash.count == 1 }
        try await settle()
        XCTAssertEqual(tokens.revocations().map(\.token), ["one"], "a 401 of the old address is not enough")
        server.reply("POST", "revoke", 204)
        store.setActive(true)
        defer { store.setActive(false) }
        await waitFor("the second try") { tokens.revocations().isEmpty }
        XCTAssertEqual(revokedByHash.count, 2)
    }

    func testAServerRemovedOfflineAndPairedAtItsNewAddressForgetsToo() async throws {
        try await removedOffline()
        server.reply("DELETE", "device", 500, host: "a.example")
        server.reply("POST", "revoke", 204)
        try await pair(store(), token: "two", base: elsewhere)
        await waitFor("the new address") { tokens.revocations().isEmpty }
        XCTAssertEqual(revokedByHash, ["b.example Bearer two \(hashOfOne)"])
    }

    func testAnotherServerIsNotAsked() async throws {
        try await removedOffline()
        server.reply("DELETE", "device", 500, host: "a.example")
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "other", server: otherID))
        try await store().pair(base: elsewhere, code: "ABCD2345", deviceName: "Test phone")
        await waitFor("the old address") { revoked.count == 2 }
        try await settle()
        XCTAssertEqual(revokedByHash, [])
        XCTAssertEqual(tokens.revocations().count, 1)
    }

    /// Takes no new token.
    private struct LockedTokenStore: TokenStore {
        let base: MemoryTokenStore
        func token(for server: UUID) -> String? { base.token(for: server) }
        func set(_ token: String, for server: UUID) throws { throw KeychainError(status: -25308) }
        func remove(for server: UUID) { base.remove(for: server) }
        func revocations() -> [Revocation] { base.revocations() }
        func keep(_ revocation: Revocation) { base.keep(revocation) }
        func forget(_ revocation: UUID) { base.forget(revocation) }
    }

    func testANewTokenThatCannotBeStoredIsGivenBackAndTheOldOneStays() async throws {
        try await pair(store(), token: "one")
        let locked = ServerStore(
            directory: folder, tokens: LockedTokenStore(base: tokens), makeTransport: server.transport,
            now: { [clock] in clock.now })
        do {
            try await pair(locked, token: "two")
            XCTFail("paired without a token")
        } catch is KeychainError {}
        XCTAssertEqual(revoked, ["a.example Bearer two"])
        XCTAssertEqual(tokens.token(for: id), "one")
        XCTAssertEqual(tokens.revocations().count, 0)
        XCTAssertEqual(locked.servers.count, 1)
    }

    /// Everything but the tokens in use is refused.
    private struct FullTokenStore: TokenStore {
        let base: MemoryTokenStore
        func token(for server: UUID) -> String? { base.token(for: server) }
        func set(_ token: String, for server: UUID) { base.set(token, for: server) }
        func remove(for server: UUID) { base.remove(for: server) }
        func revocations() -> [Revocation] { [] }
        func keep(_ revocation: Revocation) throws { throw KeychainError(status: -34018) }
        func forget(_ revocation: UUID) {}
    }

    func testWithoutRoomInTheKeychainItIsTriedWhileTheAppRuns() async throws {
        let store = ServerStore(
            directory: folder, tokens: FullTokenStore(base: tokens), makeTransport: server.transport,
            now: { [clock] in clock.now })
        try await pair(store, token: "one")
        server.goOffline()
        await store.remove(id)
        XCTAssertTrue(store.servers.isEmpty)
        server.goOnline()
        store.setActive(true)
        defer { store.setActive(false) }
        await waitFor("the second try") { revoked.count == 2 }
        try await settle()
        store.setActive(true)
        try await settle()
        XCTAssertEqual(revoked.count, 2)
    }

    func testAFailedPairingRevokesNothing() async throws {
        let store = store()
        try await pair(store, token: "one")
        server.reply("POST", "pair", 410)
        try? await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
        XCTAssertEqual(revoked, [])
    }

    func testTheCacheIsLeftOutOfBackups() async throws {
        _ = store()
        let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }
}
