import WaypostKit
import XCTest

@testable import Waypost

final class ScreenTests: XCTestCase {
    private let me = Fixtures.alex
    private let sam = Fixtures.sam
    private let kai = Fixtures.kai

    // MARK: Times

    func testTimesAreAlwaysOnA24HourClock() {
        let zone = TimeZone(secondsFromGMT: 8 * 3600)!
        // 16:00, 01:04, 13:22 and 15:59 UTC.
        let times = [(16, 0), (1, 4), (13, 22), (15, 59)].map { Int64(($0 * 60 + $1) * 60_000) }
        XCTAssertEqual(
            times.map { ClockTime.text($0, timeZone: zone) }, ["00:00", "09:04", "21:22", "23:59"])
    }

    // MARK: What counts as on screen

    func testOnlyTheFeedAndAnOpenChatAreRead() {
        XCTAssertEqual(Place(tab: .feed).screen(gated: false), .feed)
        XCTAssertEqual(Place(tab: .home).screen(gated: false), .other)
        XCTAssertEqual(Place(tab: .messages).screen(gated: false), .other)
        XCTAssertEqual(Place(tab: .home, chat: .player(sam)).screen(gated: false), .chat(sam.uuid))
        XCTAssertEqual(Place(tab: .feed, chat: .player(sam)).screen(gated: false), .chat(sam.uuid))
        XCTAssertEqual(Place(tab: .feed, chat: .new(UUID())).screen(gated: false), .other)
    }

    func testNothingIsReadBehindTheGate() {
        XCTAssertEqual(Place(tab: .feed).screen(gated: true), .other)
        XCTAssertEqual(Place(tab: .feed, chat: .player(sam)).screen(gated: true), .other)
    }

    func testNothingIsReadBehindTheNotifications() {
        XCTAssertEqual(Place(tab: .feed, notice: true).screen(gated: false), .other)
    }

    func testOpeningTheNotificationsClosesTheChat() {
        var place = Place(tab: .feed, chat: .player(sam))
        place.openNotice()
        XCTAssertNil(place.chat)
        XCTAssertTrue(place.notice)
    }

    func testALinkShowsItsTabWithNothingOverIt() {
        var place = Place(tab: .home, chat: .player(sam), notice: true)
        place.show(.chat(sam.uuid))
        XCTAssertEqual(place, Place(tab: .messages))
        place.notice = true
        place.show(.feed)
        XCTAssertEqual(place, Place(tab: .feed))
    }

    func testNoUnreadCountShowsWhileOutOfReach() {
        XCTAssertEqual(Unread.shown(3, link: .online), 3)
        XCTAssertEqual(Unread.shown(3, link: .connecting), 3)
        XCTAssertEqual(Unread.shown(3, link: .offline), 0)
    }

    func testALateAnswerOnlyMovesTheScreenItCameFrom() {
        let id = UUID()
        XCTAssertTrue(Place(chat: .new(id)).isStillWriting(id))
        XCTAssertFalse(Place(chat: .new(UUID())).isStillWriting(id))
        XCTAssertFalse(Place().isStillWriting(id))
        XCTAssertFalse(Place(chat: .player(sam)).isStillWriting(id))
    }

    // MARK: Picking a player

    func testThePartnerOfAnEventIsTheOtherSide() {
        XCTAssertEqual(Partner.of(Fixtures.msg(1, from: sam, to: me), me: me), sam)
        XCTAssertEqual(Partner.of(Fixtures.msg(2, from: me, to: kai), me: me), kai)
        XCTAssertEqual(Partner.of(Fixtures.event(3), me: me), sam)
        XCTAssertNil(Partner.of(Fixtures.event(4), me: sam))
        XCTAssertNil(Partner.of(Fixtures.msg(5, from: me, to: me), me: me))
    }

    func testPickingOnTheFeedFillsTheFieldUnlessOffline() {
        XCTAssertTrue(Partner.fillsField(tab: .feed, link: .online))
        XCTAssertTrue(Partner.fillsField(tab: .feed, link: .connecting))
        XCTAssertFalse(Partner.fillsField(tab: .feed, link: .offline))
        XCTAssertFalse(Partner.fillsField(tab: .home, link: .online))
        XCTAssertFalse(Partner.fillsField(tab: .messages, link: .online))
    }

    // MARK: The sofa

    func testTheSofaSeatsThreeAndCountsTheRest() {
        let four = [me, sam, kai, Fixtures.player("00000000-0000-0000-0000-000000000001", "Mia")]
        XCTAssertEqual(SofaSeats([]).players, [])
        XCTAssertEqual(SofaSeats([]).more, 0)
        XCTAssertEqual(SofaSeats(Array(four.prefix(3))).players, [me, sam, kai])
        XCTAssertEqual(SofaSeats(Array(four.prefix(3))).more, 0)
        XCTAssertEqual(SofaSeats(four).players, [me, sam, kai])
        XCTAssertEqual(SofaSeats(four).more, 1)
    }

    // MARK: The compose field

    func testAPrivateFieldStartsWithACommandAndAName() {
        XCTAssertTrue(ComposeRules.isPrivate("/msg Sam "))
        XCTAssertTrue(ComposeRules.isPrivate("/msg Sam hello"))
        XCTAssertFalse(ComposeRules.isPrivate("/msg "))
        XCTAssertFalse(ComposeRules.isPrivate("/msg Sam"))
        XCTAssertFalse(ComposeRules.isPrivate("hello /msg Sam "))
        XCTAssertFalse(ComposeRules.isPrivate("/give me"))
    }

    private func problem(
        _ message: OutgoingMessage?, offline: Bool = false, wait: Int = 0,
        rejection: Rejection? = nil
    ) -> ComposeProblem? {
        ComposeProblem(
            message: message, offline: offline, secondsLeft: wait, rejection: rejection, limit: 256)
    }

    func testTheRedRowSaysWhyNothingCanBeSent() {
        let long = String(repeating: "a", count: 258)
        XCTAssertNil(problem(nil))
        XCTAssertNil(problem(.chat("hi")))
        XCTAssertEqual(problem(.unsupportedCommand), .unsupported)
        XCTAssertEqual(problem(.chat(long)), .overLimit(2))
        XCTAssertEqual(problem(.msg(to: "Sam", text: long)), .overLimit(2))
        XCTAssertEqual(problem(.chat("hi"), wait: 5), .tooFast)
        XCTAssertEqual(problem(.chat("hi"), rejection: .rateLimited), .tryLater)
        XCTAssertEqual(problem(.chat("hi"), rejection: .tooLong), .tooLong)
    }

    func testTheRedRowIsHiddenWhileOffline() {
        XCTAssertNil(problem(.unsupportedCommand, offline: true, wait: 5, rejection: .tooLong))
    }

    func testTooLongIsSaidBeforeTheWait() {
        let long = String(repeating: "a", count: 258)
        XCTAssertEqual(problem(.chat(long), wait: 5), .overLimit(2))
    }

    // MARK: Failed bubbles

    func testEachFailureHasItsOwnWayOut() {
        XCTAssertEqual(BubbleAction(.undelivered, retries: true), .retry)
        XCTAssertEqual(BubbleAction(.rejected, retries: false), .editRejected)
        XCTAssertEqual(BubbleAction(.unknownPlayer, retries: false), .editUnknown)
        XCTAssertEqual(BubbleAction(.unknownPlayer, retries: true), .retryUnknown)
    }

    // MARK: A new private message

    func testSuggestionsAreOthersOnlineWhoseNameStartsWithWhatWasTyped() {
        let online = [me, sam, kai]
        XCTAssertEqual(NewChat.suggestions("", online: online, me: me), [sam, kai])
        XCTAssertEqual(NewChat.suggestions("s", online: online, me: me), [sam])
        XCTAssertEqual(NewChat.suggestions("am", online: online, me: me), [])
        XCTAssertEqual(NewChat.suggestions("Al", online: online, me: me), [])
    }

    func testTheConversationOfASentMessageIsReadFromItsEvent() {
        func own(_ seq: Int64, to: Player, _ text: String, source: String = "app") -> ServerEvent {
            let json = #"{"seq":\#(seq),"time":1,"type":"msg","source":"\#(source)","player":{"uuid":"\#(me.uuid)","name":"Alex"},"to":{"uuid":"\#(to.uuid)","name":"\#(to.name)"},"text":"\#(text)"}"#
            return try! JSONDecoder().decode(ServerEvent.self, from: Data(json.utf8))
        }
        let events = [
            own(3, to: sam, "hello"),
            own(5, to: kai, "other"),
            own(6, to: sam, "hello", source: "game"),
            Fixtures.msg(7, from: sam, to: me, text: "hello"),
            own(8, to: kai, "hello"),
        ]
        XCTAssertEqual(NewChat.receiver(of: "hello", after: 4, in: events, me: me), kai)
        XCTAssertNil(NewChat.receiver(of: "hello", after: 8, in: events, me: me))
    }

    func testTheConversationWithATypedNameHoldsWhatFailedForIt() {
        func failed(_ name: String, peer: UUID? = nil, from origin: DraftKey = .newMessage) -> FailedMessage {
            FailedMessage(
                message: .msg(to: name, text: "hi"), peer: peer, origin: origin,
                failure: .unknownPlayer, after: 0)
        }
        let own = failed("Mia")
        let all = [failed("Bob"), own, failed("Mia", peer: sam.uuid), failed("Mia", from: .feed)]
        XCTAssertEqual(NewChat.failed(all, to: "Mia"), [own])
        XCTAssertEqual(NewChat.failed(all, to: "Nobody"), [])
    }

    func testOnlyAMessageOfTheAppNamesTheReceiver() {
        let json = #"{"seq":3,"time":1,"type":"chat","source":"app","player":{"uuid":"\#(me.uuid)","name":"Alex"},"to":{"uuid":"\#(sam.uuid)","name":"Sam"},"text":"hello"}"#
        let event = try! JSONDecoder().decode(ServerEvent.self, from: Data(json.utf8))
        XCTAssertNil(NewChat.receiver(of: "hello", after: 0, in: [event], me: me))
    }

    /// The server takes `§` and control characters out of what it passes on.
    func testTheReceiverIsFoundThoughTheServerCleanedTheText() {
        let json = #"{"seq":3,"time":1,"type":"msg","source":"app","player":{"uuid":"\#(me.uuid)","name":"Alex"},"to":{"uuid":"\#(sam.uuid)","name":"Sam"},"text":"hello"}"#
        let event = try! JSONDecoder().decode(ServerEvent.self, from: Data(json.utf8))
        XCTAssertEqual(NewChat.receiver(of: "hel\u{a7}lo\u{7}", after: 0, in: [event], me: me), sam)
    }

    // MARK: The avatar of a name

    func testANameGetsTheSameStandInEveryTime() {
        let mia = Player.standIn(named: "Mia")
        XCTAssertEqual(mia.name, "Mia")
        XCTAssertEqual(mia, Player.standIn(named: "Mia"))
        XCTAssertNotEqual(mia.uuid, Player.standIn(named: "Bob").uuid)
        XCTAssertEqual(Player.standIn(named: "a\"b\\c").name, "a\"b\\c")
    }

    // MARK: Staying at the end of a list

    /// A list of `content` points seen through `visible` points, `hidden` of them below the view.
    private func list(_ content: CGFloat, seen visible: CGFloat = 500, hidden: CGFloat = 0) -> ScrollPlace {
        ScrollPlace(content: content, visible: visible, top: content - visible - hidden, bottom: content - hidden)
    }

    func testAReaderAtTheEndStaysThereWhenSomethingMovesTheEnd() {
        var follow = BottomFollow()
        // A new row, then the error row or the keyboard taking height, then the field growing.
        XCTAssertTrue(follow.changed(from: list(900), to: list(960, hidden: 60)))
        XCTAssertTrue(follow.changed(from: list(960), to: list(960, seen: 440, hidden: 60)))
        XCTAssertTrue(follow.changed(from: list(960, seen: 440), to: list(960, seen: 420, hidden: 20)))
        XCTAssertTrue(follow.follows)
    }

    func testNothingJumpsWhileTheEndIsInSight() {
        var follow = BottomFollow()
        XCTAssertFalse(follow.changed(from: list(900), to: list(900, seen: 600)))
        XCTAssertFalse(follow.changed(from: list(100), to: list(160)))
    }

    func testAReaderWhoScrolledUpIsNotPulledDown() {
        var follow = BottomFollow()
        XCTAssertFalse(follow.changed(from: list(900), to: list(900, hidden: 200)))
        XCTAssertFalse(follow.follows)
        XCTAssertFalse(follow.changed(from: list(900, hidden: 200), to: list(960, hidden: 260)))
        XCTAssertFalse(follow.changed(from: list(960, hidden: 260), to: list(960, seen: 400, hidden: 360)))
        // Older rows arriving above.
        XCTAssertFalse(follow.changed(from: list(960, seen: 400, hidden: 360), to: list(2000, seen: 400, hidden: 360)))
    }

    func testScrollingBackToTheEndFollowsAgain() {
        var follow = BottomFollow()
        _ = follow.changed(from: list(900), to: list(900, hidden: 200))
        XCTAssertFalse(follow.changed(from: list(900, hidden: 200), to: list(900, hidden: 30)))
        XCTAssertTrue(follow.follows)
        XCTAssertTrue(follow.changed(from: list(900, hidden: 30), to: list(960, hidden: 90)))
    }

    func testNothingJumpsUnderAFinger() {
        var follow = BottomFollow()
        follow.hold()
        XCTAssertFalse(follow.stays)
        // Still at the end while the finger rests there.
        XCTAssertFalse(follow.changed(from: list(900), to: list(900, hidden: 10)))
        XCTAssertFalse(follow.changed(from: list(900, hidden: 10), to: list(960, hidden: 70)))
        XCTAssertFalse(follow.stays)
    }

    /// The list still glides when it reaches the end, and a row arrives before it comes to rest.
    func testARowThatArrivesWhileTheListGlidesAtTheEndIsStillFollowed() {
        var follow = BottomFollow()
        follow.hold()
        _ = follow.changed(from: list(900, hidden: 200), to: list(900))
        XCTAssertFalse(follow.changed(from: list(900), to: list(976, hidden: 76)))
        XCTAssertFalse(follow.changed(from: list(976, hidden: 76), to: list(1052, hidden: 152)))
        XCTAssertTrue(follow.release(at: list(1052, hidden: 152)))
        XCTAssertTrue(follow.stays)
    }

    func testTheViewShrinkingUnderAFingerIsMadeUpForToo() {
        var follow = BottomFollow()
        follow.hold()
        XCTAssertFalse(follow.changed(from: list(960), to: list(960, seen: 440, hidden: 60)))
        XCTAssertTrue(follow.release(at: list(960, seen: 440, hidden: 60)))
        XCTAssertTrue(follow.stays)
    }

    func testAReaderWhoScrollsUpAfterARowArrivedIsNotPulledDown() {
        var follow = BottomFollow()
        follow.hold()
        _ = follow.changed(from: list(900), to: list(976, hidden: 76))
        _ = follow.changed(from: list(976, hidden: 76), to: list(976, hidden: 200))
        XCTAssertFalse(follow.release(at: list(976, hidden: 200)))
        XCTAssertFalse(follow.follows)
    }

    func testAReaderAboveTheEndWhenTheRowArrivedStaysThere() {
        var follow = BottomFollow()
        follow.hold()
        _ = follow.changed(from: list(900, hidden: 60), to: list(976, hidden: 136))
        // Down to where the end used to be, which is not the end.
        _ = follow.changed(from: list(976, hidden: 136), to: list(976, hidden: 76))
        XCTAssertFalse(follow.release(at: list(976, hidden: 76)))
        XCTAssertFalse(follow.follows)
    }

    func testAReaderWhoReachedTheNewEndAndThenScrolledUpIsNotPulledDown() {
        var follow = BottomFollow()
        follow.hold()
        _ = follow.changed(from: list(900), to: list(976, hidden: 76))
        _ = follow.changed(from: list(976, hidden: 76), to: list(976))
        _ = follow.changed(from: list(976), to: list(976, hidden: 70))
        XCTAssertFalse(follow.release(at: list(976, hidden: 70)))
        XCTAssertFalse(follow.follows)
    }

    func testARowThatArrivedBeforeTheTouchDoesNotPullTheReaderDown() {
        var follow = BottomFollow()
        // The list kept up with it by itself.
        _ = follow.changed(from: list(900), to: list(976))
        follow.hold()
        _ = follow.changed(from: list(976), to: list(976, hidden: 70))
        XCTAssertFalse(follow.release(at: list(976, hidden: 70)))
        XCTAssertFalse(follow.follows)
    }

    /// What moved the end during one touch says nothing about the next.
    func testTheNextTouchStartsAfresh() {
        var follow = BottomFollow()
        follow.hold()
        _ = follow.changed(from: list(900), to: list(976, hidden: 76))
        _ = follow.release(at: list(976, hidden: 76))
        follow.hold()
        XCTAssertFalse(follow.release(at: list(976, hidden: 70)))
        XCTAssertFalse(follow.follows)
    }

    func testLettingGoAtTheEndFollowsAgain() {
        var follow = BottomFollow()
        follow.hold()
        XCTAssertFalse(follow.follows)
        // Nothing moved the end, so there is nothing to jump to.
        XCTAssertFalse(follow.release(at: list(900, hidden: 8)))
        XCTAssertTrue(follow.stays)
    }

    /// Going idle after a scroll of our own is not the reader letting go.
    func testComingToRestWithoutAFingerChangesNothing() {
        var follow = BottomFollow()
        XCTAssertFalse(follow.release(at: list(900, hidden: 200)))
        XCTAssertTrue(follow.follows)
    }
}
