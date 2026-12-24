import XCTest

final class ScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testLightScreens() {
        screens(suffix: "light")
    }

    @MainActor
    func testDarkScreens() {
        screens(suffix: "dark", ["-dark"])
    }

    @MainActor
    func testLargeText() {
        let app = launch(
            ["-sample", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        XCTAssertTrue(element(app, containing: "伺服器關閉").waitForExistence(timeout: 20))
        shoot(app, "shot-timeline-large")
    }

    // `-long` is 60 older chats (rows 1 to 60) before the ten samples (rows 61 to 70).

    @MainActor
    func testNewEventsAreFollowedAtTheBottom() {
        let app = launch(["-sample", "-long", "-live"])
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        let live = row(app, 71)
        XCTAssertTrue(live.waitForExistence(timeout: 20))
        XCTAssertTrue(live.isHittable)
    }

    @MainActor
    func testAReaderFurtherUpIsNotPulledDown() {
        let app = launch(["-sample", "-long", "-live"])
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
        XCTAssertTrue(row(app, 70).waitForExistence(timeout: 20))
        // Row 21 is the oldest of the first page of fifty. Scroll up until the page above arrives.
        let older = row(app, 15)
        for _ in 0..<15 where !older.waitForExistence(timeout: 2) {
            app.swipeDown(velocity: .slow)
        }
        Thread.sleep(forTimeInterval: 2)
        shoot(app, "shot-earlier")
        // The load starts with the top rows of the first page still under the toolbar, so this
        // one is a few below them. Without keeping the place, the new page pushes it off screen.
        let kept = row(app, 27)
        XCTAssertTrue(kept.isHittable, "the view moved")
        XCTAssertLessThan(kept.frame.minY, app.frame.height / 2, "the view moved")
    }

    /// Rows are found by identifier: matching on the label asks the app about every row one by
    /// one, which takes longer than the test allows with this many.
    @MainActor
    private func row(_ app: XCUIApplication, _ seq: Int) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "row-\(seq)").firstMatch
    }

    @MainActor
    private func screens(suffix: String, _ extra: [String] = []) {
        let pairing = launch(["-sample", "-pair"] + extra)
        XCTAssertTrue(pairing.textFields.firstMatch.waitForExistence(timeout: 20))
        shoot(pairing, "shot-pair-\(suffix)")

        let app = launch(["-sample"] + extra)
        XCTAssertTrue(element(app, containing: "伺服器關閉").waitForExistence(timeout: 20))
        XCTAssertTrue(element(app, containing: "2 在線").waitForExistence(timeout: 20))
        shoot(app, "shot-timeline-\(suffix)")

        element(app, containing: "你要上線嗎").tap()
        let compose = app.textFields["compose"]
        XCTAssertTrue(compose.waitForExistence(timeout: 5))
        XCTAssertEqual(compose.value as? String, "/msg Sam ")
        // A fresh simulator covers the keyboard with a tutorial.
        let tutorial = app.buttons["Continue"]
        if tutorial.waitForExistence(timeout: 3) { tutorial.tap() }
        Thread.sleep(forTimeInterval: 1)
        shoot(app, "shot-msg-\(suffix)")

        let offline = launch(["-sample", "-offline"] + extra)
        XCTAssertTrue(element(offline, containing: "離線").waitForExistence(timeout: 20))
        shoot(offline, "shot-offline-\(suffix)")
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
