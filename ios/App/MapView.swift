import Foundation
import WaypostKit

#if canImport(SwiftUI)
import SwiftUI

/// The map tab.
struct MapScreen: View {
    let store: ServerStore
    let model: TimelineModel
    let openMenu: () -> Void

    private enum Found {
        /// Without a token there is nothing to ask with.
        case nothing
        case map(MapModel)
    }

    @State private var found: Found?

    var body: some View {
        // A fixed container, so that changing branch does not run the modifiers again.
        ZStack {
            switch found {
            case .some(.map(let map)):
                MapContent(timeline: model, map: map, openMenu: openMenu)
                    .id(ObjectIdentifier(map))
            case .some(.nothing):
                MapWall(timeline: model, noMap: false, retry: find, openMenu: openMenu)
                    .schemePalette(lightsOut: true)
            case .none:
                Color.clear
            }
        }
        .task(id: ObjectIdentifier(model)) { find() }
    }

    private func find() {
        found = MapHolder.model(for: model, store: store).map(Found.map) ?? .nothing
    }
}

private struct MapContent: View {
    let timeline: TimelineModel
    let map: MapModel
    let openMenu: () -> Void

    var body: some View {
        let offline = timeline.link == .offline || map.status == .failed
        // With a `Group` the new branch may appear before the old one disappears, and the model
        // would be left thinking the tab is not on screen.
        ZStack {
            if offline || map.status == .noMap {
                MapWall(timeline: timeline, noMap: !offline, retry: retry, openMenu: openMenu)
            } else {
                LiveMap(timeline: timeline, map: map, openMenu: openMenu)
            }
        }
        .schemePalette(lightsOut: offline)
        .onAppear { map.appear() }
        .onDisappear { map.disappear() }
    }

    private func retry() {
        if timeline.link == .offline {
            timeline.stop()
            timeline.start()
        }
        map.retry()
    }
}

/// The room with the framed map, when there is no map to show.
private struct MapWall: View {
    let timeline: TimelineModel
    let noMap: Bool
    let retry: () -> Void
    let openMenu: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            LaterWall()
            VStack(spacing: Metrics.section) {
                HStack(spacing: Metrics.small) {
                    ServerButton(name: timeline.server.name, large: true, action: openMenu)
                    Spacer(minLength: 0)
                    if !noMap { PillLabel(.offline, Text("Offline"), style: .header) }
                }
                .padding(.horizontal, Metrics.edge)
                .padding(.bottom, 10)
                MapBoard(noMap: noMap)
                    .padding(.top, Metrics.section)
                (noMap ? Text("This server has no map") : Text("Cannot reach the server"))
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
                    .padding(.vertical, Metrics.small)
                    .foregroundStyle(palette.pinInk)
                    .background(palette.pinBg.color, in: RoundedRectangle(cornerRadius: Metrics.bubble))
                    .padding(.horizontal, Metrics.section)
                // A server without a map is asked again by itself.
                if !noMap {
                    Button(action: retry) {
                        HStack(spacing: Metrics.small) {
                            IconView(.retry, size: 22, weight: 2.4)
                            Text("Retry")
                        }
                        .font(.system(.body, design: .rounded, weight: .bold))
                        .padding(.horizontal, Metrics.section)
                        .frame(minHeight: Metrics.primaryButton)
                        .foregroundStyle(palette.pinInk)
                        .background(palette.pinBg.color, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.steady)
                }
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(palette.ink)
    }
}

private enum MapSheet: Int, Identifiable {
    case maps, players
    var id: Int { rawValue }
}

/// The web map with the buttons of the app over it.
private struct LiveMap: View {
    let timeline: TimelineModel
    let map: MapModel
    let openMenu: () -> Void

    @Environment(\.palette) private var palette
    @Environment(\.demo) private var demo
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sheet: MapSheet?

    var body: some View {
        ZStack {
            palette.mapLoad.color.ignoresSafeArea()
            if let surface = map.web as? any MapSurface {
                MapPageView(surface: surface).ignoresSafeArea()
            } else if let web = map.web as? DemoMapWeb {
                DemoMapView(web: web, me: timeline.server.player).ignoresSafeArea()
            }
            // BlueMap keeps the followed player in the middle of its page.
            if map.following && map.status == .ready {
                // Filling the screen first, so that its middle is the page's middle.
                FollowRing().frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
            }
            LinearGradient(colors: [palette.ground.color, palette.ground.color.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 64)
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if map.status == .loading {
                MapLoading()
            }
            VStack(spacing: 0) {
                header
                Spacer(minLength: 0)
                if map.status == .ready { bottom }
            }
        }
        .foregroundStyle(palette.ink)
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .maps: MapsSheet(map: map)
                case .players: MapPlayersSheet(map: map)
                }
            }
            .schemePalette()
        }
    }

    private var header: some View {
        WrapLayout(placement: .leading, spacing: Metrics.small, lineSpacing: Metrics.small) {
            // The demo is not a server among others.
            if !demo {
                Button(action: openMenu) {
                    HStack(spacing: Metrics.tight) {
                        Text(verbatim: timeline.server.name).lineLimit(1)
                        IconView(.chevron, size: 18, weight: 2.8)
                    }
                    .padding(.leading, Metrics.edge)
                    .padding(.trailing, 12)
                    .frame(minHeight: Metrics.field)
                    .modifier(MapCard(radius: 24))
                }
                .buttonStyle(.steady)
                .accessibilityLabel("Switch server")
                .accessibilityValue(Text(verbatim: timeline.server.name))
            }
            if let name = map.mapName {
                Button {
                    sheet = .maps
                } label: {
                    HStack(spacing: Metrics.small) {
                        IconView(.layers, size: 22, weight: 2)
                        name.text.lineLimit(1)
                        IconView(.chevron, size: 18, weight: 2.8)
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 12)
                    .frame(minHeight: Metrics.field)
                    .modifier(MapCard(radius: 24))
                }
                .buttonStyle(.steady)
                .accessibilityLabel("Change map")
                .accessibilityValue(name.text)
            }
        }
        .font(.system(.body, design: .rounded, weight: .bold))
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.edge)
    }

    private var bottom: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let lost = map.lost {
                HStack(spacing: 12) {
                    IconView(.mapOff, size: 24, weight: 2.1)
                    Text("\(lost.name) is not on the map")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(.body, design: .rounded, weight: .bold))
                .padding(.horizontal, Metrics.edge)
                .padding(.vertical, 12)
                .frame(minHeight: 52)
                .modifier(MapCard(radius: 26))
                .accessibilityElement(children: .combine)
            }
            if let player = map.tracked { track(player) }
            if map.nobody {
                HStack(spacing: 12) {
                    IconView(.people, size: 26, weight: 2)
                    Text("Nobody is online")
                }
                .font(.system(.body, design: .rounded, weight: .bold))
                .padding(.horizontal, Metrics.edge)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 64)
                .modifier(MapCard(radius: 32))
                .accessibilityElement(children: .combine)
            } else {
                dock
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, 12)
    }

    private func track(_ player: Player) -> some View {
        let following = map.following
        return Button {
            map.tap(player)
        } label: {
            HStack(spacing: 10) {
                AvatarView(player, me: map.me, size: 36)
                HStack(spacing: Metrics.tight) {
                    following ? Text("Following") : Text("Follow")
                    Text(verbatim: player.name).lineLimit(1)
                }
                IconView(following ? .close : .aim, size: 22, weight: 2.4)
                    .foregroundStyle(following ? palette.accentInk : palette.accentText)
            }
            .font(.system(.subheadline, design: .rounded, weight: .bold))
            .padding(.leading, 10)
            .padding(.trailing, Metrics.edge)
            .padding(.vertical, Metrics.small)
            .frame(minHeight: 52)
            .foregroundStyle(following ? palette.accentInk : palette.accentText)
            .modifier(MapCard(radius: 26, fill: following ? palette.accent : nil))
        }
        .buttonStyle(.steady)
        .accessibilityLabel(following ? Text("Stop following \(player.name)") : Text("Follow \(player.name)"))
    }

    private var dock: some View {
        let large = typeSize >= .xxLarge
        return HStack(alignment: .bottom, spacing: 12) {
            // On the narrowest phones four do not fit beside the button.
            ViewThatFits(in: .horizontal) {
                if !large { row(room: 4, width: 66) }
                row(room: 3, width: large ? 84 : 66)
                row(room: 2, width: large ? 84 : 66)
            }
            Spacer(minLength: 0)
            if map.selfOnMap {
                Button {
                    map.goSelf()
                } label: {
                    IconView(.nav, size: 25, weight: 2.3)
                        .foregroundStyle(palette.accentText)
                        .frame(width: 52, height: 52)
                        .modifier(MapCard(radius: 26))
                }
                .buttonStyle(.steady)
                .accessibilityLabel("Go to yourself")
            }
        }
    }

    @ViewBuilder
    private func row(room: Int, width: CGFloat) -> some View {
        let dock = map.dock(room: room)
        if !dock.shown.isEmpty {
            HStack(alignment: .top, spacing: Metrics.tight) {
                ForEach(dock.shown) { pin in
                    cell(pin, width: width)
                }
                if dock.more > 0 { more(dock.more, width: width) }
            }
            .padding(6)
            .modifier(MapCard(radius: 32))
        }
    }

    private func cell(_ pin: MapPin, width: CGFloat) -> some View {
        let fill: Paint? = !pin.selected ? nil : pin.following ? palette.accent : palette.tabOn
        let ink = !pin.selected ? palette.ink : pin.following ? palette.accentInk : palette.tabInk
        let name = pin.player.name
        let say =
            !pin.selected
            ? Text("Find \(name)") : pin.following ? Text("Stop following \(name)") : Text("Follow \(name)")
        return Button {
            map.tap(pin.player)
        } label: {
            VStack(spacing: Metrics.tight) {
                AvatarView(pin.player, me: map.me, size: 44)
                    .overlay(alignment: .bottomTrailing) {
                        if pin.away {
                            IconView(pin.lost ? .mapOff : .layers, size: 15, weight: 2.4)
                                .foregroundStyle(palette.markInk)
                                .padding(3)
                                .background(palette.markBg.color, in: Circle())
                                .offset(x: 6, y: 6)
                        }
                    }
                Text(verbatim: name)
                    .font(.system(.footnote, design: .rounded, weight: .bold))
                    .lineLimit(1)
            }
            .padding(.horizontal, Metrics.tight)
            .padding(.vertical, 6)
            .frame(width: width)
            .foregroundStyle(ink)
            .background((fill?.color ?? .clear), in: RoundedRectangle(cornerRadius: 26))
            .contentShape(RoundedRectangle(cornerRadius: 26))
        }
        .buttonStyle(.steady)
        .accessibilityLabel(say)
        .accessibilityValue(pin.lost ? Text("No map") : Text(verbatim: ""))
    }

    private func more(_ count: Int, width: CGFloat) -> some View {
        Button {
            sheet = .players
        } label: {
            VStack(spacing: Metrics.tight) {
                Text(verbatim: "+\(count)")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.tabInk)
                    .frame(width: 44, height: 44)
                    .background(palette.tabOn.color, in: RoundedRectangle(cornerRadius: 16))
                Text("All")
                    .font(.system(.footnote, design: .rounded, weight: .bold))
                    .lineLimit(1)
            }
            .padding(.horizontal, Metrics.tight)
            .padding(.vertical, 6)
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .accessibilityLabel("All players")
    }
}

/// The floating surface of everything over the map.
private struct MapCard: ViewModifier {
    let radius: CGFloat
    var fill: Paint?

    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        content
            .background {
                shape.fill((fill ?? palette.bar).color)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
            }
            .overlay { shape.stroke(palette.mapEdge.color, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(shape)
    }
}

/// The lower half of a ring, under the head of the followed player.
private struct FollowRing: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            Circle().strokeBorder(.white, lineWidth: 10).frame(width: 62, height: 62)
            Circle().strokeBorder(palette.accent.color, lineWidth: 4).frame(width: 56, height: 56)
        }
        .mask(alignment: .bottom) {
            Rectangle().frame(height: 29)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The grid that stands for the map until it is there.
private struct MapLoading: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.mapLoad.color))
                var lines = Path()
                for x in stride(from: 63.5, to: size.width, by: 64) {
                    lines.move(to: CGPoint(x: x, y: 0))
                    lines.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: 63.5, to: size.height, by: 64) {
                    lines.move(to: CGPoint(x: 0, y: y))
                    lines.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(lines, with: .color(palette.line.color), lineWidth: 1)
            }
            .ignoresSafeArea()
            HStack(spacing: 12) {
                Spinner(size: 26)
                Text("Loading the map")
                    .font(.system(.body, design: .rounded, weight: .bold))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .modifier(MapCard(radius: 28))
            .accessibilityElement(children: .combine)
        }
    }
}

extension MapName {
    /// The game's three dimensions in the language of the app.
    fileprivate var text: Text {
        switch self {
        case .overworld: Text("Overworld")
        case .nether: Text("The Nether")
        case .end: Text("The End")
        case .other(let name): Text(verbatim: name)
        }
    }
}

/// Every map of the server, those with players first.
private struct MapsSheet: View {
    let map: MapModel

    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetList(title: Text("Map")) {
            ForEach(map.choices) { choice in
                Rectangle().fill(palette.line.color).frame(height: 1)
                Button {
                    map.pick(map: choice.id)
                    dismiss()
                } label: {
                    HStack(spacing: Metrics.small) {
                        choice.name.text
                            .font(.system(.body, design: .rounded, weight: .bold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // A crowded map shows the first few; all of them are in the list of players.
                        ForEach(choice.who.prefix(5), id: \.uuid) { player in
                            AvatarView(player, me: map.me, size: 32)
                        }
                        IconView(.check, size: 24, weight: 2.6)
                            .foregroundStyle(palette.accentText)
                            .opacity(choice.current ? 1 : 0)
                    }
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.steady)
                .accessibilityValue(Text(verbatim: choice.who.map(\.name).formatted(.list(type: .and))))
                .accessibilityAddTraits(choice.current ? .isSelected : [])
            }
        }
    }
}

/// Everyone but you, by the map they are on.
private struct MapPlayersSheet: View {
    let map: MapModel

    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetList(title: Text("Players")) {
            ForEach(map.groups) { group in
                HStack(spacing: Metrics.small) {
                    IconView(group.mapID == nil ? .mapOff : .layers, size: 20, weight: 2.2)
                    group.mapID.flatMap { map.name(of: $0) }?.text ?? Text("No map")
                }
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .foregroundStyle(palette.muted)
                .padding(.top, Metrics.edge)
                .padding(.bottom, Metrics.small)
                .accessibilityAddTraits(.isHeader)
                ForEach(group.pins) { pin in
                    Rectangle().fill(palette.line.color).frame(height: 1)
                    Button {
                        map.find(pin.player)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            AvatarView(pin.player, me: map.me, size: 44)
                            // A long name may break after an underscore.
                            Text(verbatim: pin.player.name.replacingOccurrences(of: "_", with: "_\u{200B}"))
                                .font(.system(.body, design: .rounded, weight: .bold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if pin.following {
                                IconView(.check, size: 24, weight: 2.6).foregroundStyle(palette.accentText)
                            }
                        }
                        .padding(.vertical, Metrics.tight)
                        .frame(minHeight: 60)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.steady)
                    .accessibilityLabel("Find \(pin.player.name)")
                    .accessibilityAddTraits(pin.following ? .isSelected : [])
                }
            }
        }
    }
}

/// The scrolling sheet with a title, as the list of players of the home screen looks.
private struct SheetList<Content: View>: View {
    let title: Text
    @ViewBuilder let content: Content

    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                title
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .padding(.bottom, Metrics.small)
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.top, Metrics.section)
        }
        .foregroundStyle(palette.ink)
        // Lists that are long enough to want more than half of the screen.
        .presentationDetents([.fraction(0.76), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(palette.pop.color)
        .presentationCornerRadius(Metrics.sheet)
        .fontDesign(.rounded)
    }
}
#endif
