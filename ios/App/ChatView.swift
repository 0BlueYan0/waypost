import Foundation
import WaypostKit

/// What a failed bubble says and offers.
enum BubbleAction: Equatable {
    /// "Try again".
    case retry
    case editRejected
    case editUnknown
    /// The player is known and only has to be back.
    case retryUnknown

    init(_ failure: Failure, retries: Bool) {
        switch failure {
        case .undelivered: self = .retry
        case .rejected: self = .editRejected
        case .unknownPlayer: self = retries ? .retryUnknown : .editUnknown
        }
    }
}

enum NewChat {
    /// What failed for a typed name that is not known to be anyone. The name is the one typed into
    /// the message, so two such conversations do not show each other's.
    static func failed(_ all: [FailedMessage], to name: String) -> [FailedMessage] {
        all.filter {
            guard $0.peer == nil && $0.origin == .newMessage, case .msg(let to, _) = $0.message
            else { return false }
            return to == name
        }
    }

    /// The others in the game whose name starts with what was typed.
    static func suggestions(_ typed: String, online: [Player], me: Player) -> [Player] {
        online.filter {
            $0.uuid != me.uuid && $0.name.lowercased().hasPrefix(typed.lowercased())
        }
    }

    /// Who got a message just sent to a typed name. The screen does not match names itself: the
    /// event of the message says who it was.
    static func receiver(of text: String, after seq: Int64, in events: [ServerEvent], me: Player)
        -> Player?
    {
        let sent = TimelineModel.cleaned(text)
        return events.first {
            $0.seq > seq && $0.type == .msg && $0.source == "app" && $0.player?.uuid == me.uuid
                && $0.to?.uuid != me.uuid && $0.text.map(TimelineModel.cleaned) == sent
        }?.to
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// One private conversation.
struct ChatView: View {
    let model: TimelineModel
    /// As it was when the chat was opened.
    let peer: Player
    let back: () -> Void
    let edit: (DraftKey) -> Void

    @Environment(\.palette) private var palette
    @FocusState private var composing: Bool

    private var me: Player { model.server.player }
    private var key: DraftKey { .chat(peer.uuid) }

    /// The peer under the latest name.
    private var player: Player {
        model.contacts.first { $0.player.uuid == peer.uuid }?.player ?? peer
    }

    private var online: Bool {
        model.link == .online && model.online.contains { $0.uuid == peer.uuid }
    }

    var body: some View {
        let player = player
        let thread = model.thread(with: peer.uuid)
        let draft = model.outbox.draft(for: key)
        VStack(spacing: 0) {
            header(player)
            ConversationScroll {
                VStack(spacing: Metrics.edge) {
                    ForEach(thread) { item in
                        switch item {
                        case .event(let event): bubble(event, player: player)
                        case .failed(let message): failed(message)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(Metrics.edge)
            }
            .overlay {
                if thread.isEmpty {
                    VStack(spacing: Metrics.edge) {
                        AvatarView(player, me: me, size: 96)
                        Text(verbatim: player.name)
                            .font(.system(.title2, design: .rounded, weight: .bold))
                    }
                }
            }
            ComposeBar(
                model: model, key: key,
                // As typed: a slash here is part of the message, not a command.
                message: draft.isEmpty ? nil : .msg(to: player.name, text: draft),
                isPrivate: true, placeholder: Text("Message \(player.name)"),
                identifier: "chat-compose", focused: $composing
            ) {
                let message = OutgoingMessage.msg(to: player.name, text: draft)
                Task { await model.send(message, from: key) }
            }
        }
        .background(palette.ground.color.ignoresSafeArea())
        .swipesBack(back)
    }

    private func header(_ player: Player) -> some View {
        HStack(spacing: Metrics.small) {
            BackButton(action: back)
            AvatarView(player, me: me, size: 44, online: online)
            Text(verbatim: player.name)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Metrics.small)
                .accessibilityAddTraits(.isHeader)
            IconView(.message, size: 24, weight: 2.2)
                .foregroundStyle(palette.accentText)
                .accessibilityElement()
                .accessibilityHidden(false)
                .accessibilityLabel("Only you two can see this")
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.line.color).frame(height: 1)
        }
    }

    @ViewBuilder private func bubble(_ event: ServerEvent, player: Player) -> some View {
        if event.player?.uuid == me.uuid {
            OwnBubble(text: event.text ?? "", time: event.time, inChat: true)
                .accessibilityElement(children: .combine)
        } else {
            HStack(alignment: .bottom, spacing: Metrics.small) {
                AvatarView(player, me: me, size: 40)
                VStack(alignment: .leading, spacing: Metrics.tight) {
                    TimeLabel(event.time).padding(.leading, Metrics.small)
                    Text(verbatim: event.text ?? "")
                        .padding(.horizontal, Metrics.edge)
                        .padding(.vertical, Metrics.bubblePadding)
                        .background(
                            palette.avatar(for: player, me: me).bubble.color,
                            in: Bubble.shape(mine: false))
                }
                Spacer(minLength: 40)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func failed(_ message: FailedMessage) -> some View {
        VStack(alignment: .trailing, spacing: Metrics.tight) {
            OwnBubble(text: message.message.text, time: nil, inChat: true)
            FailedActions(model: model, message: message, place: key) { key in
                composing = true
                edit(key)
            }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// Writing to someone by name, and then the conversation with that name until its player is known.
struct NewMessageView: View {
    @Bindable var model: TimelineModel
    let back: () -> Void
    let open: (Player) -> Void

    @Environment(\.palette) private var palette
    @FocusState private var naming: Bool
    @FocusState private var composing: Bool
    /// The one picked from the list, whose UUID is known.
    @State private var chosen: Player?
    /// The typed name a message went to, while nothing says which player that is.
    @State private var sentTo: String?
    /// A message sent to a typed name, until its event says who that was.
    @State private var awaiting: (text: String, after: Int64)?

    private var me: Player { model.server.player }
    private var recipient: String { model.outbox.newRecipient }

    var body: some View {
        let draft = model.outbox.draft(for: .newMessage)
        let name = sentTo ?? recipient
        VStack(spacing: 0) {
            if let sentTo {
                conversation(with: sentTo)
            } else {
                header
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(NewChat.suggestions(recipient, online: model.online, me: me), id: \.uuid) {
                            suggestion($0)
                        }
                    }
                    .padding(.horizontal, Metrics.edge)
                    .padding(.vertical, Metrics.small)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            ComposeBar(
                model: model, key: .newMessage,
                message: draft.isEmpty ? nil : .msg(to: name, text: draft),
                isPrivate: true,
                placeholder: name.isEmpty ? Text("Send a message") : Text("Message \(name)"),
                identifier: "new-compose", focused: $composing
            ) {
                send(to: name)
            }
        }
        .background(palette.ground.color.ignoresSafeArea())
        .swipesBack(back)
        .onAppear { if recipient.isEmpty { naming = true } }
        .onChange(of: model.events.last?.seq) { arrive() }
        .onChange(of: model.outbox.newRecipient) { _, typed in
            if !typed.isEmpty { awaiting = nil }
        }
    }

    /// There may be no such player, so only the name is there to draw.
    @ViewBuilder private func conversation(with name: String) -> some View {
        HStack(spacing: Metrics.small) {
            BackButton(action: back)
            AvatarView(.standIn(named: name), me: me, size: 44)
            Text(verbatim: name)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Metrics.small)
                .accessibilityAddTraits(.isHeader)
            IconView(.message, size: 24, weight: 2.2)
                .foregroundStyle(palette.accentText)
                .accessibilityElement()
                .accessibilityHidden(false)
                .accessibilityLabel("Only you two can see this")
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.line.color).frame(height: 1)
        }
        ConversationScroll {
            VStack(spacing: Metrics.edge) {
                ForEach(NewChat.failed(model.outbox.failed, to: name)) { failed($0) }
            }
            .frame(maxWidth: .infinity)
            .padding(Metrics.edge)
        }
    }

    private var header: some View {
        HStack(spacing: Metrics.small) {
            BackButton(action: back)
            HStack(spacing: Metrics.small) {
                IconView(.people, size: 22, weight: 2.1)
                TextField(
                    "Player name",
                    // Names have no spaces.
                    text: Binding(
                        get: { model.outbox.newRecipient },
                        set: {
                        let name = $0.filter { !$0.isWhitespace }
                        // Typing drops the pick. The field also writes back what it already shows.
                        if name != model.outbox.newRecipient { chosen = nil }
                        model.outbox.newRecipient = name
                    }),
                    prompt: Text("Player name").foregroundStyle(palette.ink.color.opacity(0.75))
                )
                .focused($naming)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .onSubmit { if !recipient.isEmpty { composing = true } }
            }
            .padding(.horizontal, Metrics.edge)
            .frame(minHeight: Metrics.field)
            .background(palette.chrome.color, in: Capsule())
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func suggestion(_ player: Player) -> some View {
        Button {
            chosen = player
            model.outbox.newRecipient = player.name
            composing = true
        } label: {
            HStack(spacing: Metrics.edge) {
                AvatarView(player, me: me, size: 48, online: model.link == .online)
                Text(verbatim: player.name)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Metrics.bubblePadding)
            .frame(minHeight: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .accessibilityLabel("Message \(player.name)")
    }

    private func failed(_ message: FailedMessage) -> some View {
        VStack(alignment: .trailing, spacing: Metrics.tight) {
            OwnBubble(text: message.message.text, time: nil, inChat: true)
            // Correcting goes back to the fields, which the model has filled again.
            FailedActions(model: model, message: message, place: .newMessage) { _ in
                chosen = nil
                sentTo = nil
                naming = true
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func send(to name: String) {
        let text = model.outbox.draft(for: .newMessage)
        let after = model.events.last?.seq ?? 0
        let before = Set(model.outbox.failed.map(\.id))
        let message = OutgoingMessage.msg(to: name, text: text)
        // The keyboard's send key gets here even while the button is off.
        guard model.canSend(message) else { return }
        // Someone else can be tapped while this is on its way. It went to the one picked now.
        let picked = chosen
        Task {
            await model.send(message, from: .newMessage)
            let failed = model.outbox.failed.first { !before.contains($0.id) }
            if let failed {
                // The bubble is in the conversation of a known player.
                if let known = model.contacts.first(where: { $0.player.uuid == failed.peer }) {
                    return open(known.player)
                }
            } else {
                // Still there: nothing was sent.
                guard model.outbox.draft(for: .newMessage).isEmpty else { return }
                if let picked { return open(picked) }
            }
            // Also after a failure: trying again sends the same text.
            awaiting = (text, after)
            sentTo = name
            arrive()
        }
    }

    private func arrive() {
        guard let awaiting,
            let player = NewChat.receiver(of: awaiting.text, after: awaiting.after, in: model.events, me: me)
        else { return }
        self.awaiting = nil
        open(player)
    }
}

extension OutgoingMessage {
    /// What a bubble of it shows.
    var text: String {
        switch self {
        case .chat(let text), .msg(_, let text): text
        case .unsupportedCommand: ""
        }
    }
}

/// The list of a conversation. It starts at its end and stays there while the reader does.
private struct ConversationScroll<Content: View>: View {
    @ViewBuilder let content: Content

    @State private var follow = BottomFollow()

    private static var end: String { "end" }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    content
                    Color.clear.frame(height: 0).id(Self.end)
                }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // A short conversation starts at the bottom, next to the field.
            .defaultScrollAnchor(.bottom, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .followsBottom($follow, jump: { jump(proxy) })
        }
    }

    private func jump(_ proxy: ScrollViewProxy) {
        Task {
            // The new rows have to be laid out before there is somewhere to scroll to.
            try? await Task.sleep(for: .milliseconds(50))
            if follow.stays { proxy.scrollTo(Self.end, anchor: .bottom) }
        }
    }
}

private struct BackButton: View {
    let action: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            IconView(.back, size: 28, weight: 2.6)
                .foregroundStyle(palette.accentText)
                .frame(width: Metrics.minTap, height: Metrics.field)
                .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .padding(.leading, -10)
        .accessibilityLabel("Back")
    }
}

extension View {
    /// A drag from the left edge goes back, like on a screen pushed by the system.
    fileprivate func swipesBack(_ back: @escaping () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 20, coordinateSpace: .global).onEnded { drag in
                if drag.startLocation.x < 32 && drag.translation.width > 80 { back() }
            }
        )
        .accessibilityAction(.escape, back)
    }
}
#endif
