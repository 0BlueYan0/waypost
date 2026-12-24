import SwiftUI
import WaypostKit

/// The timeline screen. Named so, because SwiftUI already has a `TimelineView`.
struct ActivityView: View {
    @Bindable var model: TimelineModel
    /// Counts up each time the field should get the keyboard.
    let composeRequest: Int
    let openMenu: (OpenMenu) -> Void
    let pick: (Player) -> Void
    let showPlayers: () -> Void
    let newMessage: () -> Void

    @Environment(\.palette) private var palette

    @State private var follow = BottomFollow()
    @State private var moving = false
    @State private var onScreen: Set<TimelineRow.ID> = []
    @FocusState private var composing: Bool

    private static let bottom = "bottom"

    private var rows: [TimelineRow] { model.rows(calendar: .current) }

    /// The messages that did not get through, which stay below everything.
    private var failed: [FailedMessage] {
        model.outbox.failed.filter {
            if case .msg = $0.message { model.filter.shows(.msg) } else { model.filter.shows(.chat) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            list
            compose
        }
        .onChange(of: composeRequest) {
            Task {
                // A sheet that is still closing would take the keyboard back.
                try? await Task.sleep(for: .milliseconds(400))
                composing = true
            }
        }
    }

    private var compose: some View {
        ComposeBar(
            model: model, key: .feed, message: OutgoingMessage.parse(model.draft),
            isPrivate: ComposeRules.isPrivate(model.draft), placeholder: Text("Send a message"),
            identifier: "compose", focused: $composing
        ) {
            Task { await model.send() }
        }
    }

    private var header: some View {
        HStack(spacing: Metrics.small) {
            status
            Spacer(minLength: 0)
            ServerButton(name: model.server.name) { openMenu(.server) }
            Spacer(minLength: 0)
            CircleButton(
                icon: .filter, title: Text("Filter"),
                fill: model.filter == .all ? palette.chrome : palette.ink,
                ink: model.filter == .all ? palette.ink : palette.ground
            ) {
                openMenu(.filter)
            }
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
        .background(palette.ground.color)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    @ViewBuilder private var status: some View {
        switch model.link {
        case .online:
            Button(action: showPlayers) {
                HStack(spacing: 6) {
                    if model.online.isEmpty {
                        IconView(.people, size: 26, weight: 2).foregroundStyle(palette.muted)
                    } else {
                        HStack(spacing: -10) {
                            ForEach(model.online.prefix(3), id: \.uuid) { player in
                                AvatarView(player, me: model.server.player, size: 32)
                                    .padding(2.5)
                                    .background(palette.ground.color, in: RoundedRectangle(cornerRadius: 15))
                            }
                        }
                    }
                    Text(verbatim: "\(model.online.count)")
                        .font(.system(.body, design: .rounded, weight: .bold))
                }
                .frame(minWidth: Metrics.field, minHeight: Metrics.field)
                .contentShape(Rectangle())
            }
            .buttonStyle(.steady)
            .accessibilityLabel("Online \(model.online.count)")
        case .connecting:
            Spinner()
                .frame(width: Metrics.field, height: Metrics.field)
                .accessibilityElement()
                .accessibilityHidden(false)
                .accessibilityLabel("Connecting")
        case .offline:
            PillLabel(.offline, Text("Offline"), style: .headerOnChrome)
        case .needsPairing, .notAllowed:
            EmptyView()
        }
    }

    private var list: some View {
        let rows = rows
        let players = model.playerNames
        return ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: a lazy stack only estimates heights, so jumping to the bottom landed
                // short of it. `shown` keeps the number of rows small.
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: Metrics.edge) {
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
                        ForEach(failed) { failedRow($0) }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, Metrics.edge)
                    .padding(.top, Metrics.bubblePadding)
                    .padding(.bottom, 10)
                    // Below the padding, so that a jump ends where the list does.
                    Color.clear.frame(height: 0).id(Self.bottom)
                }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // A short list starts at the bottom, next to the field.
            .defaultScrollAnchor(.bottom, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .followsBottom($follow, jump: { scrollToBottom(proxy) }) { place in
                // Only for someone who scrolled there: the top is also in sight before the first
                // jump to the bottom.
                if place.nearTop && !follow.follows && model.loadsByItself { loadOlder(proxy) }
            }
            .onScrollPhaseChange { _, phase, _ in moving = phase != .idle }
            .onScrollTargetVisibilityChange(idType: TimelineRow.ID.self, threshold: 0.5) { ids in
                onScreen = Set(ids)
            }
            .onChange(of: model.events.last?.seq) {
                guard follow.stays else { return }
                model.showRecent()
                scrollToBottom(proxy)
            }
        }
        .overlay { empty }
    }

    @ViewBuilder private var empty: some View {
        if model.filter != .all {
            if failed.isEmpty && !model.shown.contains(where: { model.filter.shows($0.type) }) {
                VStack(spacing: Metrics.bubblePadding) {
                    IconView(model.filter.icon, size: 52, weight: 1.5)
                    Text("Nothing here")
                        .font(.system(.body, design: .rounded, weight: .semibold))
                }
                .foregroundStyle(palette.muted)
                .accessibilityElement(children: .combine)
            }
        } else if model.events.isEmpty && failed.isEmpty && model.link != .connecting {
            VStack(spacing: Metrics.edge) {
                EmptyTelevision().frame(width: 230)
                Text("No activity yet")
                    .font(.system(.title2, design: .rounded, weight: .bold))
            }
            .padding(Metrics.edge)
        }
    }

    private func failedRow(_ message: FailedMessage) -> some View {
        VStack(alignment: .trailing, spacing: Metrics.tight) {
            if case .msg(let name, let text) = message.message {
                HStack(alignment: .bottom, spacing: Metrics.small) {
                    AvatarView(model.server.player, me: model.server.player, size: 40)
                    PrivateCard(from: String(localized: "You"), to: name, text: text, time: nil)
                }
            } else {
                OwnBubble(text: message.message.text, time: nil)
            }
            FailedActions(model: model, message: message, place: .feed) { key in
                if key == .newMessage { newMessage() } else { composing = true }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        Task {
            // The new rows have to be laid out before there is somewhere to scroll to.
            try? await Task.sleep(for: .milliseconds(50))
            // The reader may have taken hold of the list meanwhile.
            if follow.stays { proxy.scrollTo(Self.bottom, anchor: .bottom) }
        }
    }

    private func earlier(_ proxy: ScrollViewProxy) -> some View {
        Button {
            loadOlder(proxy)
        } label: {
            HStack(spacing: 6) {
                if model.loadingOlder {
                    Spinner(size: 17)
                } else {
                    IconView(.send, size: 17, weight: 2.4)
                }
                Text("Load earlier")
            }
            .font(.system(.subheadline, design: .rounded, weight: .bold))
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(palette.pill.color, in: Capsule())
            .frame(minHeight: Metrics.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .frame(maxWidth: .infinity)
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
                wasAtBottom = follow.follows
            }
            try? await Task.sleep(for: .milliseconds(50))
            if wasAtBottom {
                proxy.scrollTo(Self.bottom, anchor: .bottom)
            } else if let anchor {
                proxy.scrollTo(anchor, anchor: .top)
            }
        }
    }

}

extension EventFilter {
    var title: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .chat: "Chat"
        case .privateMessage: "Private messages"
        case .presence: "Joins and leaves"
        case .death: "Deaths"
        case .progress: "Advancements and quests"
        case .server: "Server"
        }
    }

    var icon: Icon {
        switch self {
        case .all: .all
        case .chat: .chat
        case .privateMessage: .message
        case .presence: .join
        case .death: .death
        case .progress: .advancement
        case .server: .start
        }
    }
}

private struct DayRow: View {
    let date: Date

    @Environment(\.palette) private var palette

    var body: some View {
        Text(date, format: .dateTime.year().month().day().weekday())
            .font(.system(.subheadline, design: .rounded, weight: .bold))
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(palette.pill.color, in: Capsule())
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct NewRow: View {
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Metrics.bubblePadding) {
            line
            Text("New").font(.system(.subheadline, design: .rounded, weight: .bold))
            line
        }
        .foregroundStyle(palette.new)
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        DottedLine()
            // 5 from the middle of one dot to the next.
            .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [0.1, 4.9]))
            .frame(height: 3)
    }
}

private struct DottedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
