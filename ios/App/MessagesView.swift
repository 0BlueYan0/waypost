import SwiftUI
import WaypostKit

/// Those in the game and those with a private conversation.
struct MessagesView: View {
    let model: TimelineModel
    let openMenu: () -> Void
    let openChat: (Player) -> Void
    let newMessage: () -> Void

    @Environment(\.palette) private var palette

    private var me: Player { model.server.player }

    var body: some View {
        let contacts = model.contacts
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: Metrics.tight) {
                    ForEach(contacts) { row($0) }
                }
                .padding(.horizontal, Metrics.edge)
                .padding(.top, Metrics.tight)
                .padding(.bottom, Metrics.edge)
            }
            .overlay {
                if contacts.isEmpty {
                    VStack(spacing: Metrics.bubblePadding) {
                        IconView(.message, size: 52, weight: 1.5)
                        Text("No messages yet")
                            .font(.system(.body, design: .rounded, weight: .semibold))
                    }
                    .foregroundStyle(palette.muted)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: Metrics.bubblePadding) {
            Text("Messages")
                .font(.system(.title, design: .rounded, weight: .bold))
                .fixedSize()
                .frame(minHeight: Metrics.field)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if model.link == .offline {
                PillLabel(.offline, Text("Offline"), style: .headerOnChrome)
            } else {
                ServerButton(name: model.server.name, action: openMenu)
                CircleButton(
                    icon: .pen, title: Text("New message"), iconSize: 22, weight: 2.2,
                    action: newMessage)
            }
        }
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func row(_ contact: Contact) -> some View {
        let count = Unread.shown(contact.unread, link: model.link)
        let unread = count > 0
        let tint = palette.avatar(for: contact.player, me: me).bubble
        return Button {
            openChat(contact.player)
        } label: {
            HStack(spacing: Metrics.edge) {
                AvatarView(
                    contact.player, me: me, size: 60,
                    // What was last heard says nothing once the server is out of reach.
                    online: contact.online && model.link == .online,
                    ring: unread ? tint : palette.ground)
                VStack(alignment: .leading, spacing: Metrics.tight) {
                    HStack(alignment: .firstTextBaseline, spacing: Metrics.small) {
                        Text(verbatim: contact.player.name)
                            .font(.system(.title3, design: .rounded, weight: .bold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if case .event(let event)? = contact.last {
                            TimeLabel(event.time)
                        }
                    }
                    if let last = contact.last {
                        preview(last, unread: count)
                    }
                }
            }
            .padding(Metrics.bubblePadding)
            .frame(maxWidth: .infinity, minHeight: 88)
            .background(
                unread ? tint.color : .clear, in: RoundedRectangle(cornerRadius: Metrics.bubble))
            .contentShape(RoundedRectangle(cornerRadius: Metrics.bubble))
        }
        .buttonStyle(.steady)
    }

    private func preview(_ last: ThreadItem, unread: Int) -> some View {
        HStack(spacing: Metrics.small) {
            let text =
                switch last {
                case .event(let event): event.text ?? ""
                case .failed(let message): message.message.text
                }
            if case .failed = last {
                IconView(.alert, size: 20, weight: 2.4)
                    .foregroundStyle(palette.danger)
                    .accessibilityElement()
                    .accessibilityHidden(false)
                    .accessibilityLabel("Not sent")
            }
            Text(verbatim: text)
                .font(.system(.body, design: .rounded, weight: unread > 0 ? .bold : .regular))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Badge(unread)
                .accessibilityLabel("\(unread) unread")
        }
    }
}
