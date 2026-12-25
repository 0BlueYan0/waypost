import Foundation
import WaypostKit
import XCTest

@testable import Waypost

/// What the real heads would ask of mc-heads.net.
private final class AskedSite: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    var codes: [String] { lock.withLock { asked } }

    func head(_ code: String) async throws -> Data {
        lock.withLock { asked.append(code) }
        throw URLError(.notConnectedToInternet)
    }
}

@MainActor
final class DemoTests: XCTestCase {
    private let network = FakeServer()
    private let tokens = MemoryTokenStore()
    private let site = AskedSite()
    private var directory: URL!
    private var headFolder: URL!

    override func setUp() async throws {
        directory = temporaryFolder()
        headFolder = temporaryFolder()
    }

    private func makeStore() -> ServerStore {
        ServerStore(directory: directory, tokens: tokens) { [network] report in
            network.transport(report)
        }
    }

    private func realHeads() -> Heads {
        Heads(folder: headFolder) { [site] code in try await site.head(code) }
    }

    /// Every file below a folder with what is in it.
    private func files(_ folder: URL) -> [String: Data] {
        var found: [String: Data] = [:]
        let names = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            found[name] = (try? Data(contentsOf: folder.appending(path: name))) ?? Data()
        }
        return found
    }

    private func enter(_ store: ServerStore, language: String = "en") async throws -> TimelineModel {
        store.setActive(true)
        store.enterDemo(language: language)
        let model = try XCTUnwrap(store.model)
        await waitFor("the demo to connect") {
            model.link == .online && model.events.count == 6 && model.online.count == 3
        }
        return model
    }

    private func player(_ name: String, in model: TimelineModel) throws -> Player {
        try XCTUnwrap(model.online.first { $0.name == name })
    }

    // MARK: No network, no files

    func testWalkingTheWholeDemoAsksNothingAndWritesNothing() async throws {
        let store = makeStore()
        let before = (files(directory), files(headFolder))
        let real = realHeads()
        real.setActive(true)
        let model = try await enter(store)
        let sam = try player("Sam", in: model)
        let alex = try player("Alex", in: model)

        // Home, feed and messages.
        let heads = store.heads(over: real)
        await waitFor("the skins") { model.skins.count == 2 }
        for code in model.skins.values {
            await heads.load(code)
            XCTAssertNotNil(heads.image(for: code))
        }
        model.screen = .feed
        model.draft = "hello"
        await model.send()
        await waitFor("the echo") { model.events.last?.text == "hello" }
        XCTAssertEqual(model.events.last?.source, "app")
        XCTAssertEqual(model.events.last?.player, model.server.player)

        model.screen = .chat(sam.uuid)
        await model.send(.msg(to: sam.name, text: "soon"), from: .chat(sam.uuid))
        await waitFor("the private echo") { model.thread(with: sam.uuid).count == 2 }
        XCTAssertTrue(model.outbox.failed.isEmpty)

        // Map.
        let map = try XCTUnwrap(DemoMap.model(for: model, store: store, autoRun: false))
        map.appear()
        await map.tick()
        XCTAssertEqual(map.status, .ready)
        map.tap(alex)
        map.tap(alex)
        XCTAssertTrue(map.following)

        // Notifications.
        let notice = try XCTUnwrap(store.notice)
        await notice.load()
        XCTAssertTrue(notice.available)
        XCTAssertEqual(notice.state, .on)
        notice.pause = { _ in try await Task.sleep(for: .seconds(60)) }
        await notice.sendTest()
        XCTAssertTrue(notice.rowSent)
        notice.changeAddress()
        _ = notice.back()
        notice.toggle(\.death)
        await notice.turnOff()
        XCTAssertEqual(notice.state, .off)

        model.stop()
        store.setActive(false)
        XCTAssertEqual(network.requests.map(\.url), [])
        XCTAssertEqual(site.codes, [])
        XCTAssertEqual(files(directory), before.0)
        XCTAssertEqual(files(headFolder), before.1)
        XCTAssertNil(tokens.token(for: DemoServer.id))
        XCTAssertNil(UserDefaults.standard.string(forKey: "map.last.\(DemoServer.id.uuidString.lowercased())"))

        store.leaveDemo()
        XCTAssertNil(store.model)
        XCTAssertNil(store.notice)
        XCTAssertFalse(store.isDemo)
        XCTAssertEqual(files(directory), before.0)
        XCTAssertNil(makeStore().model, "a new start is back at pairing")
        XCTAssertEqual(network.requests.count, 0)
    }

    func testTheDemoStartsOverEveryTime() async throws {
        let store = makeStore()
        var model = try await enter(store)
        model.draft = "only once"
        await model.send()
        await waitFor("the echo") { model.events.count == 7 }
        let notice = try XCTUnwrap(store.notice)
        await notice.load()
        await notice.turnOff()
        XCTAssertEqual(notice.state, .off)

        store.leaveDemo()
        model = try await enter(store)
        XCTAssertFalse(model.events.contains { $0.text == "only once" })
        let again = try XCTUnwrap(store.notice)
        await again.load()
        XCTAssertEqual(again.state, .on)
        XCTAssertEqual(again.settings.followed.map(\.name), ["Sam", "Mia"])
        store.leaveDemo()
    }

    // MARK: Coming and going

    func testThereIsNoDemoBesideASavedServer() async throws {
        network.reply("POST", "pair", 200, Fixtures.pairResponse(token: "t"))
        let store = makeStore()
        try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "phone")
        let model = try XCTUnwrap(store.model)
        store.enterDemo(language: "en")
        XCTAssertFalse(store.isDemo)
        XCTAssertIdentical(store.model, model)
    }

    func testJoiningLeavesTheDemoAndCarriesNothingOver() async throws {
        network.reply("POST", "pair", 200, Fixtures.pairResponse(token: "t"))
        let store = makeStore()
        let demo = try await enter(store)
        demo.draft = "said in the demo"
        await demo.send()
        await waitFor("the echo") { demo.events.count == 7 }

        store.pairing = PairPrefill()
        try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "phone")

        XCTAssertFalse(store.isDemo)
        XCTAssertNil(store.pairing)
        let model = try XCTUnwrap(store.model)
        XCTAssertEqual(model.server.id.uuidString.lowercased(), Fixtures.serverID)
        XCTAssertTrue(model.events.isEmpty)
        XCTAssertTrue(model.outbox !== demo.outbox)
        XCTAssertEqual(store.servers.map(\.id), [model.server.id])
        XCTAssertEqual(
            network.requests("POST", "chat").count, 0, "nothing said in the demo is sent")
        model.stop()
    }

    func testClosingThePairingOrFailingItStaysInTheDemo() async throws {
        network.reply("POST", "pair", 410)
        let store = makeStore()
        let demo = try await enter(store)
        store.follow(.pair(base: Fixtures.base, code: "ABCD2345"))
        XCTAssertNotNil(store.pairing)
        do {
            try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "phone")
            XCTFail("the code is refused")
        } catch {}
        store.pairing = nil
        XCTAssertTrue(store.isDemo)
        XCTAssertIdentical(store.model, demo)
        store.leaveDemo()
    }

    func testEnteringForgetsAWaitingPairingForm() {
        let store = makeStore()
        store.pairing = PairPrefill()
        store.enterDemo(language: "en")
        XCTAssertNil(store.pairing)
        store.leaveDemo()
    }

    func testLinksOfNotificationsDoNothingInTheDemo() async throws {
        let store = makeStore()
        let model = try await enter(store)
        let sam = try player("Sam", in: model)
        store.follow(.chat(server: DemoServer.id, player: sam.uuid))
        XCTAssertNil(store.takeLink(for: DemoServer.id))
        store.follow(.feed(server: DemoServer.id))
        XCTAssertNil(store.takeLink(for: DemoServer.id))
        store.leaveDemo()
    }

    // MARK: What is in it

    func testTheDemoStartsWithUnreadNews() async throws {
        let store = makeStore()
        let model = try await enter(store)
        let sam = try player("Sam", in: model)
        XCTAssertEqual(model.server.name, "Demo server")
        XCTAssertEqual(model.server.player.name, "Kai")
        XCTAssertEqual(model.online.map(\.name), ["Alex", "Sam", "Kai"])
        XCTAssertEqual(model.contacts.map(\.player.name), ["Sam", "Alex"])
        XCTAssertEqual(model.events.map(\.type), [.join, .advancement, .death, .chat, .quest, .msg])
        XCTAssertEqual(model.feedUnread, 2)
        XCTAssertEqual(model.unread(from: sam.uuid), 1)
        store.leaveDemo()
    }

    func testTimesCountBackFromNow() async throws {
        let store = makeStore()
        let start = Int64(Date().timeIntervalSince1970 * 1000)
        let model = try await enter(store)
        let ago = model.events.map { Int((Double(start - $0.time) / 60_000).rounded()) }
        XCTAssertEqual(ago, [19, 13, 11, 8, 3, 1])
        store.leaveDemo()
    }

    func testTheDemoSpeaksTheLanguageOfTheApp() async throws {
        let store = makeStore()
        var model = try await enter(store, language: "zh-Hant")
        XCTAssertEqual(model.server.name, "示範伺服器")
        XCTAssertEqual(model.events.last?.text, "你要上線嗎")
        store.leaveDemo()
        model = try await enter(store, language: "en")
        XCTAssertEqual(model.events.last?.text, "Coming online?")
        store.leaveDemo()
    }

    func testHeadsComeFromTheAppAndKaiHasNone() async throws {
        let store = makeStore()
        let model = try await enter(store)
        await waitFor("the skins") { model.skins.count == 2 }
        let heads = store.heads(over: realHeads())
        let alex = try XCTUnwrap(model.skins[try player("Alex", in: model).uuid])
        let sam = try XCTUnwrap(model.skins[try player("Sam", in: model).uuid])
        XCTAssertNotNil(heads.image(for: alex))
        XCTAssertNotNil(heads.image(for: sam))
        XCTAssertNil(model.skins[try player("Kai", in: model).uuid])
        store.leaveDemo()
        let real = realHeads()
        XCTAssertIdentical(store.heads(over: real), real)
    }

    func testAMessageToYourselfIsRefusedAsARealServerDoes() async throws {
        let store = makeStore()
        let model = try await enter(store)
        let client = try XCTUnwrap(store.client(for: model.server))
        do {
            try await client.sendMsg(to: "kai", "me again")
            XCTFail("sent to yourself")
        } catch {
            XCTAssertEqual(error as? APIError, .badRequest)
        }
        XCTAssertEqual(model.events.count, 6)
        store.leaveDemo()
    }

    /// The token was given out for the address that is saved, whatever a caller still holds.
    func testAClientAsksTheSavedAddress() async throws {
        network.reply("POST", "pair", 200, Fixtures.pairResponse(token: "t"))
        let store = makeStore()
        try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "phone")
        var old = try XCTUnwrap(store.servers.first)
        old.address = URL(string: "https://old.invalid")!
        let client = try XCTUnwrap(store.client(for: old))
        XCTAssertEqual(client.mapAddress.host, Fixtures.base.host)
        store.model?.stop()
    }

    // MARK: Map

    func testTheMapListsTheOthersAndYouCanGoToYourself() async throws {
        let store = makeStore()
        let model = try await enter(store)
        let map = try XCTUnwrap(DemoMap.model(for: model, store: store, autoRun: false))
        map.appear()
        await map.tick()
        XCTAssertEqual(map.dock(room: 4).shown.map(\.player.name), ["Sam", "Alex"])
        XCTAssertTrue(map.selfOnMap)
        map.discard()
        store.leaveDemo()
    }

    func testSamWalksAndTheOthersStand() {
        XCTAssertEqual(DemoMap.place("Sam", step: 0).x, 250, accuracy: 0.001)
        XCTAssertEqual(DemoMap.place("Sam", step: 0).y, 246, accuracy: 0.001)
        XCTAssertEqual(DemoMap.place("Sam", step: 6).x, 250 + 16 * sin(1), accuracy: 0.001)
        XCTAssertEqual(DemoMap.place("Sam", step: 8).y, 246 + 8 * sin(1), accuracy: 0.001)
        XCTAssertEqual(DemoMap.place("Alex", step: 6).x, 306)
        XCTAssertEqual(DemoMap.place("Alex", step: 6).y, 214)
        XCTAssertEqual(DemoMap.place("Kai", step: 6).x, 212)
        XCTAssertEqual(DemoMap.place("Kai", step: 6).y, 300)
    }

    func testTheCameraStaysOnTheIsland() {
        var camera = DemoCamera()
        XCTAssertEqual(camera.x, 250)
        XCTAssertEqual(camera.y, 246)
        XCTAssertEqual(camera.scale, 2.4)
        camera.drag(x: -24, y: 48)
        XCTAssertEqual(camera.x, 260, accuracy: 0.001)
        XCTAssertEqual(camera.y, 226, accuracy: 0.001)
        camera.drag(x: 100_000, y: 100_000)
        XCTAssertEqual(camera.x, 20)
        XCTAssertEqual(camera.y, 20)
        camera.drag(x: -100_000, y: -100_000)
        XCTAssertEqual(camera.x, 492)
        XCTAssertEqual(camera.y, 492)
        camera.zoom(to: 100)
        XCTAssertEqual(camera.scale, 9)
        camera.zoom(to: 0.1)
        XCTAssertEqual(camera.scale, 1.5)
    }

    func testTheCameraGoesAlongUntilDragged() {
        let web = DemoMapWeb()
        var reports: [MapReport] = []
        web.report = { reports.append($0) }
        web.open(URL(string: "https://demo.invalid/map/")!, cookie: "")
        XCTAssertEqual(reports, [.ready])
        let alex = DemoServer.player("Alex")
        web.run(.follow(player: alex.uuid, map: DemoMap.id))
        XCTAssertEqual(web.camera.x, 306)
        web.run(.follow(player: DemoServer.player("Sam").uuid, map: DemoMap.id))
        web.walk()
        XCTAssertEqual(web.camera.x, DemoMap.place("Sam", step: 1).x, accuracy: 0.001)
        web.drag(x: 24, y: 0)
        XCTAssertEqual(reports, [.ready, .unfollowed])
        let held = web.camera.x
        web.walk()
        XCTAssertEqual(web.camera.x, held)
        web.drag(x: 24, y: 0)
        XCTAssertEqual(reports.last, .dragged)
        web.run(.show(map: DemoMap.id, at: MapPoint(x: 212, y: 64, z: 300)))
        XCTAssertEqual(web.camera.x, 212)
        XCTAssertEqual(web.camera.y, 300)
    }

    // MARK: Fingers

    private let touched = Date(timeIntervalSinceReferenceDate: 0)

    private func moved(_ x: Double) -> CGSize { CGSize(width: x, height: 0) }

    func testADragMovesOnceItIsNotAZoom() {
        var fingers = DemoFingers()
        XCTAssertNil(fingers.dragged(to: moved(6), at: touched))
        XCTAssertNil(fingers.dragged(to: moved(9), at: touched + 0.05))
        XCTAssertEqual(fingers.dragged(to: moved(30), at: touched + 0.2), moved(30), "nothing is lost")
        XCTAssertEqual(fingers.dragged(to: moved(40), at: touched + 0.25), moved(10))
        XCTAssertEqual(fingers.dragEnded(at: moved(44)), moved(4))
    }

    func testAShortFlickStillMoves() {
        var fingers = DemoFingers()
        XCTAssertNil(fingers.dragged(to: moved(20), at: touched))
        XCTAssertEqual(fingers.dragEnded(at: moved(50)), moved(50))
    }

    func testTwoFingersThatStartAsADragDoNotDrag() {
        var fingers = DemoFingers()
        XCTAssertNil(fingers.dragged(to: moved(6), at: touched))
        XCTAssertEqual(fingers.pinched(by: 1.5, from: 2), 3)
        XCTAssertEqual(fingers.pinched(by: 2, from: 3), 4, "from the zoom the fingers began with")
        XCTAssertNil(fingers.dragged(to: moved(30), at: touched + 0.3))
        fingers.pinchOver()
        // The finger left on the screen after the zoom does not drag either.
        XCTAssertNil(fingers.dragged(to: moved(60), at: touched + 0.6))
        XCTAssertNil(fingers.dragEnded(at: moved(60)))
    }

    /// The first finger may rest while the zoom happens, so the drag hears nothing during it.
    func testADragThatWasSilentDuringTheZoomStaysDead() {
        var fingers = DemoFingers()
        XCTAssertNil(fingers.dragged(to: moved(6), at: touched))
        _ = fingers.pinched(by: 1.5, from: 2)
        fingers.pinchOver()
        XCTAssertNil(fingers.dragged(to: moved(40), at: touched + 0.5))
        XCTAssertNil(fingers.dragEnded(at: moved(40)))
    }

    func testADragThatBeginsDuringAZoomDoesNotDrag() {
        var fingers = DemoFingers()
        _ = fingers.pinched(by: 1.1, from: 2)
        XCTAssertNil(fingers.dragged(to: moved(30), at: touched))
        fingers.pinchOver()
        XCTAssertNil(fingers.dragged(to: moved(60), at: touched + 0.5))
    }

    /// The system takes a gesture away without saying that it ended.
    func testAGestureTakenAwayLeavesNothingBehind() {
        var fingers = DemoFingers()
        _ = fingers.pinched(by: 2, from: 2)
        XCTAssertNil(fingers.dragged(to: moved(6), at: touched))
        fingers.pinchOver()
        fingers.dragOver()
        XCTAssertEqual(fingers, DemoFingers())
        XCTAssertNil(fingers.dragged(to: moved(6), at: touched + 1))
        XCTAssertEqual(fingers.dragged(to: moved(20), at: touched + 1.2), moved(20))
        XCTAssertEqual(fingers.pinched(by: 2, from: 5), 10)
    }

    // MARK: Quests

    func testThreeChaptersWithTheirStates() {
        XCTAssertEqual(DemoQuests.chapters.map { $0.name.zh }, ["起步", "機器", "遠行"])
        XCTAssertEqual(DemoQuests.chapters.map { $0.name.en }, ["First steps", "Machines", "Journeys"])
        XCTAssertEqual(DemoQuests.chapters.map { $0.quests.count }, [6, 6, 6])
        XCTAssertEqual(DemoQuests.chapters.map(\.done), [3, 1, 0])
        XCTAssertEqual(
            (0..<6).map { DemoQuests.chapters[0].state($0) },
            [.done, .done, .done, .now, .later, .later])
        XCTAssertEqual(
            (0..<6).map { DemoQuests.chapters[2].state($0) },
            [.now, .later, .later, .later, .later, .later])
        XCTAssertEqual(DemoQuests.chapters[0].quests[2].zh, "第一台機器")
    }

    func testTheNotesZigZagDownTheBoard() {
        let small = DemoQuests.Board(width: 390, large: false)
        XCTAssertEqual(small.note.width, 140)
        XCTAssertEqual(small.note.height, 108)
        XCTAssertEqual((0..<3).map { small.spot($0).x }, [16, 234, 16])
        XCTAssertEqual((0..<3).map { small.spot($0).y }, [20, 142, 264])
        XCTAssertEqual(small.height, 20 + 5 * 122 + 108 + 40)
        let large = DemoQuests.Board(width: 390, large: true)
        XCTAssertEqual(large.note.width, 172)
        XCTAssertEqual(large.spot(1).x, 202)
        XCTAssertEqual(large.spot(1).y, 174)
    }
}
