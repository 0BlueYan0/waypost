import Foundation
import WaypostKit

enum AppTab: CaseIterable {
    case home, feed, messages, map, quests
}

/// What lies over the tabs.
enum OpenChat: Equatable {
    case player(Player)
    /// One visit of the new message screen, which an answer arriving later can be matched to.
    case new(UUID)
}

struct Place: Equatable {
    var tab = AppTab.home
    var chat: OpenChat?
    /// The notifications of this server, which cover the tabs like a chat does.
    var notice = false

    mutating func openNotice() {
        chat = nil
        notice = true
    }

    /// What a tapped notification opens to, with nothing over it. The chat itself follows once the
    /// name of the other player is known.
    mutating func show(_ target: LinkTarget) {
        self = Place(tab: target == .feed ? .feed : .messages)
    }

    /// Whether that visit is still on screen, so that its answer may move on to a conversation.
    func isStillWriting(_ visit: UUID) -> Bool {
        chat == .new(visit)
    }

    /// What counts as read, which the model has to be told.
    func screen(gated: Bool) -> Screen {
        if gated || notice { return .other }
        switch chat {
        case .player(let player): return .chat(player.uuid)
        case .new: return .other
        case nil: return tab == .feed ? .feed : .other
        }
    }
}

enum Unread {
    /// Out of reach nothing new can be told, so the design shows no counts.
    static func shown(_ count: Int, link: LinkState) -> Int {
        link == .offline ? 0 : count
    }
}

/// The player an event leads to.
enum Partner {
    /// `nil` for yourself, which the server refuses.
    static func of(_ event: ServerEvent, me: Player) -> Player? {
        guard TimelineLogic.recipient(of: event, me: me) != nil else { return nil }
        return event.type == .msg && event.player?.uuid == me.uuid ? event.to : event.player
    }

    /// On the feed a player goes into its field. Offline that field is off, so the chat opens.
    static func fillsField(tab: AppTab, link: LinkState) -> Bool {
        tab == .feed && link != .offline
    }
}

#if canImport(SwiftUI)
import SwiftUI

enum OpenMenu {
    case server, filter
}

struct MainView: View {
    let store: ServerStore
    @Bindable var model: TimelineModel

    // A new model gets a new view, so another server or pairing starts from all of these.
    @State private var place = Place()
    @State private var menu: OpenMenu?
    @State private var showingPlayers = false
    @State private var confirmingRemoval = false
    @State private var reachable: Set<UUID> = []
    @State private var keyboard = false
    @State private var room: Int? = 1
    /// Counts up each time the field of the feed should get the keyboard.
    @State private var composeRequest = 0
    /// The chat of a tapped notification, while the phone does not know the other name yet.
    @State private var pendingChat = PendingChat()

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var gated: Bool { model.link == .needsPairing || model.link == .notAllowed }

    /// Those of the server on screen, once it has said that it can send any.
    private var notice: NoticeModel? {
        store.notice.flatMap { $0.available ? $0 : nil }
    }

    var body: some View {
        ZStack {
            base
                .accessibilityHidden(menu != nil || ((place.chat != nil || place.notice) && !gated))
            if let chat = place.chat, !gated {
                chatScreen(chat)
                    // With the field's own 12, 28 from the edge of the screen. On the keyboard,
                    // the 12 alone.
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        palette.ground.color.frame(height: keyboard ? 0 : Metrics.edge)
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                    .accessibilityHidden(menu != nil)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    .zIndex(1)
            }
            if place.notice && !gated, let notice {
                NoticeScreen(
                    model: model, notice: notice, openMenu: { menu = .server },
                    back: { place.notice = false })
                .accessibilityHidden(menu != nil)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                .zIndex(1)
            }
            if let menu {
                menuLayer(menu).zIndex(2)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.isDemo {
                DemoBanner(join: { store.pairing = PairPrefill() }, leave: { store.leaveDemo() })
            }
        }
        .environment(\.demo, store.isDemo)
        .animation(.easeOut(duration: 0.25), value: place.chat)
        .animation(.easeOut(duration: 0.25), value: place.notice)
        .foregroundStyle(palette.ink)
        .fontDesign(.rounded)
        .onChange(of: place.screen(gated: gated), initial: true) { _, screen in
            model.screen = screen
        }
        .onChange(of: model.link, initial: true) { _, link in
            guard link == .online, let notice = store.notice else { return }
            Task { await notice.load() }
        }
        .onChange(of: store.linked, initial: true) { openLink() }
        .onChange(of: model.events.count) { openPending() }
        .onChange(of: model.online) { openPending() }
        .onChange(of: model.link) { openPending() }
        .onChange(of: elsewhere) { openPending() }
        .task(id: model.link == .online ? pendingChat.request : nil) {
            guard model.link == .online, pendingChat.peer != nil else { return }
            await pendingChat.expire()
        }
        // A server that went back to an older mod takes the page with it.
        .onChange(of: notice == nil) { _, gone in
            if gone { place.notice = false }
        }
        .onChange(of: gated) {
            guard gated else { return }
            place.chat = nil
            place.notice = false
            menu = nil
            showingPlayers = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboard = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboard = false
        }
        .sheet(isPresented: $showingPlayers) {
            PlayersSheet(players: model.online, me: model.server.player, pick: pick)
                .schemePalette()
        }
        .alert("Remove \(model.server.name)?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) {
                Task { await store.remove(model.server.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var base: some View {
        if gated {
            GateScreen(
                model: model,
                pairAgain: { store.pairing = PairPrefill(address: model.server.address.absoluteString) },
                openMenu: { menu = .server })
        } else {
            tab
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !keyboard { tabBar }
                }
                // The keyboard is still avoided; only the home indicator's strip is used.
                .ignoresSafeArea(.container, edges: .bottom)
                .background(palette.ground.color.ignoresSafeArea())
        }
    }

    @ViewBuilder private var tab: some View {
        switch place.tab {
        case .home:
            HomeView(
                model: model, notice: notice, room: $room, openMenu: { menu = .server }, go: go,
                openChat: openChat, showPlayers: showPlayers, openNotice: openNotice)
        case .feed:
            ActivityView(
                model: model, composeRequest: composeRequest, openMenu: { menu = $0 }, pick: pick,
                showPlayers: showPlayers, newMessage: newMessage)
        case .messages:
            MessagesView(
                model: model, openMenu: { menu = .server }, openChat: openChat,
                newMessage: newMessage)
        case .map:
            MapScreen(store: store, model: model, openMenu: { menu = .server })
        case .quests:
            if store.isDemo {
                DemoQuestScreen()
            } else {
                LaterScreen(model: model, quests: true, openMenu: { menu = .server })
            }
        }
    }

    @ViewBuilder private func chatScreen(_ chat: OpenChat) -> some View {
        switch chat {
        case .player(let player):
            ChatView(model: model, peer: player, back: { place.chat = nil }, edit: { edited($0) })
                .id(player.uuid)
        case .new(let visit):
            // Sending goes on after the screen is left; only the move to the conversation is dropped.
            NewMessageView(
                model: model, back: { place.chat = nil },
                open: { player in if place.isStillWriting(visit) { openChat(player) } })
            .id(visit)
        }
    }

    private func openLink() {
        guard let target = store.takeLink(for: model.server.id), !gated else { return }
        menu = nil
        showingPlayers = false
        confirmingRemoval = false
        place.show(target)
        if case .chat(let player) = target {
            pendingChat.ask(player)
        } else {
            pendingChat.cancel()
        }
        openPending()
    }

    /// Whether the person has turned to something else since the tap.
    private var elsewhere: Bool {
        menu != nil || showingPlayers || confirmingRemoval || store.pairing != nil
    }

    private func openPending() {
        guard !gated,
            let player = pendingChat.take(
                online: model.online, events: model.events, me: model.server.player,
                link: model.link, elsewhere: elsewhere)
        else { return }
        openChat(player)
    }

    private func openNotice() {
        pendingChat.cancel()
        menu = nil
        showingPlayers = false
        place.openNotice()
    }

    private func go(_ tab: AppTab) {
        pendingChat.cancel()
        place = Place(tab: tab)
        menu = nil
    }

    private func newMessage() {
        pendingChat.cancel()
        place.chat = .new(UUID())
    }

    private func openChat(_ player: Player) {
        guard player.uuid != model.server.player.uuid else { return }
        pendingChat.cancel()
        showingPlayers = false
        menu = nil
        place.notice = false
        place.chat = .player(player)
    }

    private func showPlayers() {
        guard model.link != .offline else { return }
        menu = nil
        showingPlayers = true
    }

    private func pick(_ player: Player) {
        guard Partner.fillsField(tab: place.tab, link: model.link) else { return openChat(player) }
        showingPlayers = false
        model.draft = TimelineLogic.prefill(model.draft, to: player.name)
        composeRequest += 1
    }

    /// Where `edit` of the model put the text of a failed message of a chat.
    private func edited(_ key: DraftKey) {
        switch key {
        case .newMessage: newMessage()
        case .feed: place = Place(tab: .feed)
        case .chat: break
        }
    }

    // MARK: Tab bar

    private var tabBar: some View {
        let unread = Unread.shown(model.contacts.reduce(0) { $0 + $1.unread }, link: model.link)
        return HStack(spacing: 2) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                tabButton(tab, unread: tab == .messages ? unread : 0)
            }
        }
        .padding(Metrics.tight)
        .background(palette.bar.color, in: Capsule())
        .overlay { Capsule().stroke(palette.line.color, lineWidth: 1) }
        .padding(.horizontal, Metrics.edge)
        // From the edge of the screen.
        .padding(.bottom, 22)
    }

    private func tabButton(_ tab: AppTab, unread: Int) -> some View {
        let selected = place.tab == tab
        return Button {
            go(tab)
        } label: {
            VStack(spacing: 2) {
                IconView(tab.icon, size: 23, weight: 1.9)
                    .overlay(alignment: .topTrailing) {
                        Badge(unread, small: true).fixedSize().offset(x: 12, y: -6)
                    }
                Text(tab.title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.tabButton)
            .foregroundStyle(selected ? palette.tabInk : palette.muted)
            .background((selected ? palette.tabOn.color : .clear), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.steady)
        .accessibilityLabel(Text(tab.title))
        .accessibilityValue(unread > 0 ? Text("\(unread) unread") : Text(verbatim: ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("tab-\(tab)")
        .accessibilityShowsLargeContentViewer()
    }

    // MARK: Menus

    private func menuLayer(_ open: OpenMenu) -> some View {
        let alignment: Alignment =
            if open == .filter {
                .topTrailing
            } else if gated {
                .topLeading
            } else if place.notice {
                .topTrailing
            } else {
                switch place.tab {
                case .feed: .top
                case .messages: .topTrailing
                default: .topLeading
                }
            }
        return ZStack(alignment: alignment) {
            Button {
                menu = nil
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.steady)
            .ignoresSafeArea()
            .accessibilityLabel("Close")
            Group {
                switch open {
                case .server: serverMenu
                case .filter: filterMenu
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            // Just below the header.
            .padding(.top, 56)
            .padding(.horizontal, Metrics.edge)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { menu = nil }
    }

    private var serverMenu: some View {
        MenuPanel(width: 264) {
            ForEach(store.servers) { server in
                let current = server.id == model.server.id
                let up = current ? model.link == .online : reachable.contains(server.id)
                MenuRow(
                    title: Text(verbatim: server.name), selected: current, bold: true,
                    action: {
                        menu = nil
                        store.select(server.id)
                    }
                ) {
                    Circle()
                        .fill((up ? palette.live : palette.muted).color)
                        .frame(width: 12, height: 12)
                }
            }
            MenuDivider()
            if let notice, !gated {
                MenuRow(title: Text("Notifications"), bold: true, action: openNotice) {
                    IconView(.bell, size: 22, weight: 2.2).padding(.horizontal, -5)
                }
                .overlay(alignment: .trailing) {
                    if notice.state == .failed {
                        AlertMark().padding(.trailing, 12).allowsHitTesting(false)
                    }
                }
                .accessibilityValue(
                    notice.state == .failed
                        ? Text("The address of Bark no longer works") : Text(verbatim: ""))
                MenuDivider()
            }
            MenuRow(
                title: Text("Join a server"), color: palette.accentText,
                action: {
                    menu = nil
                    store.pairing = PairPrefill()
                }
            ) {
                // The plus is wider than a lamp; this keeps the titles in one column.
                IconView(.plus, size: 22, weight: 2.6).padding(.horizontal, -5)
            }
            MenuRow(
                title: Text("Remove server"), color: palette.danger,
                action: {
                    menu = nil
                    confirmingRemoval = true
                }
            ) {
                IconView(.close, size: 22, weight: 2.6).padding(.horizontal, -5)
            }
        }
        .task {
            reachable = []
            reachable = await store.reachableServers()
        }
    }

    private var filterMenu: some View {
        MenuPanel(width: 224) {
            ForEach(EventFilter.allCases, id: \.self) { filter in
                MenuRow(
                    title: Text(filter.title), selected: model.filter == filter,
                    action: {
                        model.filter = filter
                        menu = nil
                    }
                ) {
                    IconView(filter.icon, size: 22, weight: 1.9)
                }
            }
        }
    }
}

extension AppTab {
    var title: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .feed: "Activity"
        case .messages: "Messages"
        case .map: "Map"
        case .quests: "Quests"
        }
    }

    var icon: Icon {
        switch self {
        case .home: .home
        case .feed: .activity
        case .messages: .message
        case .map: .map
        case .quests: .quests
        }
    }
}

/// The name of the server, which opens the menu of servers. Large as the title of a screen.
struct ServerButton: View {
    let name: String
    var large = false
    let action: () -> Void

    @Environment(\.demo) private var demo

    var body: some View {
        // The demo is not a server among others.
        if !demo { button }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: large ? Metrics.small : Metrics.tight) {
                Text(verbatim: name)
                    .font(.system(large ? .title : .body, design: .rounded, weight: .bold))
                    .lineLimit(1)
                IconView(.chevron, size: large ? 22 : 18, weight: 2.8)
            }
            .frame(minWidth: Metrics.minTap, minHeight: Metrics.field)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityLabel("Switch server")
        .accessibilityValue(Text(verbatim: name))
    }
}

/// The whole screen when the server turns this device or player away.
private struct GateScreen: View {
    let model: TimelineModel
    let pairAgain: () -> Void
    let openMenu: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        let repair = model.link == .needsPairing
        ZStack {
            GateWall()
            VStack(spacing: Metrics.section) {
                HStack {
                    ServerButton(name: model.server.name, large: true, action: openMenu)
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 10)
                (repair ? Text("Pair again to continue") : Text("You cannot use this server"))
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Metrics.small)
                    .accessibilityAddTraits(.isHeader)
                DoorArt(sign: repair ? .key : .blocked)
                    .frame(maxWidth: 256, maxHeight: 402)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                Group {
                    if repair {
                        PrimaryButton(action: pairAgain) {
                            IconView(.scan, size: 24, weight: 2.2)
                            Text("Pair again")
                        }
                    } else {
                        PrimaryButton(action: openMenu) { Text("Choose another server") }
                    }
                }
                // 40 below the door with the spacing above.
                .padding(.top, Metrics.edge)
            }
            .padding(.horizontal, Metrics.edge)
            // From the edge of the screen.
            .padding(.bottom, 48)
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }
}

/// The map and the quests, which are not there yet.
struct LaterScreen: View {
    let model: TimelineModel
    let quests: Bool
    let openMenu: () -> Void

    var body: some View {
        LaterContent(model: model, quests: quests, openMenu: openMenu)
            .schemePalette(lightsOut: model.link == .offline)
    }
}

private struct LaterContent: View {
    let model: TimelineModel
    let quests: Bool
    let openMenu: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            LaterWall()
            VStack(spacing: Metrics.section) {
                HStack(spacing: Metrics.small) {
                    ServerButton(name: model.server.name, large: true, action: openMenu)
                    Spacer(minLength: 0)
                    if model.link == .offline {
                        PillLabel(.offline, Text("Offline"), style: .header)
                    }
                }
                .padding(.horizontal, Metrics.edge)
                // The design's title row has this much of its own, before the content's 48.
                .padding(.bottom, 10)
                Group {
                    if quests { QuestBoard() } else { MapBoard() }
                }
                // With the spacing above, the 48 the design leaves below the header.
                .padding(.top, Metrics.section)
                Text("Not open yet")
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, Metrics.small)
                    .foregroundStyle(palette.pinInk)
                    .background(palette.pinBg.color, in: RoundedRectangle(cornerRadius: Metrics.bubble))
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(palette.ink)
    }
}
#endif
