import WaypostKit
import XCTest

@testable import Waypost

@MainActor
final class TimelineModelTests: XCTestCase {
    private let server = FakeServer()
    private var folder: URL!
    private var now = Date(timeIntervalSince1970: 1_000_000)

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
        return TimelineModel(
            server: saved, token: "secret", cache: folder.appending(path: "t.json"),
            makeTransport: server.transport)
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
        _ = await connected()
        XCTAssertTrue(server.requests("GET", "events").isEmpty)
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
        server.reply("GET", "events", 200, Fixtures.page([Fixtures.event(3, time: nowMs + fiveMinutes)]))
        let model = await connected()
        push(2, time: nowMs + fiveMinutes)
        push(3, time: nowMs + fiveMinutes)
        await waitFor("events") { model.events.count == 3 }
        await waitFor("divider") { kinds(model) == ["day", "1", "new", "2", "3"] }
        XCTAssertEqual(server.requests("GET", "events").last?.url?.query, "limit=50")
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
        let known = [3, 2].map { Fixtures.json(Fixtures.event($0, time: nowMs)) }.joined(separator: ",")
        server.reply("GET", "events", 200, #"{"events":[{"seq":4,"time":0,"type":"from_a_mod"},\#(known)]}"#)
        let model = await connected()
        push(2, time: nowMs)
        push(3, time: nowMs)
        await waitFor("divider") { kinds(model) == ["day", "1", "new", "2", "3"] }
        // One event would be the unknown one, which is left out of the answer.
        XCTAssertEqual(server.requests("GET", "events").last?.url?.query, "limit=50")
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
        model.hidden = [.chat]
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
        await model.send()
        server.release()
        await sending.value
        XCTAssertEqual(model.draft, "first and more")
        XCTAssertEqual(server.requests("POST", "chat").count, 2)
    }

    func testAnUnknownPlayerIsNamedAndTheTextStays() async {
        server.reply("POST", "msg", 404, #"{"error":"unknown_player"}"#)
        let model = await connected()
        model.draft = "/msg Nobody hi"
        await model.send()
        XCTAssertEqual(model.sendError, .unknownPlayer("Nobody"))
        XCTAssertEqual(model.draft, "/msg Nobody hi")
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
        _ events: [ServerEvent], hidden: Set<EventCategory> = [], after: Int64? = nil,
        upTo: Int64 = .max
    ) -> [String] {
        let new = TimelineLogic.firstNew(events, after: after, upTo: upTo)
        return kinds(TimelineLogic.rows(events, hidden: hidden, firstNew: new, upTo: upTo, calendar: utc))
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
        XCTAssertEqual(Set(TimelineLogic.rows(events, hidden: [], firstNew: nil, upTo: 0, calendar: utc).map(\.id)).count, 5)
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
        XCTAssertEqual(rows(events, hidden: [.presence], after: 1), ["day", "1", "new", "3"])
        XCTAssertEqual(rows(events, hidden: [.presence], after: 1, upTo: 2), ["day", "1", "3"])
    }

    func testHiddenKindsAreLeftOut() {
        let events = [Fixtures.event(1), Fixtures.event(2, "join"), Fixtures.event(3, "msg")]
        XCTAssertEqual(rows(events, hidden: [.presence, .chat]), ["day", "3"])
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
    private let tokens = MemoryTokenStore()
    private var folder: URL!
    private var id: UUID { UUID(uuidString: Fixtures.serverID)! }

    override func setUp() async throws {
        folder = temporaryFolder()
        server.reply("DELETE", "device", 204)
    }

    private func store() -> ServerStore {
        ServerStore(directory: folder, tokens: tokens, makeTransport: server.transport)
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
        try await pair(store, token: "two", base: URL(string: "https://b.example")!)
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

    func testAFailureAfterSwitchingIsShownOnItsOwnServer() async throws {
        let store = try await twoServers(chatStatus: 429)
        let first = try XCTUnwrap(store.model)
        first.draft = "once"
        server.hold()
        let sending = Task { await first.send() }
        await waitFor("sending") { first.sending }
        store.select(UUID(uuidString: otherID)!)
        server.release()
        await sending.value
        XCTAssertNil(store.model?.sendError)
        store.select(id)
        XCTAssertEqual(store.model?.sendError, .rateLimited)
        XCTAssertEqual(store.model?.draft, "once")
        store.setActive(false)
    }

    func testASendStillRunningAfterSwitchingIsNotSentTwice() async throws {
        let store = try await twoServers(chatStatus: 202)
        let first = try XCTUnwrap(store.model)
        first.draft = "once"
        server.hold()
        let sending = Task { await first.send() }
        await waitFor("sending") { first.sending }
        store.select(UUID(uuidString: otherID)!)
        store.select(id)
        XCTAssertEqual(store.model?.draft, "once")
        XCTAssertEqual(store.model?.sending, true)
        server.release()
        await sending.value
        XCTAssertEqual(store.model?.draft, "")
        store.setActive(false)
    }

    func testTheCacheIsLeftOutOfBackups() async throws {
        _ = store()
        let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }
}
