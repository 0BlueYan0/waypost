import Foundation
import WaypostKit

/// Who gets a place on the sofa, and how many do not.
struct SofaSeats {
    let players: [Player]
    let more: Int

    init(_ online: [Player]) {
        players = Array(online.prefix(3))
        more = online.count - players.count
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// Three rooms side by side, the living room in the middle.
struct HomeView: View {
    let model: TimelineModel
    /// `nil` on a server that cannot send any, which has no bell.
    let notice: NoticeModel?
    @Binding var room: Int?
    let openMenu: () -> Void
    let go: (AppTab) -> Void
    let openChat: (Player) -> Void
    let showPlayers: () -> Void
    let openNotice: () -> Void

    var body: some View {
        HomeScene(home: self)
            // Out of reach, the lights go out.
            .schemePalette(lightsOut: model.link == .offline)
    }
}

/// Apart from `HomeView`, so that it reads the palette that one sets.
private struct HomeScene: View {
    let home: HomeView

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var model: TimelineModel { home.model }
    private var me: Player { model.server.player }
    private var current: Int { home.room ?? 1 }

    var body: some View {
        ZStack {
            rooms
            VStack(spacing: 0) {
                header
                Spacer(minLength: 0)
                arrows
            }
        }
        .foregroundStyle(palette.ink)
    }

    private var rooms: some View {
        GeometryReader { screen in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    Group {
                        LeftRoom().id(0)
                        livingRoom.id(1)
                        RightRoom(bell: bell, open: home.openNotice).id(2)
                    }
                    .frame(width: screen.size.width, height: screen.size.height)
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: home.$room)
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(UnitPoint(x: Double(current) / 2, y: 0), for: .initialOffset)
        }
        .ignoresSafeArea()
    }

    private var bell: NoticeBell? {
        switch home.notice?.state {
        case nil: nil
        case .off: .quiet
        case .on: .ringing
        case .failed: .broken
        }
    }

    private var header: some View {
        HStack(spacing: Metrics.small) {
            ServerButton(name: model.server.name, large: true, action: home.openMenu)
            Spacer(minLength: 0)
            if model.link == .offline {
                PillLabel(.offline, Text("Offline"), style: .header)
            }
        }
        .padding(.horizontal, Metrics.edge)
    }

    private var arrows: some View {
        HStack(spacing: Metrics.tight) {
            arrow(.back, "Room on the left", to: current - 1)
            HStack(spacing: Metrics.small) {
                ForEach(0..<3, id: \.self) { index in
                    Capsule()
                        .frame(width: index == current ? 24 : 8, height: 8)
                        .opacity(index == current ? 1 : 0.4)
                }
            }
            .accessibilityHidden(true)
            arrow(.next, "Room on the right", to: current + 1)
                // The bell that needs a look is out of sight from the other rooms.
                .overlay(alignment: .topTrailing) {
                    if bell == .broken && current != 2 {
                        Circle()
                            .fill(palette.badge.color)
                            .frame(width: 12, height: 12)
                            .padding(.top, Metrics.small)
                            .padding(.trailing, Metrics.tight)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityValue(
                    bell == .broken && current != 2
                        ? Text("The address of Bark no longer works") : Text(verbatim: ""))
        }
    }

    private func arrow(_ icon: Icon, _ title: LocalizedStringKey, to target: Int) -> some View {
        let there = (0...2).contains(target)
        return Button {
            withAnimation(reduceMotion ? nil : .default) { home.room = target }
        } label: {
            IconView(icon, size: 24, weight: 2.8)
                .frame(width: Metrics.field, height: Metrics.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .opacity(there ? 1 : 0.25)
        .disabled(!there)
        .accessibilityLabel(Text(title))
    }

    private var livingRoom: some View {
        MiddleRoom { spot in
            button(for: spot)
        } television: {
            television
        } sofa: {
            sofa
        }
    }

    @ViewBuilder private func button(for spot: RoomSpot) -> some View {
        switch spot {
        case .map:
            self.spot(spot, PillLabel(.map, Text("Map"))) { home.go(.map) }
                .accessibilityLabel("Map")
        case .quests:
            self.spot(spot, PillLabel(.quests, Text("Quests"))) { home.go(.quests) }
                .accessibilityLabel("Quests")
        case .feed:
            let unread = Unread.shown(model.feedUnread, link: model.link)
            self.spot(spot, PillLabel(.activity, Text("Activity"))) { home.go(.feed) }
                .overlay(alignment: .topTrailing) {
                    Badge(unread).offset(x: 8, y: -8).allowsHitTesting(false)
                }
                .accessibilityLabel("Activity")
                .accessibilityValue(
                    unread > 0 ? Text("\(unread) unread") + Text(verbatim: ", \(activity)") : Text(verbatim: activity))
        case .players:
            playersSpot
        case .messages:
            let unread = Unread.shown(model.contacts.reduce(0) { $0 + $1.unread }, link: model.link)
            self.spot(spot, PillLabel(.message, Text("Messages"))) { home.go(.messages) }
                .overlay(alignment: .topTrailing) {
                    Badge(unread).offset(x: -2).allowsHitTesting(false)
                }
                .accessibilityLabel("Messages")
                .accessibilityValue(unread > 0 ? Text("\(unread) unread") : Text(verbatim: ""))
        }
    }

    /// The whole frame and all of the label answer, also where the label sticks out of the frame.
    private func spot(_ spot: RoomSpot, _ label: some View, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Color.clear.contentShape(Rectangle())
                label.roomLabel(spot)
            }
        }
        .buttonStyle(.steady)
    }

    @ViewBuilder private var playersSpot: some View {
        switch model.link {
        case .offline:
            spot(.players, PillLabel(.offline, Text("Offline")), action: home.showPlayers)
                .accessibilityLabel("Offline")
        case .connecting:
            spot(.players, connecting, action: home.showPlayers)
                .accessibilityLabel("Connecting")
        default:
            spot(.players, PillLabel(.people, Text("Online \(model.online.count)")), action: home.showPlayers)
                .accessibilityLabel("Online \(model.online.count)")
        }
    }

    private var connecting: some View {
        Spinner(size: 19)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .foregroundStyle(palette.pinInk)
            .background(palette.pinBg.color, in: Capsule())
    }

    private var sofa: some View {
        let seats = SofaSeats(model.online)
        return HStack(spacing: 14) {
            ForEach(seats.players, id: \.uuid) { player in
                Button {
                    if player.uuid == me.uuid { home.showPlayers() } else { home.openChat(player) }
                } label: {
                    SofaAvatar(player, me: me).contentShape(Rectangle())
                }
                .buttonStyle(.steady)
                .accessibilityLabel(
                    player.uuid == me.uuid ? Text("You") : Text("Message \(player.name)"))
            }
            if seats.more > 0 {
                Button(action: home.showPlayers) {
                    Text(verbatim: "+\(seats.more)")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .padding(.horizontal, Metrics.small)
                        .frame(minWidth: Metrics.minTap, minHeight: Metrics.minTap)
                        .foregroundStyle(palette.pinInk)
                        .background(palette.pinBg.color, in: Capsule())
                }
                .buttonStyle(.steady)
                .accessibilityLabel("\(model.online.count) players online")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The words on the television.
    private var activity: String {
        guard let event = model.lastActivity else { return String(localized: "No activity yet") }
        switch event.type {
        case .join: return String(localized: "Join")
        case .leave: return String(localized: "Leave")
        case .serverStart: return String(localized: "Server started")
        case .serverStop: return String(localized: "Server stopped")
        default: return EventWords.body(of: event, players: model.playerNames)
        }
    }

    private var television: some View {
        let type = model.lastActivity?.type
        let colors = type.map(palette.eventColors) ?? (fill: palette.leave, ink: palette.leaveInk)
        return VStack(spacing: Metrics.small) {
            IconView(type?.icon ?? .activity, size: 29, weight: 2.1)
                .foregroundStyle(colors.ink)
                .frame(width: 56, height: 56)
                .background(colors.fill.color, in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.45), lineWidth: 3) }
            Text(verbatim: activity)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .foregroundStyle(.white)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        // The spot above reads it.
        .accessibilityHidden(true)
    }
}
#endif
