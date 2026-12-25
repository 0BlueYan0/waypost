import SwiftUI
import WaypostKit

/// The words of an event that come from the game.
enum EventWords {
    private static var chinese: Bool {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
    }

    /// Death messages and advancement names are translated, everything else is as sent.
    static func body(of event: ServerEvent, players: Set<String>) -> String {
        let body = event.text ?? ""
        guard chinese else { return body }
        switch event.type {
        case .death:
            return GameText.death(key: event.key, args: event.args, text: body, players: players)
        case .advancement:
            return GameText.advancement(key: event.key, text: body)
        default:
            return body
        }
    }
}

extension EventType {
    var icon: Icon {
        switch self {
        case .chat: .chat
        case .msg: .message
        case .join: .join
        case .leave: .leave
        case .death: .death
        case .advancement: .advancement
        case .quest: .quest
        case .serverStart: .start
        case .serverStop: .stop
        }
    }
}

struct EventRow: View {
    let event: ServerEvent
    let me: Player
    /// Every player name in sight, which death messages must not translate.
    let players: Set<String>
    let pick: (Player) -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        if let partner = Partner.of(event, me: me) {
            let button = Button {
                pick(partner)
            } label: {
                // 4 more above and below: a capsule looks 36 high and a finger needs 44.
                content.padding(.vertical, 4).contentShape(Rectangle()).padding(.vertical, -4)
            }
            .buttonStyle(.steady)
            .accessibilityHint("Message \(partner.name)")
            .accessibilityIdentifier("row-\(event.seq)")
            if event.type == .msg {
                button.accessibilityLabel(Text(verbatim: spokenPrivate))
            } else {
                button
            }
        } else if event.type == .msg {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: spokenPrivate))
                .accessibilityIdentifier("row-\(event.seq)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("row-\(event.seq)")
        }
    }

    /// "Private message, who to whom", then what it says.
    private var spokenPrivate: String {
        let from = display(event.player)
        let to = display(event.to)
        return [
            String(localized: "Private message, \(from) to \(to)"), event.text ?? "", ClockTime.text(event.time),
        ]
        .joined(separator: ", ")
    }

    private var mine: Bool { event.player?.uuid == me.uuid }

    private func display(_ player: Player?) -> String {
        player?.uuid == me.uuid ? String(localized: "You") : player?.name ?? ""
    }

    @ViewBuilder private var content: some View {
        switch event.type {
        case .chat:
            if mine {
                OwnBubble(text: event.text ?? "", time: event.time)
            } else {
                spoken {
                    Text(verbatim: event.text ?? "")
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(bubbleColor, in: Bubble.shape(mine: false))
                }
            }
        case .msg:
            privateMessage
        case .advancement, .quest:
            feat
        case .join:
            pill(String(localized: "\(display(event.player)) joined"), bold: display(event.player))
        case .leave:
            pill(String(localized: "\(display(event.player)) left"), bold: display(event.player))
        case .death:
            pill(EventWords.body(of: event, players: players), bold: event.player?.name ?? "")
        case .serverStart:
            let words = String(localized: "Server started")
            pill(words, bold: words)
        case .serverStop:
            let words = String(localized: "Server stopped")
            pill(words, bold: words)
        }
    }

    private var bubbleColor: Color {
        event.player.map { palette.avatar(for: $0, me: me).bubble.color } ?? palette.pill.color
    }

    /// An avatar with the name and time above whatever was said or done.
    private func spoken(verb: LocalizedStringKey? = nil, @ViewBuilder _ what: () -> some View)
        -> some View
    {
        HStack(alignment: .bottom, spacing: Metrics.small) {
            if let player = event.player {
                AvatarView(player, me: me, size: 40)
            }
            VStack(alignment: .leading, spacing: 5) {
                WrapLayout(placement: .lastTrailing, onBaseline: true) {
                    Text(verbatim: display(event.player)).fontWeight(.bold)
                    if let verb { Text(verb) }
                    TimeLabel(event.time)
                }
                .font(.system(.subheadline, design: .rounded))
                .padding(.leading, Metrics.tight)
                what()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var feat: some View {
        let colors = palette.eventColors(event.type)
        return spoken(verb: event.type == .quest ? "Completed the quest" : "Reached the goal") {
            HStack(spacing: 14) {
                IconView(event.type.icon, size: 29, weight: 2.1)
                    .foregroundStyle(colors.ink)
                    .frame(width: 56, height: 56)
                    .background(colors.fill.color, in: Circle())
                    .overlay { Circle().strokeBorder(.white.opacity(0.45), lineWidth: 4) }
                Text(verbatim: EventWords.body(of: event, players: players))
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 18))
            .frame(minHeight: 76)
            .background(bubbleColor, in: Bubble.shape(mine: false, radius: 26))
        }
    }

    private var privateMessage: some View {
        HStack(alignment: .bottom, spacing: Metrics.small) {
            if let player = event.player {
                AvatarView(player, me: me, size: 40)
            }
            PrivateCard(from: display(event.player), to: display(event.to), text: event.text ?? "", time: event.time)
        }
    }

    /// A small capsule in the middle for what happens without anyone saying it.
    private func pill(_ words: String, bold: String) -> some View {
        let colors = palette.eventColors(event.type)
        var text = AttributedString(words)
        if let range = text.range(of: bold) {
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return WrapLayout(placement: .centered) {
            // One item: long words wrap beside the badge instead of dropping below it.
            HStack(spacing: 6) {
                IconView(event.type.icon, size: 17, weight: 2.4)
                    .foregroundStyle(colors.ink)
                    .padding(Metrics.tight)
                    .background(colors.fill.color, in: Circle())
                Text(text).font(.system(.subheadline, design: .rounded))
            }
            TimeLabel(event.time)
        }
        .padding(EdgeInsets(top: 5, leading: 7, bottom: 5, trailing: 14))
        .frame(minHeight: 36)
        .background(palette.pill.color, in: RoundedRectangle(cornerRadius: 20))
        .frame(maxWidth: .infinity)
    }
}

/// Always 21:22, as in the design, whatever clock the phone is set to.
enum ClockTime {
    static func text(_ milliseconds: Int64, timeZone: TimeZone = .current) -> String {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000).formatted(
            Date.VerbatimFormatStyle(
                format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                timeZone: timeZone, calendar: Calendar(identifier: .gregorian)))
    }
}

/// The time of an event, in the small gray digits of the design.
struct TimeLabel: View {
    let time: Int64

    @Environment(\.palette) private var palette

    init(_ time: Int64) { self.time = time }

    var body: some View {
        Text(verbatim: ClockTime.text(time))
            .font(.system(.footnote, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(palette.muted)
    }
}

/// What this player said, on the right.
struct OwnBubble: View {
    let text: String
    /// `nil` for a message that did not get through.
    let time: Int64?
    /// A conversation is set a little differently from the feed.
    var inChat = false

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .trailing, spacing: inChat ? Metrics.tight : 5) {
            if let time {
                TimeLabel(time).padding(.trailing, inChat ? Metrics.small : 6)
            }
            Text(verbatim: text)
                .padding(.horizontal, inChat ? Metrics.edge : 18)
                .padding(.vertical, inChat ? Metrics.bubblePadding : 11)
                .foregroundStyle(palette.accentInk)
                .background(palette.accent.color, in: Bubble.shape(mine: true))
        }
        .padding(.leading, 72)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// The dashed card of a private message on the feed.
struct PrivateCard: View {
    let from: String
    let to: String
    let text: String
    let time: Int64?

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Without a time nothing goes to the right.
            WrapLayout(placement: time == nil ? .leading : .lastTrailing, spacing: 7, lineSpacing: 7) {
                IconView(.message, size: 20, weight: 2.3)
                Text(verbatim: from)
                IconView(.arrow, size: 15, weight: 2.6)
                Text(verbatim: to)
                if let time { TimeLabel(time) }
            }
            .font(.system(.subheadline, design: .rounded, weight: .bold))
            .foregroundStyle(palette.accentText)
            HStack(alignment: .bottom, spacing: Metrics.small) {
                Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading)
                IconView(.reply, size: 21, weight: 2.2).foregroundStyle(palette.accentText)
            }
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 12, trailing: 14))
        .background(palette.surface.color, in: Bubble.shape(mine: false, radius: 26))
        .dashedOutline(palette.accentText, in: Bubble.shape(mine: false, radius: 26))
    }
}

/// Below a bubble that did not get through: why, and what can be done.
struct FailedActions: View {
    let model: TimelineModel
    let message: FailedMessage
    /// Where the bubble is shown.
    let place: DraftKey
    /// Called with where the text was put back.
    let edit: (DraftKey) -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        switch BubbleAction(message.failure, retries: model.retries(message, in: place)) {
        case .retry:
            retry
        case .editRejected:
            row {
                reason(Text("Not sent"))
                correct
            }
        case .editUnknown:
            row {
                reason(Text("Player not found"))
                correct
            }
        case .retryUnknown:
            row {
                reason(Text("Player not found"))
                retry
            }
        }
    }

    /// Side by side, or one above the other when the text is large.
    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        let items = content()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Metrics.edge) { items }
            VStack(alignment: .trailing, spacing: 0) { items }
        }
    }

    private func reason(_ text: Text) -> some View {
        HStack(spacing: Metrics.small) {
            IconView(.alert, size: 22, weight: 2.3)
            text
        }
        .font(.system(.subheadline, design: .rounded, weight: .bold))
        .foregroundStyle(palette.danger)
        .frame(minHeight: Metrics.minTap)
        .accessibilityElement(children: .combine)
    }

    private var retry: some View {
        Countdown(outbox: model.outbox) { secondsLeft in
            Button {
                Task { await model.retry(message.id) }
            } label: {
                HStack(spacing: Metrics.small) {
                    IconView(.alert, size: 22, weight: 2.3)
                    secondsLeft > 0 ? Text("Try again in \(secondsLeft) s") : Text("Try again")
                }
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .foregroundStyle(palette.danger)
                .frame(minHeight: Metrics.minTap)
                .contentShape(Rectangle())
            }
            .buttonStyle(.steady)
            .disabled(!model.canSend(message.message))
        }
    }

    private var correct: some View {
        Button {
            if let key = model.edit(message.id, in: place) { edit(key) }
        } label: {
            Text("Edit")
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .foregroundStyle(palette.accentText)
                .frame(minWidth: Metrics.minTap, minHeight: Metrics.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .disabled(model.sending)
    }
}
