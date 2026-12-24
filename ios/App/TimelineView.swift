import SwiftUI
import WaypostKit

/// The timeline screen. Named so, because SwiftUI already has a `TimelineView`.
struct ActivityView: View {
    let store: ServerStore
    @Bindable var model: TimelineModel

    /// Whether the reader is at the bottom, and so wants to see what arrives. Rows being added
    /// does not change it, only scrolling does.
    @State private var follows = true
    @State private var moving = false
    @State private var onScreen: Set<TimelineRow.ID> = []
    @State private var showingPlayers = false
    @State private var confirmingRemoval = false
    @FocusState private var composing: Bool

    private static let bottom = "bottom"

    private var rows: [TimelineRow] { model.rows(calendar: .current) }

    var body: some View {
        NavigationStack {
            list
                .safeAreaInset(edge: .top, spacing: 0) { banner }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ComposeBar(model: model, focused: $composing)
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .onAppear { model.screen = .feed }
        .sheet(isPresented: $showingPlayers) {
            PlayersSheet(players: model.online, me: model.server.player, pick: pick)
        }
        .alert("Remove \(model.server.name)?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) {
                Task { await store.remove(model.server.id) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var list: some View {
        let rows = rows
        let players = model.playerNames
        return ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: a lazy stack only estimates heights, so jumping to the bottom landed
                // short of it. `shown` keeps the number of rows small.
                VStack(alignment: .leading, spacing: 6) {
                    if model.hasOlder {
                        earlier(proxy)
                    }
                    ForEach(rows) { row in
                        switch row.kind {
                        case .day(let date): DayRow(date: date)
                        case .new: NewRow()
                        case .event(let event):
                            EventRow(event: event, me: model.server.player, players: players, pick: pick)
                        }
                    }
                    Color.clear.frame(height: 1).id(Self.bottom)
                }
                .scrollTargetLayout()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: ScrollPlace.self, of: ScrollPlace.init) { old, new in
                // A new height means rows or the keyboard moved the bottom, not the reader.
                if old.content == new.content && old.visible == new.visible { follows = new.atBottom }
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting { follows = false }
                moving = phase != .idle
                guard phase == .idle else { return }
                let place = ScrollPlace(context.geometry)
                follows = place.atBottom
                // Only for someone who scrolled there: the top is also in sight before the first
                // jump to the bottom.
                if place.nearTop && !follows && model.loadsByItself { loadOlder(proxy) }
            }
            .onScrollTargetVisibilityChange(idType: TimelineRow.ID.self, threshold: 0.5) { ids in
                onScreen = Set(ids)
            }
            .onChange(of: model.events.last?.seq) {
                guard follows else { return }
                model.showRecent()
                scrollToBottom(proxy)
            }
            .onChange(of: composing) {
                if composing && follows { scrollToBottom(proxy) }
            }
        }
        .overlay {
            if model.events.isEmpty && model.link == .online {
                ContentUnavailableView("No events yet", systemImage: "clock")
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        Task {
            // The new rows have to be laid out before there is somewhere to scroll to.
            try? await Task.sleep(for: .milliseconds(50))
            proxy.scrollTo(Self.bottom, anchor: .bottom)
        }
    }

    private func earlier(_ proxy: ScrollViewProxy) -> some View {
        Button {
            loadOlder(proxy)
        } label: {
            HStack {
                if model.loadingOlder { ProgressView() }
                Label("Load earlier", systemImage: "arrow.up")
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(model.loadingOlder)
    }

    private func loadOlder(_ proxy: ScrollViewProxy) {
        guard !model.loadingOlder else { return }
        Task {
            var anchor: TimelineRow.ID?
            var wasAtBottom = false
            await model.loadOlder {
                // Rows added during a scroll make the jump back get lost.
                while moving { try? await Task.sleep(for: .milliseconds(50)) }
                // The top event on screen stays where it is once older ones are above it.
                anchor = rows.first {
                    if case .event = $0.kind { onScreen.contains($0.id) } else { false }
                }?.id
                wasAtBottom = follows
            }
            try? await Task.sleep(for: .milliseconds(50))
            if wasAtBottom {
                proxy.scrollTo(Self.bottom, anchor: .bottom)
            } else if let anchor {
                proxy.scrollTo(anchor, anchor: .top)
            }
        }
    }

    private func pick(_ name: String) {
        showingPlayers = false
        model.draft = TimelineLogic.prefill(model.draft, to: name)
        composing = true
    }

    @ViewBuilder private var banner: some View {
        switch model.link {
        case .needsPairing:
            Button {
                store.pairing = PairPrefill(address: model.server.address.absoluteString)
            } label: {
                Label("Pair again", systemImage: "key.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .padding(8)
            .background(.bar)
        case .notAllowed:
            Label("This server does not allow you", systemImage: "hand.raised.fill")
                .frame(maxWidth: .infinity)
                .padding(8)
                .foregroundStyle(.red)
                .background(.bar)
        default:
            EmptyView()
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Servers", selection: Binding(get: { model.server.id }, set: store.select)) {
                    ForEach(store.servers) { server in
                        Text(verbatim: server.name).tag(server.id)
                    }
                }
                Button("Add server", systemImage: "plus") { store.pairing = PairPrefill() }
                Button("Remove server", systemImage: "trash", role: .destructive) {
                    confirmingRemoval = true
                }
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: model.server.name).font(.headline).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption).accessibilityHidden(true)
                }
                .frame(maxWidth: 190, alignment: .leading)
            }
        }
        ToolbarItem(placement: .topBarTrailing) { status }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("Filter", systemImage: model.filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
                ForEach(EventFilter.allCases.filter { $0 != .all }, id: \.self) { filter in
                    Toggle(filter.title, isOn: shows(filter))
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.link {
        case .online:
            Button {
                showingPlayers = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("\(model.online.count) online")
                }
            }
        case .connecting:
            ProgressView().accessibilityLabel("Connecting")
        case .offline:
            HStack(spacing: 4) {
                Image(systemName: "wifi.slash").accessibilityHidden(true)
                Text("Offline")
            }
            .foregroundStyle(.secondary)
        case .needsPairing, .notAllowed:
            EmptyView()
        }
    }

    /// Turning the chosen one off goes back to everything.
    private func shows(_ filter: EventFilter) -> Binding<Bool> {
        Binding(
            get: { model.filter == filter },
            set: { model.filter = $0 ? filter : .all })
    }
}

extension EventFilter {
    var title: LocalizedStringKey {
        switch self {
        // Not an item of the menu.
        case .all: "Filter"
        case .chat: "Chat"
        case .privateMessage: "Private messages"
        case .presence: "Joins and leaves"
        case .death: "Deaths"
        case .progress: "Advancements"
        case .server: "Server"
        }
    }
}

private struct ScrollPlace: Equatable {
    let content: CGFloat
    let visible: CGFloat
    let atBottom: Bool
    let nearTop: Bool

    init(_ geometry: ScrollGeometry) {
        content = geometry.contentSize.height
        visible = geometry.containerSize.height
        atBottom = geometry.visibleRect.maxY >= geometry.contentSize.height - 40
        nearTop = geometry.visibleRect.minY <= 100
    }
}

private struct DayRow: View {
    let date: Date

    var body: some View {
        Text(date, format: .dateTime.year().month().day().weekday())
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct NewRow: View {
    var body: some View {
        HStack {
            line
            Text("New").font(.footnote.weight(.semibold)).foregroundStyle(.red)
            line
        }
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        Rectangle().fill(.red).frame(height: 1)
    }
}
