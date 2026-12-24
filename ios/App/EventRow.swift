import SwiftUI
import WaypostKit

struct EventRow: View {
    let event: ServerEvent
    let me: Player
    /// Every player name in sight, which death messages must not translate.
    let players: Set<String>
    let pick: (String) -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if let name = TimelineLogic.recipient(of: event, me: me) {
            Button {
                pick(name)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityHint("Message \(name)")
            .accessibilityIdentifier("row-\(event.seq)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("row-\(event.seq)")
        }
    }

    private var content: some View {
        // Large text needs the whole width, so the time moves above it.
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Date(timeIntervalSince1970: Double(event.time) / 1000), format: .dateTime.hour().minute())
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                Image(systemName: icon)
                    .font(.footnote)
                    .foregroundStyle(event.type == .msg ? AnyShapeStyle(.purple) : AnyShapeStyle(.secondary))
                    .frame(minWidth: 18)
                    .accessibilityLabel(kind)
            }
            text.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(
            event.type == .msg ? Color.purple.opacity(0.15) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var text: some View {
        let name = event.player?.name ?? ""
        let body = event.text ?? ""
        switch event.type {
        case .chat:
            Text(bold(name, then: body))
        case .msg:
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(display(event.player)) → \(display(event.to))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.purple)
                Text(verbatim: body)
            }
        case .join:
            Text("\(name) joined")
        case .leave:
            Text("\(name) left")
        case .death:
            Text(
                verbatim: chinese
                    ? GameText.death(key: event.key, args: event.args, text: body, players: players)
                    : body)
        case .advancement:
            Text(bold(name, then: chinese ? GameText.advancement(key: event.key, text: body) : body))
        case .quest:
            Text("\(name) completed \(body)")
        case .serverStart:
            Text("Server started")
        case .serverStop:
            Text("Server stopped")
        }
    }

    private var chinese: Bool {
        Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
    }

    private func display(_ player: Player?) -> String {
        player?.uuid == me.uuid ? String(localized: "You") : player?.name ?? ""
    }

    private func bold(_ name: String, then rest: String) -> AttributedString {
        var result = AttributedString(name)
        result.inlinePresentationIntent = .stronglyEmphasized
        result.append(AttributedString("  " + rest))
        return result
    }

    private var icon: String {
        switch event.type {
        case .chat: "bubble.left"
        case .msg: "envelope.fill"
        case .join: "arrow.right.circle"
        case .leave: "arrow.left.circle"
        case .death: "heart.slash"
        case .advancement: "trophy"
        case .quest: "checkmark.seal"
        case .serverStart, .serverStop: "server.rack"
        }
    }

    private var kind: LocalizedStringKey {
        switch event.type {
        case .chat: "Chat"
        case .msg: "Private message"
        case .join: "Join"
        case .leave: "Leave"
        case .death: "Death"
        case .advancement: "Advancement"
        case .quest: "Quest"
        case .serverStart, .serverStop: "Server"
        }
    }
}
