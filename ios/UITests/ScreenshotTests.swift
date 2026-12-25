import XCTest

final class ScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    // The screens of the design, on its own server and events, so that the two can be compared.

    @MainActor
    func testLightScreens() {
        screens("light")
    }

    @MainActor
    func testDarkScreens() {
        screens("dark", ["-dark"])
    }

    @MainActor
    func testLargeScreens() {
        screens("large", Self.largeText)
    }

    @MainActor
    func testLightStates() {
        states("light")
    }

    @MainActor
    func testDarkStates() {
        states("dark", ["-dark"])
    }

    @MainActor
    func testLargeStates() {
        states("large", Self.largeText)
    }

    /// From a phone without a server into the demo, through all of it and out again. Real buttons
    /// and screens, which the tests of the models do not reach.
    @MainActor
    func testTheWholeDemo() {
        // `-pair` starts a sample with no server.
        let app = launch(["-sample", "-pair"])
        let manual = app.buttons["輸入"].firstMatch
        XCTAssertTrue(manual.waitForExistence(timeout: 20))
        allowCamera()
        shoot(app, "shot-demo-pair-light")
        manual.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        shoot(app, "shot-demo-code-light")
        app.buttons["先看看示範"].firstMatch.tap()

        XCTAssertTrue(element(app, containing: "在線 3").waitForExistence(timeout: 20))
        settle(app)
        shoot(app, "shot-demo-home-light")
        openTab(app, "feed")
        XCTAssertTrue(element(app, containing: "新內容").waitForExistence(timeout: 10))
        settle(app)
        shoot(app, "shot-demo-feed-light")
        openTab(app, "messages")
        let sam = element(app, containing: "Sam")
        XCTAssertTrue(sam.waitForExistence(timeout: 5))
        shoot(app, "shot-demo-pm-light")
        sam.tap()
        XCTAssertTrue(app.buttons["返回"].firstMatch.waitForExistence(timeout: 5))
        settle(app)
        shoot(app, "shot-demo-chat-light")
        app.buttons["返回"].firstMatch.tap()

        openTab(app, "map")
        XCTAssertTrue(app.buttons["回到自己"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["切換伺服器"].exists)
        // Sam walks, so the screen never comes to rest.
        Thread.sleep(forTimeInterval: 1)
        shoot(app, "shot-demo-map-light")
        openTab(app, "quests")
        XCTAssertTrue(element(app, containing: "工作台").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["切換伺服器"].exists)
        settle(app)
        shoot(app, "shot-demo-quest-light")

        app.buttons["離開示範"].firstMatch.tap()
        XCTAssertTrue(app.buttons["先看看示範"].firstMatch.waitForExistence(timeout: 10))
    }

    private static let largeText = [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM",
    ]

    /// The kinds of events that the design has no example of.
    @MainActor
    func testEveryKindOfEvent() {
        let app = launch(["-sample"])
        openTab(app, "feed")
        XCTAssertTrue(element(app, containing: "伺服器關閉").waitForExistence(timeout: 20))
        shoot(app, "shot-timeline-light")
    }

    @MainActor
    func testSwitchingTheAddressAsksFirst() {
        let app = launch(["-sample", "-switch"])
        let pair = app.buttons["配對"].firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 20))
        pair.tap()
        XCTAssertTrue(app.alerts["換成新的網址？"].waitForExistence(timeout: 10))
        settle(app)
        shoot(app, "shot-switch-address-light")
    }

    // `-long` is 60 older chats (rows 1 to 60) before the ten samples (rows 61 to 70).

    @MainActor
    func testNewEventsAreFollowedAtTheBottom() {
        let app = launch(["-sample", "-long", "-live"])
        openTab(app, "feed")
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        let live = row(app, 71)
        XCTAssertTrue(live.waitForExistence(timeout: 20))
        XCTAssertTrue(live.isHittable)
    }

    @MainActor
    func testAReaderFurtherUpIsNotPulledDown() {
        let app = launch(["-sample", "-long", "-live"])
        openTab(app, "feed")
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        app.swipeDown()
        app.swipeDown()
        // Longer than the sample takes to send its event.
        Thread.sleep(forTimeInterval: 10)
        let live = row(app, 71)
        XCTAssertTrue(live.exists)
        XCTAssertFalse(live.isHittable)
    }

    @MainActor
    func testLoadingEarlierKeepsThePlace() {
        let app = launch(["-sample", "-long"])
        openTab(app, "feed")
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        // Row 21 is the oldest of the first page of fifty. Scroll up until the page above arrives.
        let older = row(app, 15)
        for _ in 0..<15 where !older.waitForExistence(timeout: 2) {
            app.swipeDown(velocity: .slow)
        }
        Thread.sleep(forTimeInterval: 2)
        shoot(app, "shot-earlier")
        // The load starts with the top rows of the first page still under the header, so this
        // one is a few below them. Without keeping the place, the new page pushes it off screen.
        let kept = row(app, 23)
        XCTAssertTrue(kept.isHittable, "the view moved")
        XCTAssertLessThan(kept.frame.minY, app.frame.height / 2, "the view moved")
    }

    @MainActor
    private func openTab(_ app: XCUIApplication, _ name: String) {
        let tab = app.buttons["tab-\(name)"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20))
        tab.tap()
    }

    /// Rows are found by identifier: matching on the label asks the app about every row one by
    /// one, which takes longer than the test allows with this many.
    @MainActor
    private func row(_ app: XCUIApplication, _ seq: Int) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "row-\(seq)").firstMatch
    }

    @MainActor
    private func screens(_ suffix: String, _ extra: [String] = []) {
        let design = ["-sample", "-design"] + extra

        let home = launch(design)
        XCTAssertTrue(element(home, containing: "在線 3").waitForExistence(timeout: 20))
        // The heads come in a moment after the people.
        settle(home)
        shoot(home, "shot-home-\(suffix)")
        openTab(home, "messages")
        let sam = element(home, containing: "Sam")
        XCTAssertTrue(sam.waitForExistence(timeout: 5))
        shoot(home, "shot-messages-\(suffix)")
        home.buttons["新私訊"].firstMatch.tap()
        XCTAssertTrue(home.buttons["返回"].firstMatch.waitForExistence(timeout: 5))
        settle(home)
        shoot(home, "shot-new-message-\(suffix)")
        home.buttons["返回"].firstMatch.tap()
        XCTAssertTrue(sam.waitForExistence(timeout: 5))
        sam.tap()
        XCTAssertTrue(home.buttons["返回"].firstMatch.waitForExistence(timeout: 5))
        settle(home)
        shoot(home, "shot-chat-\(suffix)")

        let feed = launch(design)
        openTab(feed, "feed")
        XCTAssertTrue(element(feed, containing: "新內容").waitForExistence(timeout: 20))
        settle(feed)
        shoot(feed, "shot-feed-\(suffix)")
        element(feed, containing: "在線 3").tap()
        XCTAssertTrue(element(feed, containing: "3 人在線").waitForExistence(timeout: 5))
        settle(feed)
        shoot(feed, "shot-players-\(suffix)")
        // The rows of the timeline are behind the list, so the last match is the one in it.
        let sams = feed.buttons.matching(NSPredicate(format: "label == %@", "Sam"))
        sams.element(boundBy: sams.count - 1).tap()
        let compose = feed.textFields["compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
        XCTAssertEqual(compose.value as? String, "/msg Sam ")
        settle(feed)
        shoot(feed, "shot-private-\(suffix)")

        let pairing = launch(["-sample", "-pair"] + extra)
        XCTAssertTrue(pairing.buttons["輸入"].firstMatch.waitForExistence(timeout: 20))
        allowCamera()
        shoot(pairing, "shot-scan-\(suffix)")
        pairing.buttons["輸入"].firstMatch.tap()
        XCTAssertTrue(pairing.textFields.firstMatch.waitForExistence(timeout: 5))
        shoot(pairing, "shot-code-\(suffix)")
    }

    @MainActor
    private func states(_ suffix: String, _ extra: [String] = []) {
        let design = ["-sample", "-design"] + extra

        let offline = launch(design + ["-offline"])
        XCTAssertTrue(element(offline, containing: "離線").waitForExistence(timeout: 20))
        settle(offline)
        shoot(offline, "shot-offline-home-\(suffix)")
        openTab(offline, "feed")
        settle(offline)
        shoot(offline, "shot-offline-feed-\(suffix)")

        let empty = launch(design + ["-empty"])
        openTab(empty, "feed")
        XCTAssertTrue(element(empty, containing: "還沒有動態").waitForExistence(timeout: 20))
        shoot(empty, "shot-empty-\(suffix)")

        let failing = launch(design + ["-fails"])
        write(failing, "等一下就上線")
        XCTAssertTrue(element(failing, containing: "再傳一次").waitForExistence(timeout: 10))
        hideKeyboard(failing)
        shoot(failing, "shot-failed-\(suffix)")

        let unknown = launch(design + ["-unknown"])
        write(unknown, "/msg Mia 明天一起玩嗎")
        XCTAssertTrue(element(unknown, containing: "找不到這個玩家").waitForExistence(timeout: 10))
        hideKeyboard(unknown)
        shoot(unknown, "shot-unknown-\(suffix)")

        let busy = launch(design + ["-busy"])
        write(busy, "等一下就上線")
        XCTAssertTrue(element(busy, containing: "訊息傳太快").waitForExistence(timeout: 10))
        shoot(busy, "shot-busy-\(suffix)")

        let repair = launch(design + ["-repair"])
        XCTAssertTrue(element(repair, containing: "需要重新配對").waitForExistence(timeout: 20))
        shoot(repair, "shot-repair-\(suffix)")

        let blocked = launch(design + ["-blocked"])
        XCTAssertTrue(element(blocked, containing: "不能使用這個伺服器").waitForExistence(timeout: 20))
        shoot(blocked, "shot-blocked-\(suffix)")
    }

    /// Sends a text from the feed.
    @MainActor
    private func write(_ app: XCUIApplication, _ text: String) {
        openTab(app, "feed")
        let compose = app.textFields["compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 20))
        // The field stays off until the sample is connected.
        XCTAssertTrue(element(app, containing: "在線 3").waitForExistence(timeout: 20))
        compose.tap()
        settle(app)
        compose.typeText(text)
        app.buttons["傳送"].firstMatch.tap()
    }

    /// Dragging the list down hides the keyboard, and dragging it back up returns to the end.
    @MainActor
    private func hideKeyboard(_ app: XCUIApplication) {
        app.swipeDown()
        settle(app)
        app.swipeUp()
        settle(app)
    }

    /// Waits for animations, and for the tutorial with which a fresh simulator covers its keyboard.
    @MainActor
    private func settle(_ app: XCUIApplication) {
        let tutorial = app.buttons["Continue"]
        if tutorial.waitForExistence(timeout: 1) { tutorial.tap() }
        Thread.sleep(forTimeInterval: 1)
    }

    /// The scan page asks for the camera as soon as it is shown.
    @MainActor
    private func allowCamera() {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for title in ["Allow", "允許", "OK", "好"] where system.buttons[title].waitForExistence(timeout: 1) {
            system.buttons[title].tap()
            return
        }
    }

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor
    private func shoot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
