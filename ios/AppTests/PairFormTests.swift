#if canImport(SwiftUI)
import SwiftUI
#endif
import WaypostKit
import XCTest

@testable import Waypost

/// Sleeps that last until the test ends them. Being cancelled does not end one: a real one can also
/// be over just before it is cancelled.
@MainActor
private final class TestSleeps {
    private(set) var asked: [Int] = []
    private(set) var over = 0
    private var sleeping: [CheckedContinuation<Void, Never>?] = []

    func sleep(_ seconds: Int) async {
        asked.append(seconds)
        await withCheckedContinuation { sleeping.append($0) }
        // The caller goes on in the same turn, so whoever sees this also sees what it did.
        over += 1
    }

    func end(_ index: Int) {
        sleeping[index]?.resume()
        sleeping[index] = nil
    }

    func endAll() { sleeping.indices.forEach(end) }
}

@MainActor
final class PairFormTests: XCTestCase {
    private let server = FakeServer()
    private let clock = TestClock()
    private let tokens = MemoryTokenStore()
    private let sleeps = TestSleeps()
    private var folder: URL!

    private let link = "waypost://pair?u=https%3A%2F%2Fa.example&c=ABCD2345"

    override func setUp() async throws {
        folder = temporaryFolder()
        server.reply("GET", "events", 200, Fixtures.page([]))
        server.reply("GET", "status", 200, Fixtures.status([]))
    }

    override func tearDown() async throws {
        sleeps.endAll()
    }

    private func store() -> ServerStore {
        ServerStore(
            directory: folder, tokens: tokens, makeTransport: server.transport,
            now: { [clock] in clock.now })
    }

    /// A form that is on the screen.
    private func form(
        _ store: ServerStore? = nil, address: String = "", code: String = ""
    ) -> PairForm {
        let form = PairForm(
            store: store ?? self.store(), prefill: PairPrefill(address: address, code: code),
            deviceName: "Test phone", sleep: sleeps.sleep)
        form.open()
        return form
    }

    private var sent: Int { server.requests("POST", "pair").count }

    private func redCells(_ form: PairForm) -> [Int] {
        (0..<8).filter(form.isCellRed)
    }

    // MARK: Texts and red boxes

    func testEveryFailureHasItsTextAndItsRedBox() {
        let table: [(PairFailure, LocalizedStringKey, address: Bool, cells: [Int])] = [
            (.codeExpired, "The pairing code no longer works", false, Array(0..<8)),
            (.codeLength, "The pairing code has 8 characters", false, [3, 4, 5, 6, 7]),
            (.badAddress, "The address is not valid", true, []),
            (.needsHTTPS, "The address has to start with https", true, []),
            (.paused, "The server paused pairing, wait a moment", false, []),
            (.tooManyTries, "Too many tries, try again later", false, []),
            (.notAllowed, "This server does not allow you to use it", false, []),
            (.unreachable, "Cannot reach the server", false, []),
        ]
        for (failure, message, address, cells) in table {
            XCTAssertEqual(failure.message, message)
            XCTAssertEqual(failure.marksAddress, address, "\(failure)")
            XCTAssertEqual((0..<8).filter { failure.marksCell($0, typed: 3) }, cells, "\(failure)")
        }
    }

    func testWhatTheServerSaysBecomesItsFailure() async {
        let answers: [(Int, PairFailure)] = [
            (410, .codeExpired), (429, .tooManyTries), (403, .notAllowed), (500, .unreachable),
        ]
        for (status, failure) in answers {
            server.reply("POST", "pair", status)
            let form = form(address: "a.example", code: "ABCD2345")
            await form.submit()
            XCTAssertEqual(form.shown, failure, "\(status)")
            XCTAssertFalse(form.busy)
            XCTAssertEqual(form.secondsLeft, 0)
        }
        server.goOffline()
        let form = form(address: "a.example", code: "ABCD2345")
        await form.submit()
        XCTAssertEqual(form.shown, .unreachable)
    }

    func testTheInputIsCheckedBeforeAnythingIsSent() async {
        let table: [(String, String, PairFailure)] = [
            ("http://a.example", "ABC", .needsHTTPS),
            (" HTTP://a.example", "ABCD2345", .needsHTTPS),
            ("ftp://a.example", "ABCD2345", .badAddress),
            ("a example", "ABCD2345", .badAddress),
            ("https://user@a.example", "ABCD2345", .badAddress),
            ("https://", "ABC", .badAddress),
            ("a.example", "ABCD234", .codeLength),
        ]
        for (address, code, failure) in table {
            let form = form(address: address, code: code)
            await form.submit()
            XCTAssertEqual(form.shown, failure, "\(address) \(code)")
        }
        XCTAssertEqual(sent, 0)
    }

    func testEditingClearsTheError() async {
        let form = form(address: "http://a.example", code: "ABCD2345")
        await form.submit()
        form.edit(address: "http://a.example")
        XCTAssertEqual(form.shown, .needsHTTPS, "nothing changed")
        form.edit(address: "https://a.example")
        XCTAssertNil(form.shown)

        form.type(code: "ABC")
        await form.submit()
        XCTAssertEqual(redCells(form), [3, 4, 5, 6, 7])
        form.type(code: "ABCD")
        XCTAssertNil(form.shown)
        XCTAssertEqual(redCells(form), [])
    }

    func testPairingNeedsBothFields() {
        XCTAssertFalse(form().canPair)
        XCTAssertFalse(form(address: "a.example").canPair)
        XCTAssertFalse(form(address: "  ", code: "A").canPair)
        XCTAssertTrue(form(address: "a.example", code: "A").canPair)
    }

    // MARK: The code and pasting

    func testTheCodeIsCleaned() {
        let form = form()
        form.type(code: "ab cd-23 45")
        XCTAssertEqual(form.code, "ABCD2345")
        form.type(code: "a0b1cIdLeOf")
        XCTAssertEqual(form.code, "ABCDEF")
        // Full-width letters and the long s, which upper-cases to S.
        form.type(code: "ＡB\u{17F}C")
        XCTAssertEqual(form.code, "BC")
        form.type(code: "ABCD23456789")
        XCTAssertEqual(form.code, "ABCD2345")
        XCTAssertEqual(PairForm(store: store(), prefill: PairPrefill(code: "abcd-2345"), deviceName: "p").code, "ABCD2345")
    }

    func testPastingALinkFillsBothFields() async {
        let form = form(address: "old.example", code: "ZZ")
        form.paste("  \(link)\n")
        XCTAssertEqual(form.address, "https://a.example")
        XCTAssertEqual(form.code, "ABCD2345")
        // Lets a request started behind the back of `paste` begin.
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(form.busy)
        XCTAssertEqual(sent, 0)
    }

    func testALinkPastedIntoTheCodeFieldFillsBothFields() {
        let form = form(address: "old.example", code: "ZZ")
        // The field puts it after what was already there.
        form.type(code: "ZZ\(link)")
        XCTAssertEqual(form.address, "https://a.example")
        XCTAssertEqual(form.code, "ABCD2345")
        form.type(code: "waypost://pair?u=http%3A%2F%2Fa.example&c=WXYZ6789")
        XCTAssertEqual(form.code, "ABCD2345")
    }

    /// `URL(string:)` cannot read these at all, which once sent `paste` and `type` in circles.
    func testAWaypostTextThatIsNoLinkChangesNothing() {
        for text in ["waypost://pair:abc", "waypost://["] {
            let form = form(address: "a.example", code: "AB")
            form.paste(text)
            form.type(code: text)
            form.paste("see \(text)")
            form.type(code: "AB\(text)")
            XCTAssertEqual(form.address, "a.example", text)
            XCTAssertEqual(form.code, "AB", text)
        }
    }

    /// Two ways to compare text disagree about these, which also sent `paste` and `type` in circles.
    func testATextThatOnlyResemblesALinkEnds() {
        // The long s is another letter, so this is no link but any other text.
        for enter in [{ $0.paste($1) }, { $0.type(code: $1) }] as [(PairForm, String) -> Void] {
            let form = form(address: "a.example", code: "AB")
            enter(form, "waypo\u{17F}t:ABC")
            XCTAssertEqual(form.address, "a.example")
            XCTAssertEqual(form.code, "WAYPTABC")
        }
        // The combining mark belongs to the colon on the screen, but it is a link that is broken.
        for enter in [{ $0.paste($1) }, { $0.type(code: $1) }] as [(PairForm, String) -> Void] {
            let form = form(address: "a.example", code: "AB")
            enter(form, "waypost:\u{903}ABC")
            XCTAssertEqual(form.address, "a.example")
            XCTAssertEqual(form.code, "AB")
        }
    }

    func testAnyTextEndsInACodeThatFits() {
        // Always the same texts, so that a failure can be run again.
        var state: UInt64 = 20_261_225
        func random(_ limit: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(limit))
        }
        let pieces = [
            "waypost:", "WayPost:", "waypo\u{17F}t:", "waypost", ":", "//pair?u=", "&c=", link,
            "https://a.example", "ABCD2345", "\u{903}", "\u{301}", "\u{200D}", "%", "[", " ", "\n",
        ]
        let allowed = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
        let form = form()
        for _ in 0..<20_000 {
            var text = ""
            for _ in 0..<random(8) {
                if random(2) == 0 {
                    text += pieces[random(pieces.count)]
                } else if let scalar = Unicode.Scalar(UInt32(random(random(2) == 0 ? 0x300 : 0x11_0000))) {
                    text.unicodeScalars.append(scalar)
                }
            }
            for enter in [{ form.paste(text) }, { form.type(code: text) }] {
                enter()
                guard form.code.count <= 8, form.code.allSatisfy(allowed.contains) else {
                    return XCTFail("\(text.unicodeScalars.map(\.value)) became \(form.code)")
                }
            }
        }
    }

    func testAHostWithoutADotIsNotAnAddress() async {
        for address in ["abc", "https://abc", "https:/a.example", "a.", ".example", "a..example", "[::1]"] {
            let form = form(address: address, code: "ABCD2345")
            await form.submit()
            XCTAssertEqual(form.shown, .badAddress, address)
        }
        XCTAssertEqual(sent, 0)
        for address in ["192.168.1.2:8080", "a.example/mc"] {
            XCTAssertNotNil(PairInput.base(of: address), address)
        }
    }

    func testEveryRefusalIsAnnounced() async {
        server.reply("POST", "pair", 410)
        let form = form(address: "a.example", code: "AB")
        XCTAssertEqual(form.alerts, 0)
        await form.submit()
        await form.submit()
        XCTAssertEqual(form.alerts, 2, "the same mistake twice is said twice")
        form.type(code: "ABCD2345")
        await form.submit()
        XCTAssertEqual(form.alerts, 3)
    }

    func testPastingAnythingElseTakesOnlyTheCode() async {
        let form = form(address: "a.example", code: "AB")
        await form.submit()
        form.paste("wxyz-6789")
        XCTAssertEqual(form.address, "a.example")
        XCTAssertEqual(form.code, "WXYZ6789")
        XCTAssertNil(form.shown)
        for nothing in [nil, "", "- 01", "waypost://pair?u=http%3A%2F%2Fa.example&c=ABCD2345"] {
            form.paste(nothing)
            XCTAssertEqual(form.code, "WXYZ6789")
            XCTAssertEqual(form.address, "a.example")
        }
    }

    // MARK: Waiting

    func testAWaitLocksKeepsTheContentAndEndsByItself() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let form = form(address: "a.example", code: "ABCD2345")
        await form.submit()
        XCTAssertEqual(form.shown, .paused)
        XCTAssertEqual(form.secondsLeft, 45)
        XCTAssertFalse(form.canPair)
        XCTAssertEqual(form.address, "a.example")
        XCTAssertEqual(form.code, "ABCD2345")
        await form.submit()
        XCTAssertEqual(sent, 1)

        clock.advance(44)
        form.refresh()
        XCTAssertEqual(form.secondsLeft, 1)
        clock.advance(1)
        form.refresh()
        XCTAssertEqual(form.secondsLeft, 0)
        XCTAssertNil(form.shown)
        XCTAssertTrue(form.canPair)
    }

    func testAnotherAddressHasNoWait() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let form = form(address: "a.example", code: "ABCD2345")
        await form.submit()
        form.edit(address: "b.example")
        XCTAssertEqual(form.secondsLeft, 0)
        XCTAssertNil(form.shown)
        XCTAssertTrue(form.canPair)
        form.edit(address: "https://A.example/")
        XCTAssertEqual(form.secondsLeft, 45)
        XCTAssertEqual(form.shown, .paused)
    }

    func testTheWaitAndWhatWasTypedSurviveClosingTheForm() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        await form(store, address: "a.example", code: "ABCD2345").submit()

        let reopened = form(store)
        XCTAssertEqual(reopened.address, "a.example")
        XCTAssertEqual(reopened.code, "ABCD2345")
        reopened.show(.code)
        XCTAssertEqual(reopened.secondsLeft, 45)
        // A link brings its own values.
        XCTAssertEqual(form(store, address: "https://b.example").code, "")
        // Pairing again comes with the address only.
        let again = form(store, address: "https://a.example")
        XCTAssertEqual(again.code, "ABCD2345")
        XCTAssertEqual(again.address, "https://a.example")
        XCTAssertEqual(again.page, .scan)

        clock.advance(45)
        XCTAssertEqual(form(store).address, "")
        // Gone for good, not merely hidden while there is no wait.
        clock.advance(-45)
        XCTAssertEqual(form(store).code, "")
    }

    func testWhatIsChangedDuringAWaitComesBack() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        let first = form(store, address: "a.example", code: "ABCD2345")
        await first.submit()
        first.type(code: "WXYZ6789")
        XCTAssertEqual(form(store).code, "WXYZ6789")

        // Away to another server, and back to the same one written differently.
        first.edit(address: "b.example")
        first.type(code: "MNPQ2345")
        XCTAssertEqual(form(store).address, "a.example", "that server has no wait to come back to")
        first.edit(address: "https://A.example/")
        first.close()
        let reopened = form(store)
        XCTAssertEqual(reopened.address, "https://A.example/")
        XCTAssertEqual(reopened.code, "MNPQ2345")
        XCTAssertEqual(form(store, address: "https://a.example").code, "MNPQ2345")
    }

    func testACodeScannedDuringAWaitComesBack() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        let first = form(store, address: "a.example", code: "ABCD2345")
        await first.submit()
        first.show(.scan)
        await first.scanned("waypost://pair?u=https%3A%2F%2Fa.example&c=WXYZ6789")
        XCTAssertEqual(first.code, "WXYZ6789")
        XCTAssertEqual(sent, 1)
        first.dismiss()
        let reopened = form(store)
        XCTAssertEqual(reopened.address, "https://a.example")
        XCTAssertEqual(reopened.code, "WXYZ6789")
        // Now it is the scanned address that waits.
        XCTAssertEqual(reopened.page, .scan)
        XCTAssertEqual(reopened.secondsLeft, 45)
    }

    func testACodeFromALinkDuringAWaitComesBack() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        await form(store, address: "a.example", code: "ABCD2345").submit()
        store.pairing = PairPrefill(address: "https://a.example", code: "WXYZ6789")
        let linked = form(store, address: "https://a.example", code: "WXYZ6789")
        linked.dismiss()
        XCTAssertEqual(form(store).code, "WXYZ6789")
    }

    /// The reply to the screen before can start the wait of the one that took over.
    func testAWaitThatStartsBehindANewFormKeepsItsContent() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        server.hold("POST")
        let store = store()
        let old = form(store, address: "a.example", code: "ABCD2345")
        let request = Task { await old.submit() }
        await waitFor("the request") { sent == 1 }
        store.pairing = PairPrefill(address: "https://a.example", code: "WXYZ6789")
        let linked = form(store, address: "https://a.example", code: "WXYZ6789")
        server.release()
        await request.value
        // The screen does this four times a second.
        old.refresh()
        linked.refresh()
        old.refresh()
        XCTAssertEqual(linked.secondsLeft, 45)
        linked.dismiss()
        XCTAssertEqual(form(store).code, "WXYZ6789")
    }

    /// SwiftUI makes a form each time it draws the parent, and throws all but the first away.
    func testAFormThatIsNeverShownChangesNothing() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        let first = form(store, address: "a.example", code: "ABCD2345")
        await first.submit()
        first.type(code: "WXYZ6789")
        _ = PairForm(
            store: store, prefill: PairPrefill(address: "a.example", code: "ABCD2345"),
            deviceName: "Test phone")
        first.dismiss()
        XCTAssertEqual(form(store).code, "WXYZ6789")
    }

    func testTheCodeIsForgottenByItselfWhenTheWaitEnds() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        await form(store, address: "a.example", code: "ABCD2345").submit()
        XCTAssertEqual(form(store).code, "ABCD2345")
        await waitFor("the sleep") { sleeps.asked == [45] }
        // No form is open to count, and the store's clock has not moved.
        sleeps.end(0)
        await waitFor("the end of the sleep") { sleeps.over == 1 }
        XCTAssertEqual(form(store).code, "")
    }

    func testAnEarlierWaitDoesNotForgetALaterOne() async {
        server.reply("POST", "pair", 429, retryAfter: 1)
        let store = store()
        await form(store, address: "a.example", code: "ABCD2345").submit()
        await waitFor("the first sleep") { sleeps.asked == [1] }
        server.reply("POST", "pair", 429, retryAfter: 45)
        await form(store, address: "b.example", code: "WXYZ6789").submit()
        await waitFor("the second sleep") { sleeps.asked == [1, 45] }
        sleeps.end(0)
        await waitFor("the end of the first sleep") { sleeps.over == 1 }
        XCTAssertEqual(form(store).code, "WXYZ6789")
        sleeps.end(1)
        await waitFor("the end of the second sleep") { sleeps.over == 2 }
        XCTAssertEqual(form(store).code, "")
    }

    /// The only test that waits for real: the app gives no `sleep`, so the one it gets is tried here.
    func testTheSleepOfTheAppTakesSeconds() async {
        server.reply("POST", "pair", 429, retryAfter: 1)
        let store = store()
        let first = PairForm(
            store: store, prefill: PairPrefill(address: "a.example", code: "ABCD2345"),
            deviceName: "Test phone")
        first.open()
        let start = ContinuousClock.now
        await first.submit()
        XCTAssertEqual(form(store).code, "ABCD2345")
        await waitFor("the code to be forgotten") { form(store).code == "" }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .seconds(1))
        XCTAssertEqual(sleeps.asked, [], "a form of the test slept instead")
    }

    func testPairingWithAnotherServerForgetsTheCode() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        await form(store, address: "a.example", code: "ABCD2345").submit()
        XCTAssertEqual(form(store).code, "ABCD2345")
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "one"))
        await form(store, address: "b.example", code: "WXYZ6789").submit()
        XCTAssertEqual(store.servers.count, 1)
        // The first server is still waited for, so only the success can have cleared these.
        XCTAssertEqual(form(store).address, "")
        XCTAssertEqual(form(store).code, "")
    }

    func testAStoreIsReleasedWhileItsCodeIsKept() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        func leaveAWait() async -> () -> ServerStore? {
            let store = self.store()
            await form(store, address: "a.example", code: "ABCD2345").submit()
            return { [weak store] in store }
        }
        let left = await leaveAWait()
        await waitFor("the sleep") { sleeps.asked == [45] }
        await waitFor("the store to be released") { left() == nil }
        XCTAssertEqual(sleeps.over, 0)
    }

    /// The app that hosts these tests is such a store: it has no servers, so it shows this form,
    /// which refreshes four times a second.
    func testAFormOfAnotherStoreChangesNothing() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        await form(store, address: "a.example", code: "ABCD2345").submit()
        let other = self.store()
        let stranger = form(other)
        stranger.refresh()
        XCTAssertEqual(stranger.code, "")
        XCTAssertEqual(form(store).code, "ABCD2345")
        await form(other, address: "a.example", code: "WXYZ6789").submit()
        XCTAssertEqual(form(store).code, "ABCD2345")
        XCTAssertEqual(form(other).code, "WXYZ6789")
        // Each has its own sleep, and one that ends is not the other's.
        await waitFor("both sleeps") { sleeps.asked == [45, 45] }
        sleeps.end(0)
        await waitFor("the end of the first sleep") { sleeps.over == 1 }
        XCTAssertEqual(form(store).code, "")
        XCTAssertEqual(form(other).code, "WXYZ6789")
    }

    func testTheCodeIsForgottenWhenTheCountdownEnds() async {
        server.reply("POST", "pair", 429, retryAfter: 45)
        let store = store()
        let first = form(store, address: "a.example", code: "ABCD2345")
        await first.submit()
        clock.advance(45)
        first.refresh()
        clock.advance(-45)
        XCTAssertEqual(form(store).code, "")
    }

    // MARK: Sending once

    func testPressingAgainWhilePairingSendsOnce() async {
        server.reply("POST", "pair", 410)
        server.hold("POST")
        let form = form(address: "a.example", code: "ABCD2345")
        let first = Task { await form.submit() }
        await waitFor("the request") { sent == 1 }
        XCTAssertTrue(form.busy)
        XCTAssertFalse(form.canPair)
        var refused = false
        let second = Task {
            await form.submit()
            await form.scanned(link)
            refused = true
        }
        await waitFor("both to be refused") { refused }
        form.show(.code)
        form.paste("WXYZ6789")
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(form.code, "ABCD2345")
        server.release()
        await first.value
        await second.value
        XCTAssertEqual(sent, 1)
    }

    func testNothingChangesOnTheScanPageWhilePairing() async {
        server.reply("POST", "pair", 410)
        server.hold("POST")
        let form = form()
        let first = Task { await form.scanned(link) }
        await waitFor("the request") { sent == 1 }
        XCTAssertFalse(form.cameraScans)
        XCTAssertTrue(form.showsScanAction)
        var refused = false
        let second = Task {
            await form.scanned("waypost://pair?u=https%3A%2F%2Fb.example&c=WXYZ6789")
            refused = true
        }
        form.show(.code)
        form.edit(address: "b.example")
        form.type(code: "WXYZ6789")
        XCTAssertEqual(form.page, .scan)
        XCTAssertEqual(form.address, "https://a.example")
        XCTAssertEqual(form.code, "ABCD2345")
        await waitFor("the second code to be refused") { refused }
        XCTAssertEqual(sent, 1)
        server.release()
        await first.value
        await second.value
    }

    // MARK: Closing

    func testClosingWhilePairingCancelsTheRequest() async {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "one"))
        server.hold("POST")
        let store = store()
        for fromCamera in [true, false] {
            let form = fromCamera ? form(store) : form(store, address: "a.example", code: "ABCD2345")
            let request = Task {
                if fromCamera { await form.scanned(link) } else { await form.submit() }
            }
            await waitFor("the request") { form.busy && sent == (fromCamera ? 1 : 2) }
            form.close()
            // The form opened in its place.
            store.pairing = PairPrefill()
            await waitFor("the cancelled request to end") { !form.busy }
            // A request that was not cancelled is still held: let it through, so that this
            // fails instead of hanging.
            if form.busy { server.release() }
            await request.value
            XCTAssertNil(form.shown)
            XCTAssertEqual(store.servers, [])
            XCTAssertNotNil(store.pairing)
        }
        server.release()
    }

    func testTheCloseButtonGivesTheRequestUpAtOnce() async {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "one"))
        server.hold("POST")
        let store = store()
        store.pairing = PairPrefill()
        let form = form(store, address: "a.example", code: "ABCD2345")
        let request = Task { await form.submit() }
        await waitFor("the request") { sent == 1 }
        form.dismiss()
        XCTAssertNil(store.pairing)
        // The reply is still held, so only a cancellation can end this. No screen has gone away.
        await waitFor("the cancelled request to end") { !form.busy }
        server.release()
        await request.value
        XCTAssertEqual(store.servers, [])
        XCTAssertNil(form.shown)
    }

    func testAnotherLinkWhilePairingKeepsTheNewForm() async {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "old"))
        server.reply("DELETE", "device", 204)
        server.hold("POST")
        let store = store()
        store.pairing = PairPrefill(address: "https://a.example")
        let form = form(store, address: "a.example", code: "ABCD2345")
        let request = Task { await form.submit() }
        await waitFor("the request") { sent == 1 }
        // The new link arrives, and the reply before the old screen is gone.
        let next = PairPrefill(address: "https://b.example", code: "WXYZ6789")
        store.pairing = next
        server.release()
        await request.value
        XCTAssertEqual(store.servers, [])
        XCTAssertEqual(store.pairing?.id, next.id)
        XCTAssertEqual(
            server.requests("DELETE", "device").map { $0.value(forHTTPHeaderField: "Authorization") },
            ["Bearer old"])
        XCTAssertNil(form.shown)
        XCTAssertEqual(form.alerts, 0)
        // Nor can the old screen, still up with its camera, start another.
        await form.submit()
        await form.scanned(link)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(store.pairing?.id, next.id)
    }

    func testTheFormALinkOpenedPairs() async {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "one"))
        let store = store()
        store.pairing = PairPrefill(address: "https://a.example", code: "ABCD2345")
        await form(store, address: "https://a.example", code: "ABCD2345").submit()
        XCTAssertEqual(store.servers.map(\.address), [Fixtures.base])
        XCTAssertNil(store.pairing)
    }

    func testClosingWhileAskingAboutAnotherHostCancels() async {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "one"))
        server.reply("DELETE", "device", 204)
        let store = store()
        await form(store, address: "a.example", code: "ABCD2345").submit()
        for closeButton in [false, true] {
            server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "new"))
            store.pairing = PairPrefill()
            let form = form(store, address: "b.example", code: "ABCD2345")
            let request = Task { await form.submit() }
            await waitFor("question") { store.addressSwitch != nil }
            if closeButton { form.dismiss() } else { form.close() }
            await waitFor("question gone") { store.addressSwitch == nil }
            // Answer, so that a form that was not cancelled fails instead of hanging.
            store.answerSwitch(true)
            await request.value
            XCTAssertEqual(store.servers.map(\.address), [Fixtures.base])
            XCTAssertNil(form.shown)
        }
        XCTAssertEqual(
            server.requests("DELETE", "device").map { $0.value(forHTTPHeaderField: "Authorization") },
            ["Bearer new", "Bearer new"])
    }

    func testTheDeviceNameIsCutAt64UTF16UnitsBetweenCharacters() async throws {
        server.reply("POST", "pair", 410)
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"  // 8 units
        let names = [
            (String(repeating: "a", count: 70), String(repeating: "a", count: 64)),
            (String(repeating: "a", count: 62) + "\u{1F600}z", String(repeating: "a", count: 62) + "\u{1F600}"),
            (String(repeating: "a", count: 63) + "\u{1F600}z", String(repeating: "a", count: 63)),
            (String(repeating: "a", count: 60) + family, String(repeating: "a", count: 60)),
        ]
        for (index, (name, expected)) in names.enumerated() {
            let form = PairForm(
                store: store(), prefill: PairPrefill(address: "a.example", code: "ABCD2345"),
                deviceName: name, sleep: sleeps.sleep)
            form.open()
            await form.submit()
            XCTAssertEqual(server.requests("POST", "pair").count, index + 1)
            let body = try XCTUnwrap(server.requests("POST", "pair").last?.httpBody)
            let sent = try JSONDecoder().decode([String: String].self, from: body)
            XCTAssertEqual(sent["deviceName"], expected)
        }
    }

    func testAClosedFormSendsNothing() async {
        let form = form(address: "a.example", code: "ABCD2345")
        // The press was made, but its task had not started yet.
        form.close()
        await form.submit()
        XCTAssertEqual(sent, 0)
        form.open()
        server.reply("POST", "pair", 410)
        await form.submit()
        XCTAssertEqual(sent, 1)
    }

    // MARK: Scanning

    func testAScannedLinkIsSentRightAway() async {
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "one"))
        let store = store()
        let form = form(store)
        await form.scanned(link)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(store.servers.map(\.address), [Fixtures.base])
    }

    func testOtherQRCodesAreIgnored() async {
        let form = form()
        for other in ["https://a.example", "hello", ""] {
            await form.scanned(other)
        }
        XCTAssertEqual(sent, 0)
        XCTAssertNil(form.shown)
        XCTAssertTrue(form.cameraScans)
    }

    /// Other cameras show such a code as something else, and scanning sends without asking.
    func testALinkInsideAnotherQRCodeIsIgnored() async {
        server.reply("POST", "pair", 410)
        let form = form()
        for text in ["https://shop.example/menu?x=" + link, "hello " + link] {
            await form.scanned(text)
            XCTAssertEqual(sent, 0, text)
            XCTAssertEqual(form.address, "", text)
            XCTAssertEqual(form.code, "", text)
            XCTAssertNil(form.shown, text)
            XCTAssertTrue(form.cameraScans, text)
            form.scanAgain()
        }
        await form.scanned(" \n" + link + "\n")
        XCTAssertEqual(sent, 1, "space around the link is no other text")
    }

    func testAfterAFailureNothingIsScannedUntilAskedAgain() async {
        server.reply("POST", "pair", 410)
        let form = form()
        XCTAssertFalse(form.showsScanAction)
        await form.scanned(link)
        XCTAssertEqual(form.shown, .codeExpired)
        XCTAssertTrue(form.showsScanAction)
        XCTAssertFalse(form.cameraScans)
        await form.scanned(link)
        XCTAssertEqual(sent, 1)
        form.scanAgain()
        XCTAssertNil(form.shown)
        XCTAssertTrue(form.cameraScans)
    }

    func testTheScanPageCountsDownForTheAddressJustScanned() async {
        server.reply("POST", "pair", 429, retryAfter: 30)
        let store = store()
        let form = form(store)
        await form.scanned(link)
        XCTAssertEqual(form.secondsLeft, 30)
        XCTAssertEqual(form.shown, .paused)
        XCTAssertFalse(form.cameraScans)
        XCTAssertTrue(form.showsScanAction)

        form.show(.code)
        XCTAssertEqual(form.address, "https://a.example")
        form.edit(address: "b.example")
        XCTAssertEqual(form.secondsLeft, 0)
        form.show(.scan)
        XCTAssertEqual(form.secondsLeft, 30)

        // Over, but the code may still be in front of the camera.
        clock.advance(30)
        form.refresh()
        XCTAssertEqual(form.secondsLeft, 0)
        XCTAssertFalse(form.cameraScans)
        XCTAssertTrue(form.showsScanAction)
        await form.scanned(link)
        XCTAssertEqual(sent, 1)
        form.scanAgain()
        XCTAssertNil(form.shown)
        XCTAssertTrue(form.cameraScans)
    }

    func testAnAddressThatWasNotScannedDoesNotLockTheScanPage() async {
        server.reply("POST", "pair", 429, retryAfter: 30)
        let store = store()
        let typed = form(store, address: "a.example", code: "ABCD2345")
        await typed.submit()
        typed.show(.scan)
        XCTAssertNil(typed.shown)
        XCTAssertTrue(typed.cameraScans)

        let reopened = form(store)
        XCTAssertTrue(reopened.cameraScans)
        XCTAssertEqual(reopened.code, "ABCD2345")
    }

    func testAScannedWaitIsStillThereAfterClosing() async {
        server.reply("POST", "pair", 429, retryAfter: 30)
        let store = store()
        await form(store).scanned(link)

        let reopened = form(store)
        XCTAssertEqual(reopened.page, .scan)
        XCTAssertEqual(reopened.secondsLeft, 30)
        XCTAssertFalse(reopened.cameraScans)
        clock.advance(30)
        reopened.refresh()
        XCTAssertFalse(reopened.cameraScans)
    }

    // MARK: Pages and the camera

    func testTheFirstPageDependsOnWhatIsFilledIn() {
        XCTAssertEqual(form().page, .scan)
        XCTAssertEqual(form(address: "https://a.example").page, .scan)
        XCTAssertEqual(form(address: "https://a.example", code: "ABCD2345").page, .code)
    }

    func testSwitchingPagesClearsTheError() async {
        let form = form(address: "a.example", code: "AB")
        await form.submit()
        form.show(.scan)
        XCTAssertNil(form.shown)
        XCTAssertTrue(form.cameraScans)
        form.show(.code)
        XCTAssertFalse(form.cameraScans)
    }

    func testTheCameraStates() {
        XCTAssertEqual(CameraState(supported: false, permission: false, available: false), .unsupported)
        XCTAssertEqual(CameraState(supported: true, permission: nil, available: false), .asking)
        XCTAssertEqual(CameraState(supported: true, permission: false, available: false), .denied)
        XCTAssertEqual(CameraState(supported: true, permission: true, available: false), .denied)
        XCTAssertEqual(CameraState(supported: true, permission: true, available: true), .ready)
    }
}
