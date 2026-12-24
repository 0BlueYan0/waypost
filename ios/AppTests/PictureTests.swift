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
}
