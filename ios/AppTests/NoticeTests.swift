import Foundation
import WaypostKit
import XCTest

@testable import Waypost

@MainActor
final class NoticeTests: XCTestCase {
    private let me = Fixtures.alex
    private let sam = Fixtures.sam
    private let kai = Fixtures.kai
    private let typed = "https://api.day.app/AbCdEf123456"

    private func off(_ methods: String = #"["bark"]"#) -> String {
        #"{"methods":\#(methods),"state":"off"}"#
    }

    private func settings(
        _ state: String = "on", url: String = "https://old.example/KeyOld", msg: Bool = true,
        followed: [Player] = []
    ) -> String {
        let people = followed.map { #"{"uuid":"\#($0.uuid)","name":"\#($0.name)"}"# }
        return #"{"methods":["bark"],"state":"\#(state)","method":"bark","url":"\#(url)","#
            + #""msg":\#(msg),"mention":true,"follow":true,"death":false,"advancement":false,"#
            + #""followed":[\#(people.joined(separator: ","))]}"#
    }

    private func notice(_ server: FakeServer, answer: String) async -> NoticeModel {
        server.reply("GET", "push", 200, answer)
        server.reply("POST", "test", 204)
        server.reply("PUT", "push", 204)
        server.reply("DELETE", "push", 204)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "zh-Hant")
        await model.load()
        return model
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        let data = try XCTUnwrap(request?.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Whether there is a bell

    func testAnUnknownMethodNextToBarkStillShowsBark() async {
        let model = await notice(FakeServer(), answer: off(#"["apns","bark"]"#))
        XCTAssertTrue(model.available)
    }

    func testWithoutAUsableMethodThereIsNoBell() async {
        let model = await notice(FakeServer(), answer: off(#"["apns"]"#))
        XCTAssertFalse(model.available)
    }

    func testThereIsNoBellBeforeTheAnswerOrForAnOldMod() async {
        let server = FakeServer()
        server.reply("GET", "push", 404, #"{"error":"not_found"}"#)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en")
        XCTAssertFalse(model.available)
        await model.load()
        XCTAssertFalse(model.available)
    }

    func testAFailedQuestionKeepsWhatIsKnown() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.goOffline()
        await model.load()
        XCTAssertTrue(model.available)
        XCTAssertEqual(model.state, .on)
    }

    // MARK: The flow

    func testTheStepsFollowTheDesign() async {
        let model = await notice(FakeServer(), answer: off())
        XCTAssertEqual(model.page, .setup)
        XCTAssertEqual(model.stepState(0), .current)
        XCTAssertEqual(model.stepState(1), .waiting)
        XCTAssertEqual(model.stepState(2), .waiting)
        XCTAssertFalse(model.canTest)
        model.tookStep(0)
        XCTAssertEqual(model.stepState(0), .done)
        XCTAssertEqual(model.stepState(1), .current)
        model.tookStep(1)
        XCTAssertEqual(model.stepState(1), .done)
        XCTAssertEqual(model.stepState(2), .current)
        model.paste(typed)
        XCTAssertEqual(model.stepState(2), .done)
        XCTAssertTrue(model.canTest)
    }

    func testNothingIsTurnedOnBeforeItArrived() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        model.address = " \n\(typed)/这里改成你自己的推送内容 \n"
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        XCTAssertTrue(server.requests("PUT", "push").isEmpty)
        let test = try body(server.requests("POST", "test").last)
        XCTAssertEqual(test["url"] as? String, typed)
        XCTAssertEqual(test["language"] as? String, "zh-Hant")

        await model.arrived()
        XCTAssertEqual(model.page, .on)
        let put = try body(server.requests("PUT", "push").last)
        XCTAssertEqual(put["url"] as? String, test["url"] as? String)
        XCTAssertEqual(put["msg"] as? Bool, true)
        XCTAssertEqual(put["death"] as? Bool, false)
    }

    func testAnAddressThatCannotBeOneIsNotSent() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        for wrong in ["api.day.app", "http://api.day.app/key", "https://api.day.app/", "https:///key", "https://api .day.app/key"] {
            model.address = wrong
            await model.sendTest()
            XCTAssertEqual(model.problem, .badAddress, wrong)
            XCTAssertEqual(model.page, .setup, wrong)
        }
        XCTAssertTrue(server.requests("POST", "test").isEmpty)
        XCTAssertEqual(model.stepState(2), .current)
        model.address = typed
        XCTAssertNil(model.problem)
    }

    /// The button on the home page of Bark copies a whole command.
    func testTheCommandBarkCopiesIsPastedAsItsAddress() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        let command = "curl -X GET '\(typed)/title/body?group=example&ttl=600'"
        model.paste(command)
        XCTAssertEqual(model.address, typed)
        // Pasted with the keyboard it stays, and only the address is sent.
        model.address = command
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(try body(server.requests("POST", "test").last)["url"] as? String, typed)
        await model.arrived()
        XCTAssertEqual(try body(server.requests("PUT", "push").last)["url"] as? String, typed)
    }

    func testATextWithoutAnAddressIsPastedAsItIs() async {
        let model = await notice(FakeServer(), answer: off())
        model.paste(" api.day.app\n")
        XCTAssertEqual(model.address, "api.day.app")
    }

    // MARK: Too many tests

    private func limited(_ server: FakeServer, answer: String, clock: TestClock) async -> NoticeModel {
        server.reply("GET", "push", 200, answer)
        server.reply("POST", "test", 429, #"{"error":"rate_limited"}"#, retryAfter: 40)
        server.reply("PUT", "push", 204)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en", now: { clock.now })
        await model.load()
        return model
    }

    func testTooManyTestsCountDown() async {
        let server = FakeServer()
        let clock = TestClock()
        let model = await limited(server, answer: off(), clock: clock)
        model.address = typed
        await model.sendTest()
        XCTAssertEqual(model.secondsLeft, 40)
        XCTAssertNil(model.problem)
        XCTAssertFalse(model.canTest)
        XCTAssertFalse(model.busy)
        // Neither leaving the page nor another address ends the wait.
        model.leave()
        model.address = "https://other.example/KeyOther"
        clock.advance(39)
        model.refresh()
        XCTAssertEqual(model.secondsLeft, 1)
        await model.sendTest()
        XCTAssertEqual(server.requests("POST", "test").count, 1)
        clock.advance(1)
        model.refresh()
        XCTAssertEqual(model.secondsLeft, 0)
        XCTAssertTrue(model.canTest)
        server.reply("POST", "test", 204)
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
    }

    func testTheLimitKeepsThePageOfTheTestBefore() async throws {
        let server = FakeServer()
        let model = await limited(server, answer: off(), clock: TestClock())
        server.reply("POST", "test", 204)
        model.address = typed
        await model.sendTest()
        server.reply("POST", "test", 429, retryAfter: 40)
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.secondsLeft, 40)
        await model.arrived()
        XCTAssertEqual(model.page, .on)
        XCTAssertEqual(try body(server.requests("PUT", "push").last)["url"] as? String, typed)
    }

    func testTheRowOfAnotherTestCountsDownToo() async {
        let server = FakeServer()
        let model = await limited(server, answer: settings(), clock: TestClock())
        await model.sendTest()
        XCTAssertEqual(model.page, .on)
        XCTAssertFalse(model.rowSent)
        XCTAssertFalse(model.canRepeatTest)
        XCTAssertNil(model.problem)
    }

    func testALimitThatDoesNotSayHowLongIsAFailure() async {
        let server = FakeServer()
        let model = await limited(server, answer: off(), clock: TestClock())
        server.reply("POST", "test", 429)
        model.address = typed
        await model.sendTest()
        XCTAssertEqual(model.problem, .testFailed)
        XCTAssertTrue(model.canTest)
    }

    func testARefusedTestSaysSo() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        server.reply("POST", "test", 502, #"{"error":"push_failed"}"#)
        model.address = typed
        await model.sendTest()
        XCTAssertEqual(model.problem, .testFailed)
        XCTAssertEqual(model.page, .setup)
        XCTAssertFalse(model.busy)
        server.reply("POST", "test", 400, #"{"error":"bad_url"}"#)
        await model.sendTest()
        XCTAssertEqual(model.problem, .badAddress)
    }

    func testAnotherTestOfTheSameAddressStaysOnThePage() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        let pauses = Pauses()
        model.pause = { try await pauses.pause($0) }
        await model.sendTest()
        XCTAssertEqual(model.page, .on)
        XCTAssertTrue(model.rowSent)
        XCTAssertNil(try body(server.requests("POST", "test").last)["url"])
        await waitFor("the three seconds") { pauses.durations == [.seconds(3)] }
        pauses.end()
        await waitFor("the row to go back") { !model.rowSent }
    }

    func testLeavingAChangeOfAddressKeepsTheOldOne() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        model.changeAddress()
        XCTAssertEqual(model.page, .edit)
        XCTAssertEqual(model.address, "")
        model.address = typed
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        XCTAssertFalse(model.back(), "leaves the change, not the page")
        XCTAssertEqual(model.page, .on)
        XCTAssertTrue(server.requests("PUT", "push").isEmpty)
        XCTAssertTrue(model.back())
    }

    func testAnAnswerForAScreenThatWasLeftIsDropped() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        model.address = typed
        server.hold("POST")
        let sending = Task { await model.sendTest() }
        await waitFor("the test") { !server.requests("POST", "test").isEmpty }
        XCTAssertTrue(model.busy)
        model.leave()
        XCTAssertFalse(model.busy)
        server.release()
        await sending.value
        XCTAssertEqual(model.page, .setup)
    }

    func testAnAddressThatStoppedWorkingIsShown() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings("failed"))
        XCTAssertEqual(model.page, .bad)
        XCTAssertEqual(model.address, "https://old.example/KeyOld")
        XCTAssertTrue(model.addressMarked)
        model.address = typed
        XCTAssertFalse(model.addressMarked)
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        await model.arrived()
        XCTAssertEqual(model.page, .on)
        XCTAssertEqual(try body(server.requests("PUT", "push").last)["url"] as? String, typed)
    }

    func testASaveThatFailsAfterTheTestStaysThere() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        model.address = typed
        await model.sendTest()
        server.reply("PUT", "push", 500)
        await model.arrived()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.problem, .notSaved)
    }

    // MARK: Switches

    func testASwitchThatIsNotSavedJumpsBack() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("PUT", "push", 500)
        model.toggle(\.death)
        XCTAssertTrue(model.settings.death, "moves at once")
        await model.saved()
        XCTAssertFalse(model.settings.death)
        XCTAssertEqual(model.problem, .notSaved)
    }

    func testSwitchesInARowEndAsTheServerDoes() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.hold("PUT")
        model.toggle(\.death)
        await waitFor("the first save") { server.requests("PUT", "push").count == 1 }
        model.toggle(\.death)
        model.toggle(\.msg)
        // Long enough for a save that does not wait its turn to go out.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.requests("PUT", "push").count, 1, "one after the other")
        server.release()
        await model.saved()
        let put = try body(server.requests("PUT", "push").last)
        XCTAssertEqual(put["death"] as? Bool, false)
        XCTAssertEqual(put["msg"] as? Bool, false)
        XCTAssertNil(put["url"])
        XCTAssertFalse(model.settings.death)
        XCTAssertFalse(model.settings.msg)
    }

    func testAnOlderAnswerDoesNotUndoASwitch() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.hold("GET")
        let loading = Task { await model.load() }
        await waitFor("the question") { server.requests("GET", "push").count == 2 }
        model.toggle(\.death)
        await model.saved()
        server.release()
        await loading.value
        XCTAssertTrue(model.settings.death)
    }

    func testTurningOffDeletesAndForgetsTheAddress() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings(followed: [sam]))
        await model.turnOff()
        XCTAssertEqual(server.requests("DELETE", "push").count, 1)
        XCTAssertEqual(model.page, .setup)
        XCTAssertEqual(model.address, "")
        XCTAssertEqual(model.settings, PushSettings())
        XCTAssertEqual(model.stepState(0), .current)
    }

    func testTurningOffThatFailsStaysOn() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("DELETE", "push", 500)
        await model.turnOff()
        XCTAssertEqual(model.page, .on)
        XCTAssertEqual(model.problem, .notSaved)
    }

    func testAtMostFiftyPlayersAreFollowed() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        let crowd = (0..<60).map { Fixtures.player(UUID().uuidString, "P\($0)") }
        model.follow(crowd)
        await model.saved()
        XCTAssertEqual(model.settings.followed.count, 50)
        XCTAssertEqual((try body(server.requests("PUT", "push").last)["followed"] as? [Any])?.count, 50)
        let before = server.requests("PUT", "push").count
        model.follow(model.settings.followed)
        await model.saved()
        XCTAssertEqual(server.requests("PUT", "push").count, before, "nothing changed")
    }

    // MARK: Answers that are lost

    /// The settings as the server has them after a change that came through.
    private func withDeath() -> String {
        settings().replacingOccurrences(of: #""death":false"#, with: #""death":true"#)
    }

    func testASwitchThatArrivedThoughItsAnswerDidNot() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("PUT", "push", 504)
        server.reply("GET", "push", 200, withDeath())
        model.toggle(\.death)
        await model.saved()
        XCTAssertTrue(model.settings.death)
        XCTAssertNil(model.problem)
    }

    func testAnAddressThatArrivedThoughItsAnswerDidNot() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        model.address = "\(typed)/words"
        await model.sendTest()
        server.reply("PUT", "push", 504)
        // The server keeps the address without the words behind the key.
        server.reply("GET", "push", 200, settings(url: typed))
        await model.arrived()
        XCTAssertEqual(model.page, .on)
        XCTAssertNil(model.problem)
    }

    func testAChangeOfAddressThatDidNotArriveIsNotTakenForSaved() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        model.changeAddress()
        model.address = typed
        await model.sendTest()
        server.reply("PUT", "push", 504)
        await model.arrived()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.problem, .notSaved)
    }

    func testTurningOffThatArrivedThoughItsAnswerDidNot() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("DELETE", "push", 504)
        server.reply("GET", "push", 200, off())
        await model.turnOff()
        XCTAssertEqual(model.page, .setup)
        XCTAssertNil(model.problem)
    }

    /// A lost answer must not take back what was switched after it.
    func testALostAnswerLeavesLaterSwitchesAlone() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("PUT", "push", 504)
        server.hold("PUT")
        model.toggle(\.death)
        await waitFor("the first save") { server.requests("PUT", "push").count == 1 }
        model.toggle(\.msg)
        server.reply("GET", "push", 200, withDeath())
        server.release()
        await waitFor("the second save") { server.requests("PUT", "push").count == 2 }
        let put = try body(server.requests("PUT", "push").last)
        XCTAssertEqual(put["death"] as? Bool, true)
        XCTAssertEqual(put["msg"] as? Bool, false)
        await model.saved()
    }

    // MARK: Nobody knows what the server has

    /// The first save gets no answer, and neither does any question after it. `later` is what the
    /// saves after it get, and `kept` whether the server stored those without an answer.
    private func checkDoubt(
        _ what: String, later: Int, kept: Bool,
        _ switches: [WritableKeyPath<PushSettings, Bool>],
        afterwards: [WritableKeyPath<PushSettings, Bool>] = []
    ) async throws {
        let label = "\(what), later \(later), kept \(kept)"
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("GET", "push", 504)
        server.reply("PUT", "push", 504)
        server.hold("PUT")
        for (index, key) in switches.enumerated() {
            model.toggle(key)
            if index == 0 { await waitFor("the first save") { server.requests("PUT", "push").count == 1 } }
        }
        // The held save has its answer already.
        server.reply("PUT", "push", later)
        server.release()
        await model.saved()
        for key in afterwards { model.toggle(key) }
        await model.saved()

        let puts = server.requests("PUT", "push")
        var stored = PushSettings()
        for (index, put) in puts.enumerated() where kept || (index > 0 && later == 204) {
            let sent = try body(put)
            stored.death = try XCTUnwrap(sent["death"] as? Bool)
            stored.msg = try XCTUnwrap(sent["msg"] as? Bool)
        }
        let same = model.settings.death == stored.death && model.settings.msg == stored.msg
        XCTAssertTrue(same || model.problem == .notSaved, "differs without saying so: \(label)")
        if later == 204 && puts.count > 1 {
            XCTAssertTrue(same, label)
            XCTAssertNil(model.problem, label)
        }
        // What may differ from the server is sent, even if it looks the same as before.
        if !switches.dropFirst().isEmpty || !afterwards.isEmpty {
            XCTAssertGreaterThan(puts.count, 1, label)
        }
    }

    func testSwitchesWhileNobodyKnowsWhatTheServerHas() async throws {
        for later in [204, 504] {
            for kept in [true, false] {
                try await checkDoubt("one", later: later, kept: kept, [\.death])
                try await checkDoubt("one twice", later: later, kept: kept, [\.death, \.death])
                try await checkDoubt("two", later: later, kept: kept, [\.death, \.msg])
                try await checkDoubt(
                    "again after the failure", later: later, kept: kept, [\.death],
                    afterwards: [\.death])
                try await checkDoubt(
                    "on and off after the failure", later: later, kept: kept, [\.death],
                    afterwards: [\.death, \.death])
            }
        }
    }

    func testTheDoubtIsShownUntilTheServerAnswers() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("PUT", "push", 504)
        server.reply("GET", "push", 504)
        model.toggle(\.death)
        await model.saved()
        model.leave()
        XCTAssertEqual(model.problem, .notSaved, "still unknown after the page was left")
        server.reply("GET", "push", 200, settings())
        await model.load()
        XCTAssertNil(model.problem)
        // Known again, so what is the same is not sent.
        model.toggle(\.death)
        model.toggle(\.death)
        await model.saved()
        XCTAssertEqual(server.requests("PUT", "push").count, 1)
    }

    /// `answer` is what the server says once it can be reached, with the page still open.
    private func problemAfter(
        _ answer: String, from first: String? = nil, _ change: (NoticeModel) async -> Void
    ) async -> NoticeProblem? {
        let server = FakeServer()
        let model = await notice(server, answer: first ?? settings())
        for method in ["GET", "PUT", "DELETE"] { server.reply(method, "push", 504) }
        await change(model)
        await model.saved()
        XCTAssertEqual(model.problem, .notSaved)
        server.reply("GET", "push", 200, answer)
        await model.load()
        return model.problem
    }

    func testAChangeThatWasSavedAfterAllIsNoLongerAProblem() async {
        let death = await problemAfter(withDeath()) { $0.toggle(\.death) }
        XCTAssertNil(death)
        let turnedOff = await problemAfter(off()) { await $0.turnOff() }
        XCTAssertNil(turnedOff)
        let address = typed
        let arrived = await problemAfter(settings(url: typed), from: off()) {
            $0.address = address
            await $0.sendTest()
            await $0.arrived()
        }
        XCTAssertNil(arrived)
    }

    func testAChangeThatWasNotSavedStaysAProblem() async {
        let death = await problemAfter(settings()) { $0.toggle(\.death) }
        XCTAssertEqual(death, .notSaved)
        // Off is what was wanted last, though the first change got through.
        let back = await problemAfter(withDeath()) {
            $0.toggle(\.death)
            await $0.saved()
            $0.toggle(\.death)
            $0.toggle(\.death)
        }
        XCTAssertEqual(back, .notSaved)
        let turnedOff = await problemAfter(settings()) { await $0.turnOff() }
        XCTAssertEqual(turnedOff, .notSaved)
        let address = typed
        let arrived = await problemAfter(settings()) {
            $0.changeAddress()
            $0.address = address
            await $0.sendTest()
            await $0.arrived()
        }
        XCTAssertEqual(arrived, .notSaved, "the server still has the old address")
    }

    /// On the page that asks whether the test arrived, after yes was said and nothing answered.
    private func unansweredYes(_ server: FakeServer, from first: String) async -> NoticeModel {
        let model = await notice(server, answer: first)
        if model.page == .on { model.changeAddress() }
        model.address = typed
        await model.sendTest()
        for method in ["GET", "PUT"] { server.reply(method, "push", 504) }
        await model.arrived()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.problem, .notSaved)
        return model
    }

    func testANewAddressThatWasSavedAfterAllLeadsToTheSettings() async {
        let server = FakeServer()
        let model = await unansweredYes(server, from: off())
        server.reply("GET", "push", 200, settings(url: typed))
        await model.load()
        XCTAssertEqual(model.page, .on)
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.address, "")
    }

    func testAChangedAddressThatWasSavedAfterAllLeadsToTheSettings() async {
        let server = FakeServer()
        let model = await unansweredYes(server, from: settings())
        server.reply("GET", "push", 200, settings(url: typed))
        await model.load()
        XCTAssertEqual(model.page, .on)
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.address, "")
    }

    func testAnAddressThatWasNotSavedStaysOnItsPage() async {
        for first in [off(), settings()] {
            let server = FakeServer()
            let model = await unansweredYes(server, from: first)
            server.reply("GET", "push", 200, first)
            await model.load()
            XCTAssertEqual(model.page, .sent)
            XCTAssertEqual(model.problem, .notSaved)
        }
    }

    /// The answer belongs to a page that was left, and must not move the one that is open now.
    func testALateYesDoesNotMoveAnotherPage() async {
        let server = FakeServer()
        let model = await unansweredYes(server, from: settings())
        XCTAssertFalse(model.back())
        model.changeAddress()
        let other = "https://other.example/KeyOther"
        model.address = other
        server.reply("GET", "push", 200, settings(url: typed))
        await model.load()
        XCTAssertEqual(model.page, .edit)
        XCTAssertEqual(model.address, other)
        await model.sendTest()
        await model.load()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.address, other)
    }

    /// Nor does the answer about a switch from before.
    func testASwitchThatWasSavedAfterAllDoesNotMoveThePage() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        for method in ["GET", "PUT"] { server.reply(method, "push", 504) }
        server.hold("PUT")
        model.toggle(\.death)
        await waitFor("the save") { server.requests("PUT", "push").count == 1 }
        model.changeAddress()
        model.address = typed
        await model.sendTest()
        server.release()
        await model.saved()
        XCTAssertEqual(model.problem, .notSaved)
        server.reply("GET", "push", 200, withDeath())
        await model.load()
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.address, typed)
    }

    func testAnUnansweredSaveOfTheSameAddressIsNotTakenForSaved() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings(url: typed))
        model.changeAddress()
        model.address = typed
        await model.sendTest()
        server.reply("PUT", "push", 504)
        server.reply("GET", "push", 504)
        await model.arrived()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.problem, .notSaved)
    }

    // MARK: Asking again

    func testAFirstQuestionThatFailsIsAskedAgain() async {
        let server = FakeServer()
        server.reply("GET", "push", 500)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en")
        let pauses = Pauses()
        model.pause = { try await pauses.pause($0) }
        let loading = Task { await model.load() }
        await waitFor("the first wait") { pauses.durations.count == 1 }
        server.reply("GET", "push", 200, off())
        pauses.end()
        await loading.value
        XCTAssertTrue(model.available)
        XCTAssertEqual(server.requests("GET", "push").count, 2)
    }

    func testAQuestionIsAskedThreeTimesAtMost() async {
        let server = FakeServer()
        server.reply("GET", "push", 500)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en")
        model.pause = { _ in }
        await model.load()
        XCTAssertEqual(server.requests("GET", "push").count, 3)
        XCTAssertFalse(model.available)
    }

    // MARK: A chat that waits for a name

    private func take(
        _ pending: PendingChat, online: [Player] = [], events: [ServerEvent] = [],
        link: LinkState = .online, elsewhere: Bool = false
    ) -> Player? {
        pending.take(online: online, events: events, me: me, link: link, elsewhere: elsewhere)
    }

    func testAWaitingChatOpensOnceTheNameIsThere() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .connecting))
        XCTAssertEqual(take(pending, online: [sam]), sam)
        XCTAssertNil(take(pending, online: [sam]), "only once")
    }

    func testANameNotFoundAfterLoadingIsNoLongerWaitedFor() async {
        let pending = PendingChat()
        let pauses = Pauses()
        pending.pause = { try await pauses.pause($0) }
        pending.ask(sam.uuid)
        let waiting = Task { await pending.expire() }
        await waitFor("the wait") { pauses.durations == [PendingChat.patience] }
        pauses.end()
        await waiting.value
        XCTAssertNil(take(pending, online: [sam]))
    }

    /// The wait of an earlier tap must not end that of a later one.
    func testALaterTapWaitsItsOwnTime() async {
        let pending = PendingChat()
        let pauses = Pauses()
        pending.pause = { try await pauses.pause($0) }
        pending.ask(sam.uuid)
        let waiting = Task { await pending.expire() }
        await waitFor("the wait") { pauses.durations.count == 1 }
        pending.ask(sam.uuid)
        pauses.end()
        await waiting.value
        XCTAssertEqual(take(pending, online: [sam]), sam)
    }

    func testAChatIsNotOpenedOnceThePersonDoesSomethingElse() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, elsewhere: true), "a menu, the players or pairing is open")
        XCTAssertNil(take(pending, online: [sam]))
        pending.ask(sam.uuid)
        pending.cancel()
        XCTAssertNil(take(pending, online: [sam]), "another screen was opened")
    }

    func testAKnownNameOpensOutOfReach() {
        let pending = PendingChat()
        pending.ask(kai.uuid)
        let events = [Fixtures.msg(1, from: me, to: kai)]
        XCTAssertEqual(take(pending, events: events, link: .offline), kai)
    }

    func testAChatIsNotWaitedForOnceTheServerIsLost() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .connecting))
        XCTAssertNil(take(pending, link: .offline))
        XCTAssertNil(take(pending, online: [sam]))
    }

    /// Back from the background the link may still say offline, from before the app went away.
    func testAnOfflineFromBeforeTheTapIsNotCounted() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        XCTAssertNil(take(pending, link: .connecting))
        XCTAssertEqual(take(pending, online: [sam]), sam)
        // The next tap starts over.
        let start = ContinuousClock.now
        var time = start
        pending.now = { time }
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time = start + .seconds(14)
        XCTAssertEqual(take(pending, online: [sam]), sam, "within the time")
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time += .seconds(16)
        XCTAssertNil(take(pending, online: [sam]), "too late")
    }

    /// Out of reach at the tap and for long after it: the chat must not open by itself later.
    func testAServerReachedTooLateOpensNoChat() {
        let pending = PendingChat()
        let start = ContinuousClock.now
        var time = start
        pending.now = { time }
        pending.ask(sam.uuid)
        for second in [0, 4, 8, 12] {
            time = start + .seconds(second)
            XCTAssertNil(take(pending, link: .offline))
        }
        time = start + .seconds(16)
        XCTAssertNil(take(pending, online: [sam]))
        XCTAssertNil(pending.peer, "given up")
    }

    /// Neither the app coming back, the connection nor new events give it more time.
    func testNothingStartsTheTimeAgain() {
        let pending = PendingChat()
        let start = ContinuousClock.now
        var time = start
        pending.now = { time }
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time = start + .seconds(10)
        XCTAssertNil(take(pending, link: .connecting))
        time = start + .seconds(13)
        XCTAssertNil(take(pending, link: .online))
        time = start + .seconds(14)
        XCTAssertNil(take(pending, events: [Fixtures.msg(1, from: kai, to: me)]))
        time = start + .seconds(16)
        XCTAssertNil(take(pending, online: [sam]))
    }

    func testEveryTapHasItsOwnTime() {
        let pending = PendingChat()
        let start = ContinuousClock.now
        var time = start
        pending.now = { time }
        pending.ask(kai.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time = start + .seconds(10)
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time = start + .seconds(24)
        XCTAssertEqual(take(pending, online: [kai, sam]), sam, "14 seconds after its own tap")
        pending.ask(sam.uuid)
        time = start + .seconds(40)
        XCTAssertNil(take(pending, online: [sam]), "16 seconds after its own tap")
    }

    func testAChatIsNotWaitedForByADeviceTurnedAway() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .needsPairing))
        XCTAssertNil(take(pending, online: [sam]))
    }

    // MARK: Who can be followed

    func testTheListHasThoseOnlineThenThoseSeenThenTheRestChosen() {
        let noah = Fixtures.player(UUID().uuidString, "Noah")
        let gone = Fixtures.player(UUID().uuidString, "Gone")
        let events = [
            Fixtures.msg(1, from: me, to: noah),
            Fixtures.event(2),
            Fixtures.msg(3, from: kai, to: me),
        ]
        let list = FollowList(online: [me, sam], events: events, chosen: [gone, sam], me: me)
        XCTAssertEqual(list.online, [sam])
        XCTAssertEqual(list.recent, [kai, noah, gone])
    }

    func testOnlyThirtyWereSeenRecently() {
        let events = (1...40).map { seq in
            Fixtures.msg(Int64(seq), from: Fixtures.player(UUID().uuidString, "P\(seq)"), to: me)
        }
        let list = FollowList(online: [], events: events, chosen: [], me: me)
        XCTAssertEqual(list.recent.count, 30)
        XCTAssertEqual(list.recent.first?.name, "P40")
    }

    func testTheLanguageIsThatOfTheApp() {
        XCTAssertEqual(NoticeModel.language(["zh-Hant"]), "zh-Hant")
        XCTAssertEqual(NoticeModel.language(["en"]), "en")
        XCTAssertEqual(NoticeModel.language([]), "en")
    }

    // MARK: Tapped notifications

    private let first = UUID(uuidString: Fixtures.serverID)!
    private let second = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    /// Two saved servers, the first on screen.
    private func store(_ server: FakeServer) throws -> ServerStore {
        let folder = temporaryFolder()
        let tokens = MemoryTokenStore()
        let saved = [first, second].map {
            SavedServer(id: $0, name: "S", address: Fixtures.base, player: me)
        }
        for server in saved { tokens.set("t", for: server.id) }
        try JSONEncoder().encode(ServerStore.Saved(servers: saved, selected: first))
            .write(to: folder.appending(path: "servers.json"))
        return ServerStore(directory: folder, tokens: tokens) { server.transport($0) }
    }

    private func link(_ text: String) -> AppLink { AppLink.parse(URL(string: text)!)! }

    func testAChatLinkShowsItsServer() throws {
        let server = FakeServer()
        let store = try store(server)
        store.follow(link("waypost://chat?s=\(second)&p=\(sam.uuid)"))
        XCTAssertEqual(store.model?.server.id, second)
        XCTAssertNil(store.takeLink(for: first), "not for the other server")
        XCTAssertEqual(store.takeLink(for: second), .chat(sam.uuid))
        XCTAssertNil(store.takeLink(for: second), "only once")
        XCTAssertTrue(server.requests.isEmpty, "a link sends nothing")
    }

    func testAFeedLinkOfTheServerOnScreen() throws {
        let store = try store(FakeServer())
        store.follow(link("waypost://feed?s=\(first)"))
        XCTAssertEqual(store.takeLink(for: first), .feed)
    }

    func testALinkOfARemovedServerIsIgnored() throws {
        let store = try store(FakeServer())
        store.follow(link("waypost://feed?s=\(UUID())"))
        XCTAssertNil(store.linked)
        XCTAssertEqual(store.model?.server.id, first)
    }

    func testPairingIsNotInterrupted() throws {
        let store = try store(FakeServer())
        store.pairing = PairPrefill()
        store.follow(link("waypost://chat?s=\(second)&p=\(sam.uuid)"))
        XCTAssertNil(store.linked)
        XCTAssertEqual(store.model?.server.id, first)
    }

    func testAPairingLinkOnlyFillsTheForm() throws {
        let server = FakeServer()
        let store = try store(server)
        store.follow(link("waypost://pair?u=https%3A%2F%2Fa.example&c=ABCD2345"))
        XCTAssertEqual(store.pairing?.code, "ABCD2345")
        XCTAssertTrue(server.requests.isEmpty)
    }

    /// The settings of one server never show up with another.
    func testEveryServerHasItsOwnSettings() throws {
        let store = try store(FakeServer())
        let one = try XCTUnwrap(store.notice)
        one.address = typed
        store.select(second)
        let two = try XCTUnwrap(store.notice)
        XCTAssertFalse(one === two)
        XCTAssertEqual(two.address, "")
        store.select(first)
        XCTAssertTrue(store.notice === one)
    }

    func testPairingAgainStartsWithNewSettings() async throws {
        let server = FakeServer()
        let store = try store(server)
        let before = try XCTUnwrap(store.notice)
        before.address = typed
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "new", player: me))
        try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
        let after = try XCTUnwrap(store.notice)
        XCTAssertFalse(after === before)
        XCTAssertEqual(after.address, "")
    }

    /// A link closes the list of players to follow, which must not send what was not finished.
    func testAListClosedByALinkIsNotSaved() async throws {
        let server = FakeServer()
        server.reply("GET", "push", 200, settings())
        server.reply("PUT", "push", 204)
        let store = try store(server)
        let model = try XCTUnwrap(store.notice)
        await model.load()
        let visit = model.visit
        store.follow(link("waypost://feed?s=\(first)"))
        model.follow([sam], since: visit)
        await model.saved()
        XCTAssertTrue(server.requests("PUT", "push").isEmpty)
        model.follow([sam], since: model.visit)
        await model.saved()
        XCTAssertEqual(server.requests("PUT", "push").count, 1)
    }

    func testTheNameOfTheOtherPlayerComesFromThePhone() {
        let events = [Fixtures.msg(1, from: me, to: kai)]
        XCTAssertEqual(LinkedPlayer.find(kai.uuid, online: [], events: events, me: me), kai)
        XCTAssertEqual(LinkedPlayer.find(sam.uuid, online: [sam], events: [], me: me), sam)
        XCTAssertNil(LinkedPlayer.find(sam.uuid, online: [], events: events, me: me))
        XCTAssertNil(LinkedPlayer.find(me.uuid, online: [me], events: events, me: me))
    }
}
