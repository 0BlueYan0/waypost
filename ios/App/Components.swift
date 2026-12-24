import Foundation

enum BadgeText {
    static func of(_ count: Int) -> String { count > 99 ? "99+" : String(count) }
}

/// The two sizes of `PillLabel` in the design.
struct PillSize: Equatable, Sendable {
    let spacing, minHeight, vertical, leading, trailing, corner, icon: CGFloat

    /// The name of a thing in the room.
    static let room = PillSize(
        spacing: 5, minHeight: 0, vertical: 5, leading: 9, trailing: 12, corner: 22, icon: 19)
    /// "Offline" next to the title of a screen.
    static let header = PillSize(
        spacing: 8, minHeight: 36, vertical: 8, leading: 12, trailing: 12, corner: 18, icon: 20)
}

#if canImport(SwiftUI)
import SwiftUI
import WaypostKit

/// The square-ish head of a player. It says nothing to VoiceOver: whatever shows it names the person.
struct AvatarView: View {
    let player: Player
    let me: Player
    let size: CGFloat
    let online: Bool
    /// The color behind the avatar, which separates the green dot from it.
    let ring: Paint?

    @Environment(\.palette) private var palette

    init(_ player: Player, me: Player, size: CGFloat, online: Bool = false, ring: Paint? = nil) {
        self.player = player
        self.me = me
        self.size = size
        self.online = online
        self.ring = ring
    }

    var body: some View {
        let name = player.uuid == me.uuid ? String(localized: "Me") : String(player.name.prefix(1))
        RoundedRectangle(cornerRadius: size * Metrics.avatarCorner, style: .circular)
            .fill(palette.avatar(for: player, me: me).fill.color)
            .frame(width: size, height: size)
            .overlay {
                Text(verbatim: name)
                    .font(.system(size: (size * 0.46).rounded(), weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .overlay(alignment: .bottomTrailing) {
                if online { dot }
            }
            .accessibilityHidden(true)
    }

    private var dot: some View {
        let big = size >= 56
        let inner: CGFloat = big ? 16 : size >= 48 ? 13 : 12
        let border: CGFloat = big ? 4 : 3
        let outset: CGFloat = big ? 4 : 3
        return Circle()
            .fill(palette.live.color)
            .frame(width: inner, height: inner)
            .padding(border)
            .background((ring ?? palette.ground).color, in: Circle())
            .offset(x: outset, y: outset)
    }
}

/// An unread count. Nothing at all for zero.
struct Badge: View {
    let count: Int
    /// The one on the tab bar.
    let small: Bool

    @Environment(\.palette) private var palette

    init(_ count: Int, small: Bool = false) {
        self.count = count
        self.small = small
    }

    var body: some View {
        if count > 0 {
            let height: CGFloat = small ? 18 : 24
            Text(verbatim: BadgeText.of(count))
                .font(.system(size: small ? 11 : 15, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, small ? 5 : 7)
                .frame(minWidth: height, minHeight: height)
                .background(palette.badge.color, in: Capsule())
        }
    }
}

/// A short label on a capsule: the names of the things in the room and "Offline".
struct PillLabel: View {
    enum Style {
        /// On a thing in the room.
        case room
        /// In a header above the room.
        case header
        /// In a header over a plain background, where it is gray.
        case headerOnChrome
    }

    let icon: Icon
    let title: Text
    let style: Style

    @Environment(\.palette) private var palette

    init(_ icon: Icon, _ title: Text, style: Style = .room) {
        self.icon = icon
        self.title = title
        self.style = style
    }

    var body: some View {
        let size = style == .room ? PillSize.room : PillSize.header
        let gray = style == .headerOnChrome
        HStack(spacing: size.spacing) {
            IconView(icon, size: size.icon, weight: 2.3)
            title
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .lineLimit(1)
        }
        .padding(
            EdgeInsets(
                top: size.vertical, leading: size.leading, bottom: size.vertical, trailing: size.trailing)
        )
        .frame(minHeight: size.minHeight)
        .foregroundStyle((gray ? palette.ink : palette.pinInk).color)
        .background(
            (gray ? palette.chrome : palette.pinBg).color, in: RoundedRectangle(cornerRadius: size.corner, style: .circular)
        )
        // Never cut off, however narrow the place it labels.
        .fixedSize()
        // The design lets room labels grow further than headers.
        .dynamicTypeSize(...(style == .room ? DynamicTypeSize.xxxLarge : .xLarge))
        .accessibilityElement(children: .combine)
    }
}

/// The red row that says why something did not work.
struct ErrorNotice: View {
    let message: Text

    @Environment(\.palette) private var palette

    init(_ message: Text) { self.message = message }

    var body: some View {
        HStack(spacing: 12) {
            IconView(.alert, size: 24, weight: 2.3)
            message
                .font(.system(.body, design: .rounded, weight: .bold))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.vertical, Metrics.bubblePadding)
        .frame(minHeight: Metrics.primaryButton)
        .foregroundStyle(palette.danger)
        .background(palette.dangerBg.color, in: RoundedRectangle(cornerRadius: Metrics.bubble))
        .accessibilityElement(children: .combine)
    }
}

/// The big capsule button. Disabled it turns gray; while it counts down the text stays readable.
struct PrimaryButton<Label: View>: View {
    var waiting = false
    /// The gray second choice below a primary button.
    var secondary = false
    var fullWidth = true
    let action: () -> Void
    @ViewBuilder let label: Label

    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let filled = isEnabled && !secondary
        let ink = filled ? palette.accentInk : secondary || waiting ? palette.ink : palette.muted
        Button(action: action) {
            HStack(spacing: Metrics.small) { label }
                .font(.system(.body, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, Metrics.section)
                .padding(.vertical, Metrics.bubblePadding)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: Metrics.primaryButton)
                .foregroundStyle(ink)
                .background((filled ? palette.accent : palette.chrome).color, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A round button that only shows an icon, so it needs a name for VoiceOver.
struct CircleButton: View {
    let icon: Icon
    let title: Text
    var diameter = Metrics.field
    var iconSize: CGFloat = 22
    var weight: CGFloat = 2.4
    var fill: Paint?
    var ink: Paint?
    let action: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            IconView(icon, size: iconSize, weight: weight)
                .foregroundStyle(ink ?? palette.ink)
                .frame(width: diameter, height: diameter)
                .background((fill ?? palette.chrome).color, in: Circle())
                .frame(minWidth: Metrics.minTap, minHeight: Metrics.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// The box of the server and filter menus. Whoever shows it places it and closes it.
struct MenuPanel<Content: View>: View {
    var width: CGFloat
    @ViewBuilder let content: Content

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(Metrics.small)
            .frame(width: width)
            .background {
                RoundedRectangle(cornerRadius: Metrics.bubble)
                    .fill(palette.pop.color)
                    .shadow(color: .black.opacity(0.24), radius: 20, y: 16)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Metrics.bubble).stroke(palette.line.color, lineWidth: 1)
            }
    }
}

/// One choice of a menu, with a check when it is the current one.
struct MenuRow<Leading: View>: View {
    let title: Text
    var selected = false
    /// The names of the servers are bold.
    var bold = false
    /// Bold and in this color, for the rows that do something instead of choosing.
    var color: Paint?
    let action: () -> Void
    @ViewBuilder let leading: Leading

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                leading
                title
                    .font(.system(.body, design: .rounded, weight: bold || color != nil ? .bold : .regular))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if selected { IconView(.check, size: 20, weight: 2.6) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, Metrics.small)
            .frame(minHeight: Metrics.field)
            .foregroundStyle(color ?? palette.ink)
            .contentShape(RoundedRectangle(cornerRadius: Metrics.menuRow))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The line between the groups of a menu.
struct MenuDivider: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Rectangle()
            .fill(palette.line.color)
            .frame(height: 1)
            .padding(.horizontal, 12)
            .padding(.vertical, Metrics.tight)
    }
}

extension View {
    /// The dashed edge that marks everything private.
    func dashedOutline(_ color: Paint, in shape: some InsettableShape) -> some View {
        overlay {
            shape.strokeBorder(color.color, style: StrokeStyle(lineWidth: Metrics.dashedLine, dash: [6, 4]))
                .allowsHitTesting(false)
        }
    }
}

/// A speech bubble: round, except the bottom corner next to whoever said it.
enum Bubble {
    static func shape(mine: Bool, radius: CGFloat = Metrics.bubble) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: radius, bottomLeadingRadius: mine ? radius : Metrics.bubbleTail,
            bottomTrailingRadius: mine ? Metrics.bubbleTail : radius, topTrailingRadius: radius,
            style: .circular)
    }
}

/// The spinning ring. It stands still when motion is reduced.
struct Spinner: View {
    var size: CGFloat = 22

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    var body: some View {
        let style = StrokeStyle(lineWidth: 2.8 * size / 24, lineCap: .round)
        let ring = size * 17 / 24
        ZStack {
            Circle().stroke(style: style).opacity(0.28)
            // A circle starts at three o'clock; the design's arc starts at twelve.
            Circle().trim(from: 0, to: 0.25).stroke(style: style).rotationEffect(.degrees(-90))
        }
        .frame(width: ring, height: ring)
        .rotationEffect(.degrees(turning ? 360 : 0))
        .frame(width: size, height: size)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { turning = true }
        }
        .accessibilityHidden(true)
    }
}

/// A person sitting on the sofa: the avatar with the body in their bubble color below it.
struct SofaAvatar: View {
    let player: Player
    let me: Player

    @Environment(\.palette) private var palette

    init(_ player: Player, me: Player) {
        self.player = player
        self.me = me
    }

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 20, style: .circular)
                .fill(palette.avatar(for: player, me: me).bubble.color)
                .frame(width: 48, height: 50)
                .offset(y: 50)
                .accessibilityHidden(true)
            AvatarView(player, me: me, size: 60)
        }
        .frame(width: 60, height: 84, alignment: .top)
    }
}

/// `Player` can only be decoded outside its package.
enum PreviewPlayers {
    static let alex = make("00000000-0000-0000-0000-000000000010", "Alex")
    static let sam = make("00000000-0000-0000-0000-000000000011", "Sam")
    static let kai = make("00000000-0000-0000-0000-000000000012", "Kai")
    static let me = make("00000000-0000-0000-0000-000000000013", "Player")

    private static func make(_ uuid: String, _ name: String) -> Player {
        try! JSONDecoder().decode(Player.self, from: Data(#"{"uuid":"\#(uuid)","name":"\#(name)"}"#.utf8))
    }
}

#Preview("Avatars and badges") {
    VStack(spacing: 16) {
        HStack(spacing: 16) {
            ForEach([PreviewPlayers.alex, PreviewPlayers.sam, PreviewPlayers.kai, PreviewPlayers.me], id: \.uuid) {
                AvatarView($0, me: PreviewPlayers.me, size: 60, online: true)
            }
        }
        HStack(spacing: 16) {
            Badge(1)
            Badge(120)
            Badge(1, small: true)
            Spinner()
        }
    }
    .padding()
}

#Preview("Labels and buttons") {
    VStack(spacing: 16) {
        PillLabel(.map, Text(verbatim: "Map"))
        PillLabel(.offline, Text(verbatim: "Offline"), style: .header)
        PillLabel(.offline, Text(verbatim: "Offline"), style: .headerOnChrome)
        ErrorNotice(Text(verbatim: "Cannot reach the server"))
        PrimaryButton(action: {}) { Text(verbatim: "Pair") }
        PrimaryButton(waiting: true, action: {}) { Text(verbatim: "45 s") }.disabled(true)
        PrimaryButton(secondary: true, action: {}) { Text(verbatim: "Enter it by hand") }
        CircleButton(icon: .filter, title: Text(verbatim: "Filter"), action: {})
    }
    .padding()
}

#Preview("Menu") {
    MenuPanel(width: 264) {
        MenuRow(title: Text(verbatim: "Example Server"), selected: true, bold: true, action: {}) {
            Circle().frame(width: 12, height: 12)
        }
        MenuDivider()
        MenuRow(title: Text(verbatim: "Join a server"), color: Palette.value(dark: false, lightsOut: false).accentText, action: {}) {
            IconView(.plus, size: 22, weight: 2.6)
        }
    }
    .padding(32)
}

#Preview("Bubbles") {
    VStack(spacing: 16) {
        Text(verbatim: "Theirs").padding().background(.gray.opacity(0.2), in: Bubble.shape(mine: false))
        Text(verbatim: "Mine").padding().background(.blue.opacity(0.2), in: Bubble.shape(mine: true))
        Text(verbatim: "Private")
            .padding()
            .dashedOutline(Palette.value(dark: false, lightsOut: false).accentText, in: Bubble.shape(mine: false, radius: 26))
    }
    .padding()
}
#endif
