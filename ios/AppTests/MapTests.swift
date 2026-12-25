import Foundation
import Observation
import WaypostKit
import XCTest

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import Waypost

// MARK: - Names

final class MapNamesTests: XCTestCase {
    /// The names two real servers give their maps, BlueMap 5.3 and 5.12.
    private let atm = [
        "overworld", "ae2:spatial_storage", "aether:the_aether", "allthemodium:mining",
        "allthemodium:the_beyond", "allthemodium:the_other", "cobblemonraiddens:raid_dimension",
        "compactmachines:compact_world", "deeperdarker:otherside", "eternal_starlight:starlight",
        "legendarymonuments:distortion_world", "legendarymonuments:hall_of_origin_world",
        "legendarymonuments:reawakening_sanctum", "the_bumblezone:the_bumblezone", "the_end",
        "the_nether", "undergarden:undergarden",
    ]
    private let other = [
        "overworld", "gods_ember:caves", "jerotesvillage:second_round_world", "moon__:moon",
        "pasterdream:aaroncos_arena_world", "pasterdream:dyedream_world",
        "pasterdream:lamp_shadow_world", "pasterdream:wind_journey_world", "the_end", "the_nether",
        "undergarden:undergarden",
    ]

    private func shown(_ names: [String]) -> [MapName] {
        let maps = names.enumerated().map { MapFixtures.map("m\($0.offset)", $0.element) }
        let names = MapNames.show(maps)
        return maps.map { names[$0.id]! }
    }

    func testTheMapsOfTheFirstServer() {
        XCTAssertEqual(
            shown(atm.map { "world (\($0))" }),
            [
                .overworld, .other("Spatial Storage"), .other("The Aether"), .other("Mining"),
                .other("The Beyond"), .other("The Other"), .other("Raid Dimension"),
                .other("Compact World"), .other("Otherside"), .other("Starlight"),
                .other("Distortion World"), .other("Hall Of Origin World"),
                .other("Reawakening Sanctum"), .other("The Bumblezone"), .end, .nether,
                .other("Undergarden"),
            ])
    }

    func testTheMapsOfTheSecondServer() {
        XCTAssertEqual(
            shown(other.map { "world (\($0))" }),
            [
                .overworld, .other("Caves"), .other("Second Round World"), .other("Moon"),
                .other("Aaroncos Arena World"), .other("Dyedream World"),
                .other("Lamp Shadow World"), .other("Wind Journey World"), .end, .nether,
                .other("Undergarden"),
            ])
    }

    func testNamesThatComeOutTheSameStayAsTheyWere() {
        XCTAssertEqual(
            shown(["world (a:mining)", "world (b:mining)", "world (overworld)"]),
            [.other("world (a:mining)"), .other("world (b:mining)"), .overworld])
        XCTAssertEqual(
            shown(["world (overworld)", "resource (overworld)"]),
            [.other("world (overworld)"), .other("resource (overworld)")])
    }

    func testANameOfTheOwnersOwnStays() {
        let own = ["Spawn (old)", "主城", "Survival", "world ()", "(the_end)", "a (b:c) d"]
        XCTAssertEqual(shown(own), own.map(MapName.other))
    }
}

// MARK: - What the web page is told and tells

final class MapAddressTests: XCTestCase {
    private let address = MapAddress(URL(string: "https://mons.example.com:8443/waypost/map/")!)

    private func allows(_ url: String) -> Bool { address.allows(URL(string: url)!) }

    func testOnlyTheMapOfThisServerOpens() {
        XCTAssertTrue(allows("https://mons.example.com:8443/waypost/map/"))
        XCTAssertTrue(allows("https://MONS.example.com:8443/waypost/map/#world"))
        XCTAssertTrue(allows("https://mons.example.com:8443/waypost/map/index.html?x=1"))
        for url in [
            "https://example.org/waypost/map/", "http://mons.example.com:8443/waypost/map/",
            "https://mons.example.com/waypost/map/", "https://mons.example.com:8443/waypost/api/v1/status",
            "https://mons.example.com:8443/waypost/map/../api/v1/status",
            "https://mons.example.com:8443/waypost/map/%2e%2e/api", "https://mons.example.com:8443/waypost/mapx/",
            "https://mons.example.com.evil.test:8443/waypost/map/", "tel:123", "about:blank",
            "https://user@mons.example.com:8443/waypost/map/",
        ] {
            XCTAssertFalse(allows(url), url)
        }
    }

    func testTheDefaultPortIsTheSameWrittenOrNot() {
        let plain = MapAddress(URL(string: "https://a.example/map/")!)
        XCTAssertTrue(plain.allows(URL(string: "https://a.example:443/map/")!))
    }

    func testTheCookieIsForTheMapOfThisServerAlone() {
        XCTAssertEqual(
            address.setCookie("q83vEjRWeJA_-", maxAge: 3600),
            "waypost_map=q83vEjRWeJA_-; Path=/waypost/map/; Max-Age=3600; Secure; HttpOnly; SameSite=Strict")
    }

    func testAValueThatCouldAddToTheCookieIsRefused() {
        for value in ["", "a; Domain=example.org", "a\r\nb", "a b", "a,b=c"] {
            XCTAssertNil(address.setCookie(value, maxAge: 3600), value)
        }
    }

    func testTheStartAddressNamesTheMapAndThePlace() {
        XCTAssertEqual(
            address.start(map: "world_the_end", at: MapPoint(x: 5.5, y: 64, z: -9)).absoluteString,
            "https://mons.example.com:8443/waypost/map/#world_the_end:5.5:64.0:-9.0:250:0:0:0:0:perspective")
        XCTAssertEqual(
            address.start(map: "world", at: nil).absoluteString,
            "https://mons.example.com:8443/waypost/map/#world")
    }

    func testAnOddMapIdStaysInTheFragment() {
        let url = address.start(map: "a\"</script>:b", at: nil)
        XCTAssertTrue(url.absoluteString.hasSuffix("/waypost/map/#a%22%3C%2Fscript%3E%3Ab"), url.absoluteString)
        XCTAssertTrue(address.allows(url))
    }
}

final class MapMessageTests: XCTestCase {
    func testValuesTravelAsArgumentsAndNeverAsCode() {
        let odd = "a'\"</script>;alert(1)//"
        let plain = MapAction.show(map: "world", at: MapPoint(x: 1, y: 2, z: 3)).script
        let call = MapAction.show(map: odd, at: MapPoint(x: 1, y: 2, z: 3)).script
        XCTAssertEqual(call.body, plain.body)
        XCTAssertFalse(call.body.contains("alert"))
        XCTAssertEqual(call.arguments["map"] as? String, odd)
        XCTAssertEqual(call.arguments["x"] as? Double, 1)

        let player = MapFixtures.sam.uuid
        let follow = MapAction.follow(player: player, map: odd).script
        XCTAssertFalse(follow.body.contains(odd))
        XCTAssertEqual(follow.arguments["uuid"] as? String, player.uuidString.lowercased())
        XCTAssertNil(MapAction.show(map: "world", at: nil).script.arguments["x"])
        XCTAssertTrue(MapAction.unfollow.script.arguments.isEmpty)
    }

    func testOnlyKnownMessagesOfThePageAreTaken() {
        for (name, report) in [
            ("ready", MapReport.ready), ("unauthorized", .unauthorized), ("dragged", .dragged),
            ("unfollowed", .unfollowed),
        ] {
            XCTAssertEqual(MapReport(message: name), report)
        }
        for body: Any in ["failed", "terminated", "", "READY", 1, ["ready"], ["type": "ready"]] {
            XCTAssertNil(MapReport(message: body), "\(body)")
        }
    }
}

// MARK: - The model

@MainActor
final class MapModelTests: XCTestCase {
    private let alex = MapFixtures.alex, sam = MapFixtures.sam, kai = MapFixtures.kai
    private let me = MapFixtures.me
    private var server = FakeMapServer()
    private var web = FakeWeb()
    private var clock = FakeClock()
    private var online: [Player] = []
    private var memory: String?

    private func model(
        me place: String? = "world", sam samPlace: String? = "world",
        alex alexPlace: String? = "world_the_nether"
    ) -> MapModel {
        online = [alex, sam, me]
        server.place(me, place)
        server.place(sam, samPlace)
        server.place(alex, alexPlace)
        let client = APIClient(
            baseURL: URL(string: "https://a.example")!, token: "t", transport: server)
        return MapModel(
            me: me, client: client, online: { [unowned self] in online }, web: web,
            remembered: (get: { [unowned self] in memory }, set: { [unowned self] in memory = $0 }),
            now: { [unowned self] in clock.now }, autoRun: false)
    }

    private func opened(_ model: MapModel) async -> MapModel {
        model.appear()
        await model.tick()
        model.report(.ready)
        return model
    }

    private func pass(_ seconds: TimeInterval, _ model: MapModel) async {
        clock.now += seconds
        await model.tick()
    }

    // MARK: Which map comes first

    func testYourOwnMapComesFirst() async {
        memory = "world_the_end"
        let model = await opened(model(me: "world_the_nether"))
        XCTAssertEqual(model.mapID, "world_the_nether")
        XCTAssertEqual(web.opened.count, 1)
        XCTAssertTrue(web.opened[0].url.contains("#world_the_nether:10.0:64.0:20.0:250:"))
    }

    func testThenTheLastOneLookedAt() async {
        memory = "world_the_end"
        let model = await opened(model(me: nil))
        XCTAssertEqual(model.mapID, "world_the_end")
    }

    func testThenTheOverworldWhereverItIsListed() async {
        memory = "gone"
        let model = await opened(model(me: nil))
        XCTAssertEqual(model.mapID, "world")
    }

    func testThenTheFirstOfTheList() async {
        server.maps = [("b", "world (the_end)"), ("a", "world (the_nether)")]
        let model = await opened(model(me: nil, sam: nil, alex: nil))
        XCTAssertEqual(model.mapID, "b")
        XCTAssertTrue(web.opened[0].url.hasSuffix("#b"))
    }

    // MARK: Following

    func testOneTapLooksTwoFollowThreeStop() async {
        let model = await opened(model())
        model.tap(sam)
        XCTAssertEqual(model.selected, sam.uuid)
        XCTAssertFalse(model.following)
        XCTAssertEqual(web.actions, [.show(map: "world", at: FakeMapServer.point)])

        model.tap(sam)
        XCTAssertTrue(model.following)
        XCTAssertEqual(web.actions.last, .follow(player: sam.uuid, map: "world"))
        XCTAssertEqual(model.tracked, sam)

        model.tap(sam)
        XCTAssertNil(model.selected)
        XCTAssertFalse(model.following)
        XCTAssertEqual(web.actions.suffix(2), [.unfollow, .show(map: "world", at: FakeMapServer.point)])
    }

    func testAnotherPlayerStartsOver() async {
        let model = await opened(model())
        model.tap(sam)
        model.tap(sam)
        model.tap(alex)
        XCTAssertEqual(model.selected, alex.uuid)
        XCTAssertFalse(model.following)
        XCTAssertEqual(model.mapID, "world_the_nether")
        XCTAssertEqual(memory, "world_the_nether")
        XCTAssertEqual(web.actions.suffix(2), [.unfollow, .show(map: "world_the_nether", at: FakeMapServer.point)])
    }

    func testTheMapGoesAlongWithWhoIsFollowed() async {
        let model = await opened(model())
        model.tap(sam)
        model.tap(sam)
        server.place(sam, "world_the_end")
        await pass(2, model)
        XCTAssertEqual(model.mapID, "world_the_end")
        XCTAssertTrue(model.following)
        XCTAssertEqual(web.actions.last, .follow(player: sam.uuid, map: "world_the_end"))
    }

    func testWhoLeavesIsNoLongerFollowed() async {
        let model = await opened(model())
        model.tap(sam)
        model.tap(sam)
        server.place(sam, nil)
        online = [alex, me]
        await pass(2, model)
        XCTAssertNil(model.selected)
        XCTAssertFalse(model.following)
        XCTAssertNil(model.lost)
        XCTAssertEqual(web.actions.last, .unfollow)
    }

    func testWhoVanishesFromTheMapIsSaidToBeNotOnIt() async {
        let model = await opened(model())
        model.tap(sam)
        model.tap(sam)
        server.place(sam, nil)
        await pass(2, model)
        XCTAssertFalse(model.following)
        XCTAssertEqual(model.lost, sam)
        XCTAssertNil(model.tracked)
        XCTAssertEqual(web.actions.last, .unfollow)
    }

    func testATapOnWhoIsNotOnTheMapOnlySaysSo() async {
        let model = await opened(model(alex: nil))
        model.tap(alex)
        XCTAssertEqual(model.lost, alex)
        XCTAssertEqual(web.actions, [])
        XCTAssertEqual(model.mapID, "world")
        model.tap(alex)
        XCTAssertNil(model.lost)
    }

    func testDraggingDropsTheChoiceButAFollowOnlyWhenThePageSaysSo() async {
        let model = await opened(model())
        model.tap(sam)
        model.report(.dragged)
        XCTAssertNil(model.selected)

        model.tap(sam)
        model.tap(sam)
        model.report(.dragged)
        XCTAssertTrue(model.following)
        model.report(.unfollowed)
        XCTAssertFalse(model.following)
        XCTAssertNil(model.selected)
    }

    func testGoingToYourselfAndToAnotherMapStopsFollowing() async {
        let model = await opened(model())
        model.tap(alex)
        model.tap(alex)
        model.goSelf()
        XCTAssertNil(model.selected)
        XCTAssertEqual(model.mapID, "world")
        XCTAssertEqual(web.actions.suffix(2), [.unfollow, .show(map: "world", at: FakeMapServer.point)])

        model.pick(map: "world_the_end")
        XCTAssertEqual(model.mapID, "world_the_end")
        XCTAssertEqual(web.actions.last, .show(map: "world_the_end", at: nil))
    }

    func testFindingFromTheListNeverStartsAFollow() async {
        let model = await opened(model())
        model.find(sam)
        model.find(sam)
        XCTAssertEqual(model.selected, sam.uuid)
        XCTAssertFalse(model.following)
        XCTAssertEqual(web.actions, Array(repeating: .show(map: "world", at: FakeMapServer.point), count: 2))

        model.tap(sam)
        model.find(sam)
        XCTAssertTrue(model.following)
        XCTAssertEqual(web.actions.count, 3)

        model.find(alex)
        XCTAssertFalse(model.following)
        XCTAssertEqual(model.selected, alex.uuid)
        XCTAssertEqual(model.mapID, "world_the_nether")
    }

    // MARK: Who is shown

    func testTheRowHasNoYouAndKeepsTheFollowedFirst() async {
        server.followed = [sam]
        let model = await opened(model())
        XCTAssertEqual(model.dock(room: 4).shown.map(\.player), [sam, alex])
        XCTAssertEqual(model.dock(room: 4).more, 0)
        XCTAssertEqual(model.dock(room: 4).shown.map(\.away), [false, true])
    }

    func testMorePlayersThanRoomAreCountedAndTheChosenStaysInSight() async {
        let model = await opened(model())
        let extra = (1...4).map { MapFixtures.player($0 + 20, "P\($0)") }
        online += extra
        extra.forEach { server.place($0, "world") }
        await pass(2, model)
        XCTAssertEqual(model.dock(room: 4).shown.map(\.player), [alex, sam, extra[0]])
        XCTAssertEqual(model.dock(room: 4).more, 3)
        model.tap(extra[3])
        XCTAssertEqual(model.dock(room: 4).shown.map(\.player), [alex, sam, extra[3]])
        XCTAssertEqual(model.dock(room: 3).shown.map(\.player), [alex, extra[3]])
        XCTAssertEqual(model.dock(room: 3).more, 4)
    }

    func testWhoIsOnlineButNotOnTheMapIsInTheRowWithoutAMap() async {
        let model = await opened(model(alex: nil))
        let pin = model.dock(room: 4).shown.first { $0.player == alex }
        XCTAssertEqual(pin?.lost, true)
        XCTAssertEqual(model.groups.map(\.mapID), ["world", nil])
        XCTAssertEqual(model.groups.map { $0.pins.map(\.player) }, [[sam], [alex]])
    }

    func testMapsWithPlayersComeFirstAndShowWho() async {
        let model = await opened(model())
        XCTAssertEqual(model.choices.map(\.id), ["world_the_nether", "world", "world_the_end"])
        XCTAssertEqual(model.choices.map(\.who), [[alex], [sam, me], []])
        XCTAssertEqual(model.choices.map(\.current), [false, true, false])
        XCTAssertEqual(model.mapName, .overworld)
    }

    func testNobodyAtAll() async {
        let model = await opened(model(me: nil, sam: nil, alex: nil))
        online = []
        await pass(2, model)
        XCTAssertTrue(model.nobody)
        XCTAssertFalse(model.selfOnMap)
        XCTAssertTrue(model.dock(room: 4).shown.isEmpty)
    }

    // MARK: Loading and trouble

    func testLoadingUntilThePageSaysItIsReady() async {
        let model = model()
        model.appear()
        XCTAssertEqual(model.status, .loading)
        await model.tick()
        XCTAssertEqual(model.status, .loading)
        model.report(.ready)
        XCTAssertEqual(model.status, .ready)
    }

    func testAPageNotReadyAfterTwentySecondsFails() async {
        let model = model()
        model.appear()
        await model.tick()
        await pass(19, model)
        XCTAssertEqual(model.status, .loading)
        await pass(1, model)
        XCTAssertEqual(model.status, .failed)
        XCTAssertEqual(web.closes, 1)

        model.retry()
        XCTAssertEqual(model.status, .loading)
        await model.tick()
        XCTAssertEqual(web.opened.count, 2)
    }

    func testAServerWithoutAMapIsAskedAgainEveryThirtySeconds() async {
        server.mapStatus = 404
        let model = model()
        model.appear()
        await model.tick()
        XCTAssertEqual(model.status, .noMap)
        XCTAssertEqual(web.opened.count, 0)
        await pass(29, model)
        XCTAssertEqual(server.count("GET", "map"), 1)
        server.mapStatus = 200
        await pass(1, model)
        XCTAssertEqual(server.count("GET", "map"), 2)
        XCTAssertEqual(model.status, .loading)
        XCTAssertEqual(web.opened.count, 1)
    }

    func testAMapThatGoesAwayClosesThePage() async {
        let model = await opened(model())
        server.mapStatus = 404
        await pass(2, model)
        XCTAssertEqual(model.status, .noMap)
        XCTAssertEqual(web.closes, 1)
    }

    func testAServerThatCannotBeReachedFailsAtFirstAndIsForgivenLater() async {
        server.mapStatus = 500
        let failing = model()
        failing.appear()
        await failing.tick()
        XCTAssertEqual(failing.status, .failed)

        server.mapStatus = 200
        web = FakeWeb()
        let model = await opened(self.model())
        server.mapStatus = 500
        await pass(2, model)
        XCTAssertEqual(model.status, .ready)
    }

    func testAskedEveryTwoSecondsOnlyWhileSeenAndInFront() async {
        let model = await opened(model())
        XCTAssertEqual(server.count("GET", "map"), 1)
        await pass(1, model)
        XCTAssertEqual(server.count("GET", "map"), 1)
        await pass(1, model)
        XCTAssertEqual(server.count("GET", "map"), 2)

        model.disappear()
        await pass(10, model)
        XCTAssertEqual(server.count("GET", "map"), 2)
    }

    func testThePageIsKeptForFiveMinutesAway() async {
        let model = await opened(model())
        model.disappear()
        await pass(299, model)
        XCTAssertEqual(web.closes, 0)
        model.appear()
        XCTAssertEqual(model.status, .ready)
        model.disappear()
        await pass(299, model)
        XCTAssertEqual(web.closes, 0)
        await pass(1, model)
        XCTAssertEqual(web.closes, 1)
        model.appear()
        await model.tick()
        XCTAssertEqual(web.opened.count, 2)
    }

    func testTheBackgroundClosesThePageAtOnce() async {
        let model = await opened(model())
        model.background()
        XCTAssertEqual(web.closes, 1)
        await pass(10, model)
        XCTAssertEqual(web.opened.count, 1)
        model.foreground()
        await model.tick()
        XCTAssertEqual(web.opened.count, 2)
    }

    func testAnotherServerThrowsThePageAway() async {
        let model = await opened(model())
        model.discard()
        XCTAssertEqual(web.closes, 1)
        model.appear()
        await model.tick()
        XCTAssertEqual(web.opened.count, 1)
    }

    // MARK: Asked before the page is ready

    private func loading() async -> MapModel {
        let model = model()
        model.appear()
        await model.tick()
        return model
    }

    /// BlueMap 5.3 reads no map from an address without a place and opens its first one.
    func testAMapOpenedWithoutAPlaceIsAskedForOnceReady() async {
        _ = await opened(model(me: nil, sam: nil, alex: nil))
        XCTAssertEqual(web.actions, [.show(map: "world", at: nil)])
    }

    func testNothingIsSentToAPageNobodyAskedAnythingOf() async {
        let model = await loading()
        model.report(.ready)
        XCTAssertEqual(web.actions, [])
    }

    func testAMapPickedWhileLoadingIsShownOnceReady() async {
        let model = await loading()
        model.pick(map: "world_the_nether")
        model.pick(map: "world_the_end")
        XCTAssertEqual(web.actions, [])
        model.report(.ready)
        XCTAssertEqual(model.mapID, "world_the_end")
        XCTAssertEqual(web.actions, [.show(map: "world_the_end", at: nil)])
    }

    func testAPlayerTappedWhileLoadingIsFollowedOnceReady() async {
        let model = await loading()
        model.tap(alex)
        model.tap(alex)
        XCTAssertEqual(web.actions, [])
        model.report(.ready)
        XCTAssertEqual(web.actions, [.follow(player: alex.uuid, map: "world_the_nether")])
    }

    func testGoingToYourselfWhileLoadingIsShownOnceReady() async {
        let model = await loading()
        model.pick(map: "world_the_end")
        model.goSelf()
        model.report(.ready)
        XCTAssertEqual(web.actions, [.show(map: "world", at: FakeMapServer.point)])
    }

    func testAFollowEndedWhileLoadingLeavesItsMapOnScreen() async {
        server.place(kai, nil)
        let model = await loading()
        online.append(kai)
        model.tap(alex)
        model.tap(alex)
        model.tap(kai)
        model.report(.ready)
        XCTAssertFalse(model.following)
        XCTAssertEqual(web.actions, [.show(map: "world_the_nether", at: FakeMapServer.point)])
    }

    func testAMapPickedBeforeThePageIsOpenedAgainIsTheOneOpened() async {
        let model = await opened(model())
        model.report(.unauthorized)
        model.pick(map: "world_the_end")
        await model.tick()
        XCTAssertTrue(web.opened[1].url.hasSuffix("#world_the_end"), web.opened[1].url)
        model.report(.ready)
        XCTAssertEqual(model.mapID, "world_the_end")
        XCTAssertEqual(web.actions, [.show(map: "world_the_end", at: nil)])
    }

    func testAPickedMapThatIsGoneWhenThePageReopensIsForgotten() async {
        let model = await opened(model(me: nil))
        model.report(.unauthorized)
        model.pick(map: "world_the_end")
        server.maps.removeAll { $0.0 == "world_the_end" }
        let before = web.actions.count
        await model.tick()
        model.report(.ready)
        XCTAssertEqual(model.mapID, "world")
        XCTAssertTrue(web.opened[1].url.hasSuffix("#world"), web.opened[1].url)
        XCTAssertEqual(Array(web.actions.dropFirst(before)), [.show(map: "world", at: nil)])
    }

    func testAFollowToAMapThatIsGoneIsForgottenToo() async {
        let model = await opened(model())
        model.report(.unauthorized)
        model.tap(alex)
        model.tap(alex)
        server.maps.removeAll { $0.0 == "world_the_nether" }
        server.place(alex, nil)
        await model.tick()
        model.report(.ready)
        XCTAssertFalse(model.following)
        XCTAssertNil(model.selected)
        XCTAssertEqual(web.actions, [])
    }

    func testTheBackgroundForgetsWhatWasAskedWhileLoading() async {
        let model = await loading()
        model.pick(map: "world_the_end")
        model.background()
        model.foreground()
        await model.tick()
        model.report(.ready)
        XCTAssertEqual(web.actions, [])
    }

    func testReadyTwiceSendsWhatWasAskedOnce() async {
        let model = await loading()
        model.pick(map: "world_the_end")
        model.report(.ready)
        model.report(.ready)
        XCTAssertEqual(web.actions, [.show(map: "world_the_end", at: nil)])
    }

    func testTimeAwayDoesNotCountAgainstLoading() async {
        let model = await loading()
        await pass(3, model)
        model.disappear()
        await pass(30, model)
        model.appear()
        await model.tick()
        XCTAssertEqual(model.status, .loading)
        await pass(20, model)
        XCTAssertEqual(model.status, .failed)
    }

    func testAnAnswerThatComesInTheBackgroundOpensNothing() async {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        server.gate = gate
        let model = model()
        model.appear()
        let tick = Task { await model.tick() }
        while server.count("GET", "map") == 0 { await Task.yield() }
        model.background()
        open.finish()
        await tick.value
        XCTAssertEqual(web.opened.count, 0)
    }

    // MARK: The cookie

    func testTheCookieIsRenewedBeforeItRunsOut() async {
        let model = await opened(model())
        XCTAssertEqual(web.opened[0].cookie.hasPrefix("waypost_map=cookie1; Path=/map/; Max-Age=3600"), true)
        await pass(3539, model)
        XCTAssertEqual(web.renewed, [])
        await pass(1, model)
        XCTAssertEqual(web.renewed.count, 1)
        XCTAssertTrue(web.renewed[0].hasPrefix("waypost_map=cookie2;"))
        XCTAssertEqual(web.opened.count, 1)
    }

    func testARefusedCookieIsChangedOnceAndThenItIsAFailure() async {
        let model = await opened(model())
        model.report(.unauthorized)
        XCTAssertEqual(model.status, .loading)
        await model.tick()
        XCTAssertEqual(web.opened.count, 2)
        XCTAssertTrue(web.opened[1].cookie.hasPrefix("waypost_map=cookie2;"))
        model.report(.unauthorized)
        XCTAssertEqual(model.status, .failed)
    }

    func testAChangedCookieThatWorksMayBeRefusedAgainMuchLater() async {
        let model = await opened(model())
        model.report(.unauthorized)
        await model.tick()
        model.report(.ready)
        model.report(.unauthorized)
        XCTAssertEqual(model.status, .loading)
    }

    func testAPageTheSystemClosedComesBackOnceAMinute() async {
        let model = await opened(model())
        model.report(.terminated)
        await model.tick()
        XCTAssertEqual(web.opened.count, 2)
        model.report(.ready)
        clock.now += 61
        model.report(.terminated)
        await model.tick()
        XCTAssertEqual(web.opened.count, 3)
        model.report(.ready)
        clock.now += 30
        model.report(.terminated)
        XCTAssertEqual(model.status, .failed)
    }

    func testReportsOfAClosedPageAreIgnored() async {
        let model = await opened(model())
        model.background()
        model.report(.ready)
        XCTAssertEqual(model.status, .loading)
    }
}

// MARK: - Which model is kept

@MainActor
final class MapKeeperTests: XCTestCase {
    @MainActor @Observable
    final class Shown {
        var server: AnyObject? = NSObject()
    }

    func testTheSameServerKeepsItsPageAndAnotherDropsItAtOnce() async throws {
        let shown = Shown()
        let keeper = MapKeeper()
        var made: [MapModel] = []
        let web = FakeWeb()
        func model() -> MapModel {
            keeper.model(for: shown.server!, current: { shown.server }) {
                let model = MapModel(
                    me: MapFixtures.me,
                    client: APIClient(
                        baseURL: URL(string: "https://a.example")!, token: "t", transport: FakeMapServer()),
                    online: { [] }, web: web, remembered: (get: { nil }, set: { _ in }), autoRun: false)
                made.append(model)
                return model
            }
        }
        let first = model()
        XCTAssertTrue(model() === first)
        XCTAssertEqual(web.closes, 0)
        shown.server = NSObject()
        for _ in 0..<100 where web.closes == 0 { await Task.yield() }
        XCTAssertEqual(web.closes, 1)
        let second = model()
        XCTAssertFalse(second === first)

        // The new tab can be drawn before the keeper has heard of the change.
        shown.server = NSObject()
        XCTAssertFalse(model() === second)
        XCTAssertEqual(web.closes, 2)
    }
}

// MARK: - Fakes

enum MapFixtures {
    static let alex = player(1, "Alex")
    static let sam = player(2, "Sam")
    static let kai = player(3, "Kai")
    static let me = player(4, "Robin")

    static func player(_ number: Int, _ name: String) -> Player {
        let uuid = String(format: "00000000-0000-0000-0000-%012d", number)
        return try! JSONDecoder().decode(
            Player.self, from: Data(#"{"uuid":"\#(uuid)","name":"\#(name)"}"#.utf8))
    }

    static func map(_ id: String, _ name: String) -> ServerMap {
        let data = try! JSONEncoder().encode(["id": id, "name": name])
        return try! JSONDecoder().decode(ServerMap.self, from: data)
    }
}

final class FakeClock {
    var now = Date(timeIntervalSince1970: 1_000_000)
}

final class FakeMapServer: HTTPTransport, @unchecked Sendable {
    static let point = MapPoint(x: 10, y: 64, z: 20)

    var maps = [
        ("world_the_end", "world (the_end)"), ("world_the_nether", "world (the_nether)"),
        ("world", "world (overworld)"),
    ]
    var mapStatus = 200
    /// Holds answers back until it ends.
    var gate: AsyncStream<Void>?
    var followed: [Player] = []
    private var places: [(player: Player, map: String)] = []
    private var log: [(String, String)] = []
    private var cookies = 0

    func place(_ player: Player, _ map: String?) {
        places.removeAll { $0.player == player }
        if let map { places.append((player, map)) }
    }

    func count(_ method: String, _ path: String) -> Int {
        log.count { $0.0 == method && $0.1 == path }
    }

    func send(_ request: URLRequest) async throws -> HTTPReply {
        let path = request.url!.path.replacingOccurrences(of: "/api/v1/", with: "")
        log.append((request.httpMethod!, path))
        if let gate {
            for await _ in gate {}
        }
        switch path {
        case "map":
            if mapStatus == 404 { return HTTPReply(body: Data(#"{"error":"no_map"}"#.utf8), status: 404) }
            let list = maps.map { ["id": $0.0, "name": $0.1] }
            let players: [[String: Any]] = places.map {
                [
                    "uuid": $0.player.uuid.uuidString, "name": $0.player.name, "map": $0.map,
                    "x": 10, "y": 64, "z": 20,
                ]
            }
            return reply(["maps": list, "players": players], status: mapStatus)
        case "map/session":
            cookies += 1
            return reply(["cookie": "cookie\(cookies)", "maxAge": 3600], status: 200)
        case "push":
            let who = followed.map { ["uuid": $0.uuid.uuidString, "name": $0.name] }
            return reply(
                [
                    "methods": ["bark"], "state": "on", "msg": true, "mention": true, "follow": true,
                    "death": false, "advancement": false, "followed": who,
                ], status: 200)
        default:
            return HTTPReply(body: Data(), status: 404)
        }
    }

    private func reply(_ object: [String: Any], status: Int) -> HTTPReply {
        HTTPReply(body: try! JSONSerialization.data(withJSONObject: object), status: status)
    }

    func lines(_ request: URLRequest) async throws -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

@MainActor
final class FakeWeb: MapWeb {
    private(set) var opened: [(url: String, cookie: String)] = []
    private(set) var renewed: [String] = []
    private(set) var actions: [MapAction] = []
    private(set) var closes = 0

    func open(_ url: URL, cookie: String) { opened.append((url.absoluteString, cookie)) }
    func renew(cookie: String) { renewed.append(cookie) }
    func run(_ action: MapAction) { actions.append(action) }
    func close() { closes += 1 }
}
