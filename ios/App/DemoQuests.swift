import Foundation

/// A piece of the data of the demo in both languages, like what a server would send.
struct DemoText: Equatable {
    let en: String
    let zh: String

    init(_ en: String, _ zh: String) {
        self.en = en
        self.zh = zh
    }

    var shown: String {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? zh : en
    }
}

enum DemoQuestState {
    case done, now, later
}

struct DemoChapter {
    let name: DemoText
    let quests: [DemoText]
    /// How many from the start are done. The next one is in progress.
    let done: Int

    func state(_ index: Int) -> DemoQuestState {
        index < done ? .done : index == done ? .now : .later
    }
}

/// The quest board of the demo. A real server has none yet.
enum DemoQuests {
    static let chapters = [
        DemoChapter(
            name: DemoText("First steps", "起步"),
            quests: [
                DemoText("Crafting table", "工作台"), DemoText("Iron age", "鐵器時代"),
                DemoText("First machine", "第一台機器"), DemoText("Auto furnace", "自動熔爐"),
                DemoText("Storage", "儲存系統"), DemoText("Jetpack", "噴射背包"),
            ], done: 3),
        DemoChapter(
            name: DemoText("Machines", "機器"),
            quests: [
                DemoText("Generator", "發電機"), DemoText("Cables", "電線"),
                DemoText("Crusher", "粉碎機"), DemoText("Alloy furnace", "合金爐"),
                DemoText("Diamond drill", "鑽石鑽頭"), DemoText("Solar panel", "太陽能板"),
            ], done: 1),
        DemoChapter(
            name: DemoText("Journeys", "遠行"),
            quests: [
                DemoText("Nether portal", "地獄門"), DemoText("Blaze rod", "烈焰桿"),
                DemoText("Eye of ender", "終界之眼"), DemoText("Ender dragon", "終界龍"),
                DemoText("Elytra", "鞘翅"), DemoText("Shulker box", "界伏盒"),
            ], done: 0),
    ]

    /// Where the notes hang on a board of this width.
    struct Board {
        let width: Double
        /// With large text the notes are bigger.
        let large: Bool

        var note: CGSize {
            large ? CGSize(width: 172, height: 150) : CGSize(width: 140, height: 108)
        }
        private var gap: Double { large ? 122 : 94 }

        /// The top left corner of a note. They zig and zag down the board.
        func spot(_ index: Int) -> CGPoint {
            CGPoint(
                x: index.isMultiple(of: 2) ? 16 : width - 16 - note.width,
                y: 20 + Double(index) * gap)
        }

        var height: Double { spot(5).y + note.height + 40 }
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// The board of one chapter, and the menu that picks the chapter.
struct DemoQuestScreen: View {
    @State private var chapter = 0
    @State private var choosing = false

    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    /// How far each note hangs askew.
    private static let turns: [Double] = [-2, 1.5, -1, 2, -1.5, 1]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            chapterButton
                .padding(.leading, Metrics.edge)
                .zIndex(1)
            ScrollView {
                GeometryReader { space in board(space.size.width) }
                    .frame(height: DemoQuests.Board(width: 0, large: large).height)
            }
        }
        .padding(.bottom, 8)
        .overlay(alignment: .topLeading) {
            if choosing { chapterMenu }
        }
        .background(palette.cork.color.ignoresSafeArea())
        .foregroundStyle(palette.ink)
    }

    private var large: Bool { typeSize > .large }

    private var chapterButton: some View {
        Button {
            choosing.toggle()
        } label: {
            HStack(spacing: 8) {
                IconView(.quests, size: 22, weight: 2.1)
                Text(verbatim: DemoQuests.chapters[chapter].name.shown)
                IconView(.chevron, size: 18, weight: 2.4)
            }
            .font(.system(.body, design: .rounded, weight: .bold))
            .padding(.horizontal, 20)
            .frame(minHeight: 48)
            .background(palette.pinBg.color, in: Capsule())
            .foregroundStyle(palette.pinInk)
        }
        .buttonStyle(.steady)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private var chapterMenu: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { choosing = false }
                .accessibilityHidden(true)
            MenuPanel(width: 200) {
                ForEach(DemoQuests.chapters.indices, id: \.self) { index in
                    Button {
                        chapter = index
                        choosing = false
                    } label: {
                        HStack {
                            Text(verbatim: DemoQuests.chapters[index].name.shown)
                            Spacer(minLength: 8)
                            if index == chapter { IconView(.check, size: 20, weight: 2.4) }
                        }
                        .font(.system(.body, design: .rounded, weight: .bold))
                        .padding(.horizontal, Metrics.edge)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.steady)
                    .accessibilityAddTraits(index == chapter ? .isSelected : [])
                }
            }
            .padding(.top, 56)
            .padding(.leading, Metrics.edge)
        }
    }

    private func board(_ width: Double) -> some View {
        let board = DemoQuests.Board(width: width, large: large)
        let shown = DemoQuests.chapters[chapter]
        return ZStack(alignment: .topLeading) {
            Path { path in
                for index in shown.quests.indices {
                    let spot = board.spot(index)
                    let pin = CGPoint(x: spot.x + board.note.width / 2, y: spot.y)
                    if index == 0 { path.move(to: pin) } else { path.addLine(to: pin) }
                }
            }
            .stroke(palette.string.color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            .accessibilityHidden(true)
            ForEach(shown.quests.indices, id: \.self) { index in
                note(shown.quests[index], shown.state(index), size: board.note)
                    .rotationEffect(.degrees(Self.turns[index]))
                    .offset(x: board.spot(index).x, y: board.spot(index).y)
            }
        }
        .frame(width: width, height: board.height, alignment: .topLeading)
    }

    private func note(_ name: DemoText, _ state: DemoQuestState, size: CGSize) -> some View {
        let (paper, mark, ink, icon, label): (Paint, Paint, Paint, Icon, LocalizedStringKey) =
            switch state {
            case .done: (palette.note3, palette.quest, palette.questInk, .check, "Done")
            case .now: (palette.note2, palette.ach, palette.achInk, .quest, "In progress")
            case .later: (palette.note1, palette.leave, palette.leaveInk, .message, "Not started")
            }
        return VStack(spacing: 6) {
            IconView(icon, size: 22, weight: 2.4)
                .frame(width: 40, height: 40)
                .background(mark.color, in: Circle())
                .foregroundStyle(ink)
            Text(verbatim: name.shown)
                .font(.system(.body, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 8)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(width: size.width, height: size.height, alignment: .top)
        // The shadow of the paper alone. On the note, the text would have one too.
        .background {
            RoundedRectangle(cornerRadius: 8).fill(paper.color)
                .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
        }
        .foregroundStyle(palette.noteInk)
        .overlay(alignment: .top) {
            Circle().fill(palette.badge.color).frame(width: 14, height: 14).offset(y: -6)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name.shown))
        .accessibilityValue(Text(label))
    }
}
#endif
