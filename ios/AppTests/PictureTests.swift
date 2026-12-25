import SwiftUI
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
