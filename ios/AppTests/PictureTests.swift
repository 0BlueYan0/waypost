import SwiftUI
import WaypostKit
import XCTest

@testable import Waypost

/// Draws the scenery into the screenshots of a test run. The app only shows some of it in states
/// that are hard to reach, and nothing else would notice a shape in the wrong place.
@MainActor
final class PictureTests: XCTestCase {
    func testScenery() throws {
        for scheme in [ColorScheme.light, .dark] {
            let name = scheme == .dark ? "dark" : "light"
            try shoot(room(Self.chinese), "room-\(name)", scheme)
            try shoot(room(Self.chinese), "room-off-\(name)", scheme, lightsOut: true)
            try shoot(LeftRoom(), "room-left-\(name)", scheme)
            try shoot(RightRoom(), "room-right-\(name)", scheme)
            try shoot(door(.key), "door-key-\(name)", scheme)
            try shoot(door(.blocked), "door-blocked-\(name)", scheme)
            try shoot(boards, "boards-\(name)", scheme)
        }
        // The longest labels, also at a text size past the cap.
        try shoot(room(Self.english), "room-en", .light)
        try shoot(
            room(Self.english).environment(\.dynamicTypeSize, .accessibility1), "room-en-large-text", .light)
        // The smallest and the largest phone.
        try shoot(room(Self.chinese), "room-small", .light, size: CGSize(width: 375, height: 667))
        try shoot(room(Self.chinese), "room-large", .light, size: CGSize(width: 440, height: 956))
    }

    /// The colored block of the letter must not be drawn under a face: two smooth corners on top of
    /// each other would let it show around them. The face is white and the block is not, so every
    /// pixel has to be as much white as it is covered.
    func testAFaceHasNothingOfTheColorUnderItAtItsCorners() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let square = CGRect(x: 0, y: 0, width: 8, height: 8)
        let white = UIGraphicsImageRenderer(size: square.size, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(square)
        }
        let heads = Heads(folder: temporaryFolder(), fetch: { _ in white })
        heads.setActive(true)
        await heads.load(HeadFixtures.code)
        let alex = PreviewPlayers.alex
        let renderer = ImageRenderer(
            content: AvatarView(alex, me: PreviewPlayers.me, size: 40)
                .environment(\.skins, [alex.uuid: HeadFixtures.code])
                .environment(heads)
                .schemePalette())
        renderer.scale = 3
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var (width, height) = (0, 0)
        var pixels: [UInt8] = []
        // On a slow machine the simulator gives up on a picture ("image provider timed out") and
        // leaves it empty. One that stays empty still fails below.
        for _ in 0..<5 {
            let image = try XCTUnwrap(renderer.cgImage)
            (width, height) = (image.width, image.height)
            pixels = [UInt8](repeating: 0, count: width * height * 4)
            pixels.withUnsafeMutableBytes { bytes in
                let context = CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            if pixels.contains(where: { $0 != 0 }) { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        var edge = 0
        for at in stride(from: 0, to: pixels.count, by: 4) {
            let (color, alpha) = (pixels[at..<at + 3], Int(pixels[at + 3]))
            if alpha > 0 && alpha < 255 { edge += 1 }
            XCTAssertGreaterThanOrEqual(
                Int(color.min()!), alpha - 2, "pixel \(at / 4 % width), \(at / 4 / width)")
        }
        // Without these the picture could be empty, or square, and still pass.
        XCTAssertGreaterThan(edge, 0)
        let middle = (height / 2 * width + width / 2) * 4
        XCTAssertEqual(Array(pixels[middle..<middle + 4]), [255, 255, 255, 255])
    }

    private typealias Labels = [RoomSpot: (icon: Icon, title: String)]

    private static let chinese: Labels = [
        .map: (.map, "地圖"), .quests: (.quests, "任務"), .feed: (.activity, "動態"),
        .players: (.people, "在線 3"), .messages: (.message, "私訊"),
    ]

    private static let english: Labels = [
        .map: (.map, "Map"), .quests: (.quests, "Quests"), .feed: (.activity, "Activity"),
        .players: (.people, "Online 3"), .messages: (.message, "Messages"),
    ]

    private func room(_ labels: Labels) -> some View {
        MiddleRoom { spot in
            if let label = labels[spot] {
                PillLabel(label.icon, Text(verbatim: label.title)).roomLabel(spot)
            }
        } television: {
            IconView(.activity, size: 56, weight: 2.1).foregroundStyle(.white)
        } sofa: {
            HStack(spacing: 14) {
                ForEach([PreviewPlayers.alex, PreviewPlayers.sam, PreviewPlayers.kai], id: \.uuid) {
                    SofaAvatar($0, me: PreviewPlayers.me)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func door(_ sign: DoorArt.Sign) -> some View {
        ZStack {
            GateWall()
            DoorArt(sign: sign).frame(width: 256, height: 402)
        }
    }

    private var boards: some View {
        ZStack {
            LaterWall()
            VStack(spacing: 24) {
                MapBoard()
                QuestBoard()
                EmptyTelevision().frame(width: 230)
            }
        }
    }

    private func shoot(
        _ view: some View, _ name: String, _ scheme: ColorScheme, lightsOut: Bool = false,
        size: CGSize = CGSize(width: 390, height: 844)
    ) throws {
        let renderer = ImageRenderer(
            content: view.frame(width: size.width, height: size.height)
                .schemePalette(lightsOut: lightsOut)
                .environment(\.colorScheme, scheme))
        renderer.scale = 2
        let picture = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
        picture.name = "shot-\(name)"
        picture.lifetime = .keepAlways
        add(picture)
    }

    /// The whole screens on the smallest phone, 375 by 667 without a home indicator. No simulator
    /// of that size comes with the build machines.
    func testTheSmallestPhone() async throws {
        let paired = try XCTUnwrap(SampleData.store(arguments: ["-sample", "-design"]))
        paired.setActive(true)
        let model = try XCTUnwrap(paired.model)
        await waitFor("online") { model.online.count == 3 }
        try await shoot(MainView(store: paired, model: model), "small-home")
        paired.setActive(false)

        let new = try XCTUnwrap(SampleData.store(arguments: ["-sample", "-pair"]))
        let prefill = PairPrefill(address: "https://mons.example.com", code: "ABCD2345")
        try await shoot(PairView(store: new, prefill: prefill, cancellable: true), "small-code")

        try await shootTheMapFollowing()
        try await shootNotificationsThatAreOn()

        new.enterDemo(language: "zh-Hant")
        new.setActive(true)
        let demo = try XCTUnwrap(new.model)
        await waitFor("demo online") { demo.online.count == 3 }
        try await shoot(
            MainView(store: new, model: demo)
                .environment(\.skins, demo.skins)
                .environment(new.heads(over: Heads(pictures: [:]))),
            "small-demo-home")
        new.setActive(false)
    }

    /// The map tab cannot be chosen from outside `MainView`, so this is the screen alone, over the
    /// room that the tab bar takes.
    private func shootTheMapFollowing() async throws {
        let store = try XCTUnwrap(SampleData.store(arguments: ["-sample", "-design", "-kai"]))
        store.setActive(true)
        let model = try XCTUnwrap(store.model)
        await waitFor("map online") { model.online.count == 3 }
        let map = try XCTUnwrap(MapHolder.model(for: model, store: store))
        let follow = Task {
            await waitFor("map ready") { map.status == .ready }
            let sam = try XCTUnwrap(model.online.first { $0.name == "Sam" })
            map.tap(sam)
            map.tap(sam)
        }
        let tabBar = Metrics.tabButton + 2 * Metrics.tight + 22
        try await shoot(
            MapScreen(store: store, model: model, openMenu: {})
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: tabBar) }
                .ignoresSafeArea(.container, edges: .bottom)
                .fontDesign(.rounded)
                .environment(\.skins, model.skins)
                .environment(SampleData.heads(arguments: ["-sample", "-design"])),
            "small-map")
        try await follow.value
        XCTAssertTrue(map.following)
        store.setActive(false)
    }

    private func shootNotificationsThatAreOn() async throws {
        let store = try XCTUnwrap(SampleData.store(arguments: ["-sample", "-design", "-kai"]))
        store.setActive(true)
        let model = try XCTUnwrap(store.model)
        let notice = try XCTUnwrap(store.notice)
        await waitFor("notifications online") { model.online.count == 3 }
        try await shoot(
            NoticeScreen(model: model, notice: notice, openMenu: {}, back: {})
                .fontDesign(.rounded)
                .environment(\.skins, model.skins)
                .environment(SampleData.heads(arguments: ["-sample", "-design"])),
            "small-note")
        XCTAssertEqual(notice.state, .on)
        store.setActive(false)
    }

    /// Text fields and scroll views are only drawn in a window.
    private func shoot(_ view: some View, _ name: String) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 10, y: 100, width: 375, height: 667)
        let controller = UIHostingController(rootView: view.schemePalette())
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        // The view still gets the insets of the simulated phone. The small one only has a status
        // bar, 20 high. They only arrive once the window has been on screen for a moment.
        try await Task.sleep(for: .milliseconds(200))
        let simulated = controller.view.safeAreaInsets
        controller.additionalSafeAreaInsets = UIEdgeInsets(
            top: 20 - simulated.top, left: 0, bottom: -simulated.bottom, right: 0)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(controller.view.safeAreaInsets.top, 20, accuracy: 0.5)
        XCTAssertEqual(controller.view.safeAreaInsets.bottom, 0, accuracy: 0.5)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        let picture = XCTAttachment(image: image)
        picture.name = "shot-\(name)"
        picture.lifetime = .keepAlways
        add(picture)
    }
}

/// Lists draw all their rows, so which heads are asked for has to be seen on a real screen.
@MainActor
final class HeadsInSightTests: XCTestCase {
    private let players = (0..<100).map { Fixtures.player(UUID().uuidString, "Alex\($0)") }
    private let codes = HeadFixtures.codes(101)
    private let asked = Asked()
    private let skins = Skins()
    private var folder: URL!
    private var window: UIWindow?

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        var codes: [String] { lock.withLock { log } }
        func add(_ code: String) { lock.withLock { log.append(code) } }
    }

    @MainActor @Observable
    fileprivate final class Skins {
        var codes: [UUID: String] = [:]
    }

    private struct Screen: View {
        let players: [Player]
        let skins: Skins
        let scrolls: Bool
        let anchor: UnitPoint

        var body: some View {
            Group {
                if scrolls {
                    ScrollView { rows }.defaultScrollAnchor(anchor, for: .initialOffset)
                } else {
                    rows
                }
            }
            .environment(\.skins, skins.codes)
        }

        private var rows: some View {
            VStack(spacing: 0) {
                ForEach(players, id: \.uuid) {
                    AvatarView($0, me: PreviewPlayers.me, size: 40)
                }
            }
        }
    }

    override func setUp() async throws {
        folder = temporaryFolder()
        skins.codes = Dictionary(uniqueKeysWithValues: zip(players.map(\.uuid), codes))
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    private func heads(clock: TestClock? = nil, failing: Set<String> = []) -> Heads {
        let asked = asked
        let heads = Heads(
            folder: folder,
            now: { clock?.now ?? Date() },
            fetch: { code in
                asked.add(code)
                if failing.contains(code) { throw URLError(.badServerResponse) }
                return HeadFixtures.real
            })
        heads.setActive(true)
        return heads
    }

    private func show(
        _ heads: Heads, _ players: [Player], scrolls: Bool = true, anchor: UnitPoint = .top
    ) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: Screen(players: players, skins: skins, scrolls: scrolls, anchor: anchor)
                .environment(heads))
        window.isHidden = false
        self.window = window
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(500)) }

    /// Gives a row in sight a skin nobody had and waits until it is asked for. All that the rows
    /// wanted before then is on its way or done by now, however slow the machine is.
    private func waitForSomethingLater(row: Int = 0) async {
        let new = String(repeating: "e", count: 64)
        skins.codes[players[row].uuid] = new
        await waitFor("something later") { self.asked.codes.contains(new) }
    }

    private func scrollToBottom() throws {
        func find(_ view: UIView) -> UIScrollView? {
            view as? UIScrollView ?? view.subviews.lazy.compactMap(find).first
        }
        let scroll = try XCTUnwrap(window.flatMap(find))
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
    }

    func testOnlyTheHeadsInSightAreAskedFor() async throws {
        try show(heads(), players)
        await waitFor("asked") { self.asked.codes.contains(self.codes[0]) }
        try await settle()
        // No phone shows 40 rows of 40 points.
        XCTAssertLessThan(asked.codes.count, 40)
        XCTAssertTrue(Set(asked.codes).isSubset(of: Set(codes.prefix(40))))
        try scrollToBottom()
        await waitFor("last asked") { self.asked.codes.contains(self.codes[99]) }
        try await settle()
        XCTAssertFalse(asked.codes.contains(codes[50]))
    }

    /// The feed opens at its end, and the rows at its start never were in sight.
    func testAListThatOpensAtItsEndAsksNothingAboutItsStart() async throws {
        try show(heads(), players, anchor: .bottom)
        await waitFor("asked") { self.asked.codes.contains(self.codes[99]) }
        try await settle()
        XCTAssertTrue(Set(asked.codes).isSubset(of: Set(codes[60..<100])))
    }

    func testAHeadOutsideAScrollViewIsAskedFor() async throws {
        try show(heads(), Array(players.prefix(3)), scrolls: false)
        await waitFor("asked") { Set(self.asked.codes) == Set(self.codes.prefix(3)) }
    }

    func testAKeptHeadIsOnlyReadInSight() async throws {
        let first = heads()
        for code in codes.prefix(100) { await first.load(code) }
        let second = heads()
        try show(second, players)
        await waitFor("read") { second.image(for: self.codes[0]) != nil }
        await waitForSomethingLater()
        XCTAssertNil(second.image(for: codes[99]))
        try scrollToBottom()
        await waitFor("last read") { second.image(for: self.codes[99]) != nil }
        // The first hundred and the one for something later.
        XCTAssertEqual(asked.codes.count, 101)
    }

    func testOnlyOldHeadsInSightAreAskedForAgain() async throws {
        let clock = TestClock()
        let heads = heads(clock: clock)
        for code in codes.prefix(100) { await heads.load(code) }
        clock.advance(31 * 86_400)
        try show(heads, players)
        func times(_ row: Int) -> Int { asked.codes.filter { $0 == self.codes[row] }.count }
        await waitFor("first again") { times(0) == 2 }
        await waitForSomethingLater(row: 1)
        XCTAssertEqual(times(99), 1)
        XCTAssertLessThan(asked.codes.count, 140)
        // The old picture stays on screen.
        XCTAssertNotNil(heads.image(for: codes[99]))
        try scrollToBottom()
        await waitFor("last again") { times(99) == 2 }
        XCTAssertEqual(times(50), 1)
    }

    /// The row keeps looking without a face, so another skin has to make it look anew.
    func testANewSkinIsAskedForAfterTheOldOneFailed() async throws {
        try show(heads(failing: [codes[0]]), players)
        await waitFor("asked") { self.asked.codes.contains(self.codes[0]) }
        skins.codes[players[0].uuid] = codes[100]
        await waitFor("new skin") { self.asked.codes.contains(self.codes[100]) }
    }

    func testComingBackAsksAboutWhatIsInSight() async throws {
        let heads = heads()
        heads.setActive(false)
        try show(heads, players)
        try await settle()
        XCTAssertEqual(asked.codes, [])
        heads.setActive(true)
        await waitFor("asked") { self.asked.codes.contains(self.codes[0]) }
        await waitForSomethingLater()
        XCTAssertFalse(asked.codes.contains(codes[99]))
    }

    /// A new skin ends one load and starts another as soon as the row is known to be in sight. Now
    /// and then both fall into one frame, more so on a busy machine, and `task(id:)` then missed the
    /// second one for good.
    func testNoneOfManySkinsInARowIsMissed() async throws {
        try show(heads(), Array(players.prefix(1)))
        await waitFor("first") { self.asked.codes.contains(self.codes[0]) }
        for turn in 0..<150 {
            let code = String(format: "%064x", 0xabc000 + turn)
            skins.codes[players[0].uuid] = code
            await Task.yield()
            if turn.isMultiple(of: 2) { stall() }
            await waitFor("skin \(turn)") { self.asked.codes.contains(code) }
            guard asked.codes.contains(code) else { return }
        }
    }

    /// Holds up the main thread, and with it the next frame.
    private func stall() { Thread.sleep(forTimeInterval: 0.03) }

    func testAnotherSkinIsAskedForOnceItsRowIsInSight() async throws {
        try show(heads(), players)
        await waitFor("asked") { self.asked.codes.contains(self.codes[0]) }
        skins.codes[players[0].uuid] = codes[100]
        await waitFor("new skin") { self.asked.codes.contains(self.codes[100]) }
        let other = String(repeating: "d", count: 64)
        skins.codes[players[99].uuid] = other
        try await settle()
        XCTAssertFalse(asked.codes.contains(other))
        try scrollToBottom()
        await waitFor("off screen") { self.asked.codes.contains(other) }
    }
}
