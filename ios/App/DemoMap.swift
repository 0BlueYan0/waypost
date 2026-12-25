import Foundation
import Observation
import WaypostKit

/// The island of the demo, 512 by 512 units, which stands where a real server has its web map.
enum DemoMap {
    static let id = "island"
    static let size = 512.0

    /// Where a player stands. Only Sam walks, one step a second.
    static func place(_ name: String, step: Int) -> (x: Double, y: Double) {
        switch name {
        case "Sam": (250 + 16 * sin(Double(step) / 6), 246 + 8 * sin(Double(step) / 8))
        case "Alex": (306, 214)
        default: (212, 300)
        }
    }

    /// What `MapModel` remembers, which the demo forgets.
    @MainActor
    private final class Remembered {
        var map: String?
    }

    /// The map of the real app over a page that is drawn here.
    @MainActor
    static func model(for timeline: TimelineModel, store: ServerStore, autoRun: Bool = true)
        -> MapModel?
    {
        guard let demo = store.demo, let client = store.client(for: timeline.server) else {
            return nil
        }
        let web = DemoMapWeb(step: demo.step, walked: { demo.walked(to: $0) })
        let remembered = Remembered()
        let model = MapModel(
            me: timeline.server.player, client: client,
            online: { [weak timeline] in timeline?.online ?? [] }, web: web,
            remembered: (get: { remembered.map }, set: { remembered.map = $0 }), autoRun: autoRun)
        web.report = { [weak model] in model?.report($0) }
        return model
    }
}

/// The part of the island on screen: the point in the middle, and points of the screen for each
/// unit of the island.
struct DemoCamera: Equatable {
    private(set) var x = DemoMap.place("Sam", step: 0).x
    private(set) var y = DemoMap.place("Sam", step: 0).y
    private(set) var scale = 2.4

    mutating func look(x: Double, y: Double) {
        // The middle of the screen stays on the island.
        self.x = min(max(x, 20), DemoMap.size - 20)
        self.y = min(max(y, 20), DemoMap.size - 20)
    }

    /// A finger that moved this far takes the island with it.
    mutating func drag(x: Double, y: Double) {
        look(x: self.x - x / scale, y: self.y - y / scale)
    }

    mutating func zoom(to scale: Double) {
        self.scale = min(max(scale, 1.5), 9)
    }
}

/// Tells a drag of one finger from the start of a zoom with two. A second finger often lands after
/// the first one has moved, and a drag ends a follow while a zoom keeps it.
struct DemoFingers: Equatable {
    /// How long a drag is held back to see whether it turns into a zoom.
    static let wait: TimeInterval = 0.15

    /// When the running drag first moved.
    private var began: Date?
    /// How much of the running drag has moved the island.
    private var applied = CGSize.zero
    /// The running drag has been part of a zoom, so none of it moves the island any more.
    private var zoomed = false
    private var pinchedFrom: Double?

    /// How far to move now for a finger that is this far from where it started.
    mutating func dragged(to translation: CGSize, at time: Date) -> CGSize? {
        let start = began ?? time
        began = start
        if pinchedFrom != nil { zoomed = true }
        return time.timeIntervalSince(start) < Self.wait ? nil : take(translation)
    }

    /// The finger was lifted. A flick shorter than the wait moves here.
    mutating func dragEnded(at translation: CGSize) -> CGSize? {
        defer { dragOver() }
        return began == nil ? nil : take(translation)
    }

    /// Also for a drag that the system took away.
    mutating func dragOver() {
        (began, applied, zoomed) = (nil, .zero, false)
    }

    /// The zoom to show for two fingers this much further apart than at the start.
    mutating func pinched(by magnification: Double, from scale: Double) -> Double {
        let from = pinchedFrom ?? scale
        pinchedFrom = from
        if began != nil { zoomed = true }
        return from * magnification
    }

    mutating func pinchOver() {
        pinchedFrom = nil
    }

    private mutating func take(_ translation: CGSize) -> CGSize? {
        guard !zoomed else { return nil }
        let step = CGSize(width: translation.width - applied.width, height: translation.height - applied.height)
        applied = translation
        return step
    }
}

/// Does for the drawn island what the script of the app does for BlueMap.
@MainActor @Observable
final class DemoMapWeb: MapReporting {
    @ObservationIgnored var report: (MapReport) -> Void = { _ in }
    /// After the page has said that it is ready, for a sample to press its buttons.
    @ObservationIgnored var onReady: () -> Void = {}
    let players: [Player]
    private(set) var camera = DemoCamera()
    private(set) var step: Int
    private var following: UUID?
    @ObservationIgnored private let walked: (Int) -> Void

    init(players: [Player] = DemoServer.online, step: Int = 0, walked: @escaping (Int) -> Void = { _ in }) {
        self.players = players
        self.step = step
        self.walked = walked
    }

    func open(_ url: URL, cookie: String) {
        report(.ready)
        onReady()
    }

    func renew(cookie: String) {}

    func run(_ action: MapAction) {
        switch action {
        case .show(_, let point):
            following = nil
            if let point { camera.look(x: point.x, y: point.z) }
        case .follow(let player, _):
            following = player
            keepUp()
        case .unfollow:
            following = nil
        }
    }

    func close() {
        following = nil
    }

    /// A second has passed.
    func walk() {
        step += 1
        walked(step)
        keepUp()
    }

    func drag(x: Double, y: Double) {
        camera.drag(x: x, y: y)
        if following == nil { return report(.dragged) }
        following = nil
        report(.unfollowed)
    }

    /// With two fingers, which keeps a follow going.
    func zoom(to scale: Double) {
        camera.zoom(to: scale)
    }

    private func keepUp() {
        guard let player = players.first(where: { $0.uuid == following }) else { return }
        let place = DemoMap.place(player.name, step: step)
        camera.look(x: place.x, y: place.y)
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// The island on screen, with a head for each player.
struct DemoMapView: View {
    let web: DemoMapWeb
    let me: Player

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fingers = DemoFingers()
    // Both go back by themselves, also when the system takes a gesture away without ending it.
    @GestureState private var dragging = false
    @GestureState private var pinching = false

    var body: some View {
        GeometryReader { space in
            let camera = web.camera
            ZStack {
                DemoIsland(x: camera.x, y: camera.y, scale: camera.scale)
                    .accessibilityHidden(true)
                ForEach(web.players, id: \.uuid) { player in
                    let place = DemoMap.place(player.name, step: web.step)
                    marker(player)
                        .position(
                            x: space.size.width / 2 + (place.x - camera.x) * camera.scale,
                            // The head, not the name above it, is on the spot.
                            y: space.size.height / 2 + (place.y - camera.y) * camera.scale - 11)
                }
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .gesture(drag.simultaneously(with: pinch))
        .onChange(of: dragging) { _, on in
            if !on { fingers.dragOver() }
        }
        .onChange(of: pinching) { _, on in
            if !on { fingers.pinchOver() }
        }
        // Again when the setting changes while the map is up.
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            while (try? await Task.sleep(for: .seconds(1))) != nil {
                withAnimation(.linear(duration: 1)) { web.walk() }
            }
        }
    }

    private func marker(_ player: Player) -> some View {
        VStack(spacing: 2) {
            Text(verbatim: player.name)
                .font(.system(.caption, design: .rounded, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 3))
            AvatarView(player, me: me, size: 26)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: player.name))
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 5)
            .updating($dragging) { _, on, _ in on = true }
            .onChanged { value in
                move(fingers.dragged(to: value.translation, at: value.time))
            }
            .onEnded { value in
                move(fingers.dragEnded(at: value.translation))
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .updating($pinching) { _, on, _ in on = true }
            .onChanged { value in
                web.zoom(to: fingers.pinched(by: value.magnification, from: web.camera.scale))
            }
    }

    private func move(_ step: CGSize?) {
        if let step { web.drag(x: step.width, y: step.height) }
    }
}

/// Drawn at the size of the screen, whatever the zoom, and moving smoothly after a followed player.
private struct DemoIsland: View, @preconcurrency Animatable {
    var x: Double
    var y: Double
    let scale: Double

    @Environment(\.palette) private var palette

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(x, y) }
        set { (x, y) = (newValue.first, newValue.second) }
    }

    private static let land = Path(
        svg: "M150 138c44-34 112-22 152 2s88 26 98 84-22 74-30 120-60 66-118 58-88-6-122-44-42-70-34-116 12-72 54-104z")
    private static let hills = Path(
        svg: "M176 168c26-18 62-12 70 12s-14 42-44 40-52-34-26-52zM300 196c24-14 56-2 58 22s-26 36-46 28-36-36-12-50zM196 318c20-16 50-8 54 14s-22 30-42 26-32-24-12-40z")
    private static let lake = Path(svg: "M262 262c22-12 48 0 46 20s-30 26-48 18-20-26 2-38z")
    private static let road = Path(
        svg: "M146 246c30-8 50 16 82 8s26-52 62-56 40 40 44 66-20 42-26 70-22 40-46 46")
    private static let waves = Path(
        svg: "M58 350q9-8 18 0t18 0M420 110q9-8 18 0t18 0M96 92q9-8 18 0t18 0M400 420q9-8 18 0t18 0")
    private static let trees: [(Double, Double, Double)] = [
        (186, 186, 9), (206, 178, 7), (224, 196, 10), (318, 212, 9), (336, 224, 7), (214, 336, 9),
        (232, 344, 7), (168, 284, 8), (352, 292, 9),
    ]
    /// The corner of the roof, and of the door.
    private static let houses: [(CGPoint, CGPoint)] = [
        (CGPoint(x: 225, y: 238), CGPoint(x: 233, y: 243)),
        (CGPoint(x: 251, y: 226), CGPoint(x: 259, y: 231)),
        (CGPoint(x: 289, y: 330), CGPoint(x: 297, y: 335)),
    ]

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.water.color))
            context.translateBy(x: size.width / 2 - x * scale, y: size.height / 2 - y * scale)
            context.scaleBy(x: scale, y: scale)
            let round = StrokeStyle(lineWidth: 14, lineJoin: .round)
            context.fill(Self.land, with: .color(palette.land.color))
            context.stroke(Self.land, with: .color(palette.cork.color), style: round)
            context.fill(Self.hills, with: .color(palette.hill.color))
            context.fill(Self.lake, with: .color(palette.water.color))
            context.stroke(
                Self.road, with: .color(palette.road.color),
                style: StrokeStyle(lineWidth: 7, lineCap: .round, dash: [14, 11]))
            for (x, y, r) in Self.trees {
                let tree = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
                context.fill(tree, with: .color(palette.done.color))
            }
            for (roof, door) in Self.houses {
                let house = Path { path in
                    path.addLines([
                        roof, CGPoint(x: roof.x + 11, y: roof.y - 10),
                        CGPoint(x: roof.x + 22, y: roof.y), CGPoint(x: roof.x + 22, y: roof.y + 13),
                        CGPoint(x: roof.x, y: roof.y + 13),
                    ])
                    path.closeSubpath()
                }
                context.fill(house, with: .color(palette.sofa.color))
                context.stroke(
                    house, with: .color(palette.sofa2.color),
                    style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                context.fill(
                    Path(CGRect(x: door.x, y: door.y, width: 6, height: 8)),
                    with: .color(palette.paper.color))
            }
            context.stroke(
                Self.waves, with: .color(palette.road.color),
                style: StrokeStyle(lineWidth: 4, lineCap: .round))
        }
    }
}
#endif
