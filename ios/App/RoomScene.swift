import Foundation

/// How the 390 by 844 drawing of the design fits a screen.
enum RoomLayout {
    static let size = CGSize(width: 390, height: 844)

    static func scale(for screen: CGSize) -> CGFloat {
        min(screen.width / size.width, screen.height / size.height)
    }

    /// The drawing stays in the middle; walls and floor fill the rest.
    static func origin(for screen: CGSize) -> CGPoint {
        let scale = scale(for: screen)
        return CGPoint(x: (screen.width - size.width * scale) / 2, y: (screen.height - size.height * scale) / 2)
    }

    /// How far a centred label has to move so it does not leave the drawing on the right.
    static func labelShift(center: CGFloat, width: CGFloat) -> CGFloat {
        min(0, size.width - center - width / 2)
    }
}

#if canImport(SwiftUI)
import SwiftUI

// MARK: - Drawing

/// One shape of a drawing, filled, stroked or both.
private struct Layer {
    var path: Path
    var fill: Ink?
    var stroke: Ink?
    var style = StrokeStyle()
}

/// A color that follows the palette, or one the design writes out.
private enum Ink {
    case themed(KeyPath<Palette, Paint>)
    case fixed(Paint)

    func color(_ palette: Palette) -> Color {
        switch self {
        case .themed(let path): palette[keyPath: path].color
        case .fixed(let paint): paint.color
        }
    }
}

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, r: CGFloat = 0) -> Path {
    Path(
        roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: r, style: .circular)
}

private func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> Path {
    Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
}

private func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path { oval(cx, cy, r, r) }

private func fill(_ path: Path, _ color: KeyPath<Palette, Paint>) -> Layer {
    Layer(path: path, fill: .themed(color))
}

/// Round ends unless the design leaves the cap out, which means flat ones.
private func stroke(
    _ path: Path, _ color: KeyPath<Palette, Paint>, _ width: CGFloat, cap: CGLineCap = .round,
    dash: [CGFloat] = []
) -> Layer {
    Layer(
        path: path, stroke: .themed(color),
        style: StrokeStyle(lineWidth: width, lineCap: cap, lineJoin: .round, dash: dash))
}

private struct Layers: View {
    let layers: [Layer]
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layers.indices, id: \.self) { index in
                let layer = layers[index]
                if let ink = layer.fill { layer.path.fill(ink.color(palette)) }
                if let ink = layer.stroke { layer.path.stroke(ink.color(palette), style: layer.style) }
            }
        }
    }
}

/// A drawing in its own coordinates, scaled to whatever width it gets.
private struct Art: View {
    let box: CGSize
    let layers: [Layer]

    var body: some View {
        GeometryReader { space in
            let scale = min(space.size.width / box.width, space.size.height / box.height)
            Layers(layers: layers)
                .frame(width: box.width, height: box.height, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
        }
        .aspectRatio(box.width / box.height, contentMode: .fit)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

// MARK: - Backgrounds

/// Fades between lights on and off; with reduced motion it just switches.
private struct LightsFade: ViewModifier {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: palette.lightsOut)
    }
}

/// Wall, baseboard and floor out to the edges of the screen, with a drawing in the middle.
struct RoomStage<Content: View>: View {
    var wall: KeyPath<Palette, Paint> = \.wall
    var floorTop: CGFloat = 530
    /// Positioned in the 390 by 844 coordinates of the design.
    @ViewBuilder let content: Content

    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { screen in
            let scale = RoomLayout.scale(for: screen.size)
            let origin = RoomLayout.origin(for: screen.size)
            let floorY = origin.y + floorTop * scale
            ZStack(alignment: .topLeading) {
                Rectangle().fill(palette[keyPath: wall].color)
                Rectangle().fill(palette.floor.color)
                    .frame(height: max(0, screen.size.height - floorY))
                    .offset(y: floorY)
                Rectangle().fill(palette.wall2.color)
                    .frame(height: 14 * scale)
                    .offset(y: floorY - 14 * scale)
                content
                    .frame(width: RoomLayout.size.width, height: RoomLayout.size.height, alignment: .topLeading)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: screen.size.width, height: screen.size.height, alignment: .topLeading)
                    .offset(x: origin.x, y: origin.y)
            }
        }
        .clipped()
        .ignoresSafeArea()
        .modifier(LightsFade())
    }
}

/// The wall behind the map and the quests.
struct LaterWall: View {
    var body: some View {
        RoomStage { EmptyView() }.accessibilityHidden(true)
    }
}

/// The wall in front of which the door stands.
struct GateWall: View {
    var body: some View {
        RoomStage(floorTop: 664) { EmptyView() }.accessibilityHidden(true)
    }
}

// MARK: - The three rooms

/// The window and the boxes.
struct LeftRoom: View {
    var body: some View {
        RoomStage(wall: \.wallL) {
            Layers(layers: [
                fill(rect(95, 160, 200, 190, r: 14), \.wood),
                fill(rect(107, 172, 176, 166, r: 6), \.water),
                fill(circle(238, 216, 20), \.moon),
                fill(Path(svg: "M107 300c40-30 70-10 96-22s50-10 80 4v50a6 6 0 0 1-6 6H113a6 6 0 0 1-6-6z"), \.hill),
                stroke(Path(svg: "M195 172v166M107 255h176"), \.wood, 8, cap: .butt),
                fill(rect(84, 346, 222, 16, r: 8), \.wood2),
                fill(oval(195, 668, 160, 38), \.rug),
                fill(rect(112, 560, 96, 88, r: 6), \.cork),
                stroke(Path(svg: "M112 576h96"), \.wood, 4, cap: .butt),
                fill(rect(151, 560, 18, 44), \.wood),
                fill(rect(214, 592, 68, 58, r: 6), \.cork),
                stroke(Path(svg: "M214 608h68"), \.wood, 4, cap: .butt),
                fill(rect(239, 592, 18, 29), \.wood),
            ])
        }
        .accessibilityHidden(true)
    }
}

/// How the bell on the desk looks.
enum NoticeBell: Equatable {
    case quiet, ringing, broken
}

/// The mark on whatever leads to an address that stopped working.
struct AlertMark: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Text(verbatim: "!")
            .font(.system(size: 15, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(palette.badge.color, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The empty frames, the desk and the chair, and the bell that opens the notifications.
struct RightRoom: View {
    /// `nil` for a server without notifications.
    var bell: NoticeBell? = nil
    var open: () -> Void = {}

    var body: some View {
        RoomStage(wall: \.wallR) {
            Layers(layers: [
                stroke(rect(60, 150, 124, 96, r: 12), \.wood, 8),
                stroke(rect(206, 150, 124, 96, r: 12), \.wood, 8),
                fill(oval(195, 684, 170, 34), \.rug),
                stroke(Path(svg: "M70 470v196M320 470v196"), \.wood2, 16),
                fill(rect(236, 470, 76, 76, r: 8), \.wood),
                fill(circle(274, 508, 6), \.wood2),
                fill(rect(42, 446, 306, 28, r: 14), \.wood),
                stroke(Path(svg: "M118 600v74M196 600v74"), \.sofa2, 10),
                fill(rect(108, 500, 98, 78, r: 22), \.sofa),
                fill(rect(102, 584, 110, 24, r: 12), \.sofa2),
            ])
            .accessibilityHidden(true)
            if let bell { button(bell).offset(x: 84, y: 366) }
        }
    }

    private func button(_ bell: NoticeBell) -> some View {
        var layers = [
            fill(circle(66, 22, 7), \.pole),
            fill(Path(svg: "M26 66a40 40 0 0 1 80 0z"), \.shade),
            fill(rect(16, 66, 100, 14, r: 7), \.pole),
        ]
        if bell == .ringing {
            layers.append(stroke(Path(svg: "M22 40c-6-10-4-22 4-30M110 40c6-10 4-22-4-30"), \.shade, 5))
        }
        return Button(action: open) {
            ZStack(alignment: .bottom) {
                Layers(layers: layers)
                    .frame(width: 132, height: 116, alignment: .topLeading)
                PillLabel(.bell, Text("Notifications"))
            }
            .frame(width: 132, height: 116)
            .overlay(alignment: .topTrailing) {
                if bell == .broken { AlertMark().padding(.top, 16).padding(.trailing, 14) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .accessibilityLabel("Notifications")
        .accessibilityValue(
            bell == .broken ? Text("The address of Bark no longer works") : Text(verbatim: ""))
    }
}

/// The places of the middle room that can be tapped.
enum RoomSpot: CaseIterable {
    case map, quests, feed, players, messages

    /// In the coordinates of the design.
    var frame: CGRect {
        switch self {
        case .map: CGRect(x: 24, y: 130, width: 158, height: 150)
        case .quests: CGRect(x: 208, y: 130, width: 158, height: 150)
        case .feed: CGRect(x: 70, y: 300, width: 242, height: 206)
        case .players: CGRect(x: 6, y: 594, width: 284, height: 122)
        case .messages: CGRect(x: 296, y: 582, width: 88, height: 126)
        }
    }

    /// How far above the bottom of the frame its label sits.
    var labelInset: CGFloat {
        switch self {
        case .map, .quests: 6
        case .feed: 8
        case .players: 48
        case .messages: 24
        }
    }
}

/// The living room. The drawing is here; what it says and does comes from the caller.
struct MiddleRoom<Spot: View, Television: View, Sofa: View>: View {
    /// Fills the frame of a spot, label at the bottom.
    @ViewBuilder let spot: (RoomSpot) -> Spot
    /// Fills the screen of the television.
    @ViewBuilder let television: Television
    /// The people on the sofa, a row 290 by 84.
    @ViewBuilder let sofa: Sofa

    @Environment(\.palette) private var palette

    var body: some View {
        RoomStage {
            ZStack(alignment: .topLeading) {
                back
                television
                    .frame(width: 224, height: 128)
                    .offset(x: 79, y: 309)
                sofa
                    .frame(width: 290, height: 84)
                    .offset(y: 536)
                front
                ForEach(RoomSpot.allCases, id: \.self) { place in
                    spot(place)
                        .frame(width: place.frame.width, height: place.frame.height, alignment: .bottom)
                        .offset(x: place.frame.minX, y: place.frame.minY)
                }
            }
        }
    }

    /// Everything behind the people.
    private var back: some View {
        ZStack(alignment: .topLeading) {
            Path(svg: "M196 262L262 250L330 372L264 384zM270 249L336 237L404 359L338 371zM268 392L334 380L402 502L336 514z")
                .fill(palette.moonlight.color)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [palette.glow.color, Paint(0xFFCD60, alpha: 0).color],
                        center: .center, startRadius: 0, endRadius: 150)
                )
                .frame(width: 300, height: 300)
                .offset(x: 204, y: 222)
            Layers(layers: furniture)
            MapPicture()
                .frame(width: 142, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .offset(x: 32, y: 138)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var furniture: [Layer] {
        // Added in steps: one long chain of `+` is slow to type-check.
        var layers = [
            fill(oval(160, 694, 176, 44), \.rug),
            fill(rect(24, 130, 158, 112, r: 12), \.wood),
            fill(rect(208, 130, 158, 112, r: 12), \.wood),
            fill(rect(216, 138, 142, 96, r: 6), \.cork),
        ]
        layers += note(rect(228, 150, 34, 40, r: 4), \.note1, turn: -5, around: CGPoint(x: 245, y: 170), lines: "M236 163h18M236 170h12", check: "M245 180l3.500 3.500l6-7", pin: CGPoint(x: 245, y: 152))
        layers += note(rect(271, 154, 34, 40, r: 4), \.note2, turn: 4, around: CGPoint(x: 288, y: 174), lines: "M279 167h18M279 174h12", check: "M288 184l3.500 3.500l6-7", pin: CGPoint(x: 288, y: 156))
        layers += note(rect(314, 149, 34, 40, r: 4), \.note3, turn: -3, around: CGPoint(x: 331, y: 169), lines: "M322 162h18M322 169h12", check: nil, pin: CGPoint(x: 331, y: 151))
        layers += [
            stroke(Path(svg: "M354 392V520M338 522h32"), \.pole, 6),
            fill(Path(svg: "M340 344h28l12 48h-52z"), \.shade),
            stroke(Path(svg: "M340 344h28l12 48h-52z"), \.shade, 6),
            stroke(Path(svg: "M88 500v24M294 500v24"), \.wood2, 10),
            fill(rect(66, 456, 250, 50, r: 12), \.wood),
            fill(rect(70, 300, 242, 146, r: 20), \.tv),
            fill(rect(164, 444, 54, 14), \.tv),
            fill(rect(79, 309, 224, 128, r: 13), \.screen),
            fill(Path(svg: "M36 486C10 474 8 440 14 420c16 8 26 30 22 66zM36 486c-4-34 4-62 18-78 12 22 8 56-18 78z"), \.plant),
            fill(Path(svg: "M16 482h40l-5 44H21z"), \.pot),
            stroke(Path(svg: "M16 482h40l-5 44H21z"), \.pot, 4),
        ]
        return layers
    }

    /// A slip of paper pinned to the board, turned a little.
    private func note(
        _ paper: Path, _ color: KeyPath<Palette, Paint>, turn degrees: Double, around center: CGPoint,
        lines: String, check: String?, pin: CGPoint
    ) -> [Layer] {
        let turned = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: degrees * .pi / 180)
            .translatedBy(x: -center.x, y: -center.y)
        var layers = [
            fill(paper.applying(turned), color),
            stroke(Path(svg: lines).applying(turned), \.noteInk, 2.5),
        ]
        if let check { layers.append(stroke(Path(svg: check).applying(turned), \.done, 3)) }
        layers.append(fill(circle(pin.x, pin.y, 3.5).applying(turned), \.badge))
        return layers
    }

    /// The sofa and the mailbox table, in front of the people sitting down.
    private var front: some View {
        ZStack(alignment: .topLeading) {
            Layers(layers: [
                stroke(Path(svg: "M40 108v10M244 108v10"), \.wood2, 10),
                fill(rect(22, 0, 240, 106, r: 30), \.sofa),
                stroke(Path(svg: "M142 14v78"), \.sofa2, 4),
                fill(rect(2, 30, 38, 80, r: 19), \.sofa2),
                fill(rect(244, 30, 38, 80, r: 19), \.sofa2),
            ])
            .offset(x: 6, y: 594)
            Layers(layers: [
                stroke(Path(svg: "M18 108v12M70 108v12"), \.wood2, 9),
                fill(rect(8, 58, 72, 54, r: 10), \.wood),
                fill(rect(2, 50, 84, 12, r: 6), \.wood2),
                fill(rect(15, 11, 58, 39, r: 6), \.paper),
                stroke(rect(15, 11, 58, 39, r: 6), \.paperInk, 2.5, cap: .butt, dash: [6, 4]),
                stroke(Path(svg: "M19 15l25 19l25-19"), \.paperInk, 2.5),
            ])
            .offset(x: 296, y: 582)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Places a label at the bottom of a spot, centred but never past the right edge of the drawing.
private struct RoomLabelLayout: Layout {
    let spot: RoomSpot

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        spot.frame.size
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        for label in subviews {
            // Its own size, not the spot's: a label may be wider than what it names.
            let width = label.sizeThatFits(.unspecified).width
            let shift = RoomLayout.labelShift(center: spot.frame.midX, width: width)
            label.place(
                at: CGPoint(x: bounds.midX + shift, y: bounds.maxY - spot.labelInset),
                anchor: .bottom, proposal: .unspecified)
        }
    }
}

extension View {
    /// Fills the frame of a spot with this label in its place.
    func roomLabel(_ spot: RoomSpot) -> some View {
        RoomLabelLayout(spot: spot) { self }
    }
}

// MARK: - Pieces

/// The landscape on the map, cropped to fill its frame the way the design does.
private struct MapPicture: View {
    var body: some View {
        GeometryReader { space in
            let scale = max(space.size.width / 200, space.size.height / 140)
            Layers(layers: Self.layers)
                .frame(width: 200, height: 140, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
                .offset(x: (space.size.width - 200 * scale) / 2, y: (space.size.height - 140 * scale) / 2)
        }
    }

    private static var layers: [Layer] {
        [
            fill(rect(0, 0, 200, 140), \.land),
            fill(Path(svg: "M-5 96C30 84 44 108 78 100S122 62 152 66s34-20 53-22V145H-5z"), \.water),
            fill(Path(svg: "M18 22c16-14 44-10 50 8s-10 34-30 32S4 36 18 22z"), \.hill),
            fill(Path(svg: "M104 8c14-10 40-4 40 12s-20 22-34 16-18-20-6-28z"), \.hill),
            fill(Path(svg: "M150 108c10-10 34-6 36 6s-16 18-28 14-16-12-8-20z"), \.hill),
            stroke(
                Path(svg: "M-4 74C26 70 60 78 84 58S112 46 128 48s40-14 76-24"), \.road, 4, dash: [9, 7]),
            fill(Path(svg: "M96 24a13 13 0 0 1 13 13c0 9-13 22-13 22S83 46 83 37a13 13 0 0 1 13-13z"), \.badge),
            Layer(path: circle(96, 37, 5), fill: .fixed(Paint(0xFFFFFF))),
        ]
    }
}

/// The framed map of the map tab, 300 by 212.
struct MapBoard: View {
    /// The server has no web map, so the frame has no landscape to show.
    var noMap = false

    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if noMap {
                IconView(.mapOff, size: 72, weight: 1.8)
                    .foregroundStyle(palette.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.wall2.color)
            } else {
                MapPicture()
            }
        }
        .frame(width: 272, height: 184)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(14)
        .background(palette.wood.color, in: RoundedRectangle(cornerRadius: 20))
        .modifier(LightsFade())
        .accessibilityHidden(true)
    }
}

/// The framed board of the quests tab, 300 by 212.
struct QuestBoard: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Art(box: CGSize(width: 160, height: 90), layers: Self.layers)
            .frame(width: 236)
            .frame(width: 272, height: 184)
            .background(palette.cork.color, in: RoundedRectangle(cornerRadius: 8))
            .padding(14)
            .background(palette.wood.color, in: RoundedRectangle(cornerRadius: 20))
            .modifier(LightsFade())
            .accessibilityHidden(true)
    }

    private static var layers: [Layer] {
        var layers = [stroke(Path(svg: "M20 45H62M62 45L104 20M62 45L104 70M104 20H142"), \.nodeLine, 3.5)]
        for (x, check) in [(20.0, "M14 45.5l4.500 4.500l8.500-9"), (62.0, "M56 45.5l4.500 4.500l8.500-9")] {
            layers.append(fill(circle(x, 45, 15), \.done))
            layers.append(
                Layer(
                    path: Path(svg: check), stroke: .fixed(Paint(0xFFFFFF)),
                    style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)))
        }
        for (x, y) in [(104.0, 20.0), (104.0, 70.0), (142.0, 20.0)] {
            layers.append(fill(circle(x, y, 13.5), \.node))
            layers.append(stroke(circle(x, y, 13.5), \.nodeLine, 3))
        }
        return layers
    }
}

/// The door of the screens that keep you out, with what hangs on it.
struct DoorArt: View {
    enum Sign {
        /// Pair again.
        case key
        /// Not allowed.
        case blocked
    }

    let sign: Sign

    var body: some View {
        Art(box: CGSize(width: 210, height: 330), layers: layers)
    }

    private var layers: [Layer] {
        let door = [
            fill(rect(12, 6, 186, 324, r: 22), \.wood2),
            fill(rect(26, 20, 158, 310, r: 12), \.sofa),
            fill(rect(46, 196, 118, 108, r: 10), \.sofa2),
            fill(circle(164, 178, 9), \.shade),
            stroke(Path(svg: "M105 38L64 74M105 38l41 36"), \.wood2, 4),
            fill(circle(105, 38, 5), \.wood2),
            fill(rect(50, 72, 110, 84, r: 16), \.paper),
        ]
        switch sign {
        case .key:
            let place = CGAffineTransform(translationX: 72, y: 81).scaledBy(x: 2.75, y: 2.75)
            let key = Path(svg: Icon.key.path).applying(place)
            return door + [stroke(key, \.paperInk, 2.2 * 2.75)]
        case .blocked:
            return door + [
                Layer(path: circle(105, 114, 28), fill: .fixed(Paint(0xC2312E))),
                Layer(
                    path: Path(svg: "M91 114h28"), stroke: .fixed(Paint(0xFFFFFF)),
                    style: StrokeStyle(lineWidth: 9, lineCap: .round)),
            ]
        }
    }
}

/// The television with a face, for when nothing has happened yet.
struct EmptyTelevision: View {
    var body: some View {
        Art(
            box: CGSize(width: 230, height: 190),
            layers: [
                stroke(Path(svg: "M32 176v10M198 176v10"), \.wood2, 9),
                fill(rect(10, 144, 210, 36, r: 12), \.wood),
                fill(rect(90, 124, 50, 22), \.tv),
                fill(rect(20, 4, 190, 126, r: 18), \.tv),
                stroke(Path(svg: "M82 60v14M148 60v14M96 92c10 8 28 8 38 0"), \.paper, 7),
            ]
        )
    }
}

// MARK: - Previews

private struct PreviewRoom: View {
    var body: some View {
        MiddleRoom { place in
            if place == .feed {
                Color.clear
            } else {
                PillLabel(.home, Text(verbatim: "\(place)")).roomLabel(place)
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
}

#Preview("Living room") { PreviewRoom().schemePalette() }

#Preview("Lights out") { PreviewRoom().schemePalette(lightsOut: true) }

#Preview("Side rooms") {
    HStack(spacing: 0) {
        LeftRoom()
        RightRoom()
    }
    .schemePalette()
}

#Preview("Map and quests") {
    ZStack {
        LaterWall()
        VStack(spacing: 24) {
            MapBoard()
            QuestBoard()
        }
    }
    .schemePalette()
}

#Preview("Door") {
    ZStack {
        GateWall()
        HStack {
            DoorArt(sign: .key)
            DoorArt(sign: .blocked)
        }
        .padding()
    }
    .schemePalette()
}

#Preview("Empty television") { EmptyTelevision().frame(width: 230).schemePalette() }
#endif
