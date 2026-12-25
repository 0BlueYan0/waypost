import Foundation
import WaypostKit

#if canImport(SwiftUI)
import SwiftUI

/// Whose arrival is worth a notification, on a sheet from the bottom. Saved as it closes.
struct FollowPicker: View {
    private let list: FollowList
    private let chosen: [Player]
    private let me: Player
    private let save: ([Player]) -> Void

    @State private var selection: [Player]

    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    init(
        online: [Player], events: [ServerEvent], chosen: [Player], me: Player,
        save: @escaping ([Player]) -> Void
    ) {
        list = FollowList(online: online, events: events, chosen: chosen, me: me)
        self.chosen = chosen
        self.me = me
        self.save = save
        _selection = State(initialValue: chosen)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text("Followed players")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    Button {
                        dismiss()
                    } label: {
                        Text("Done")
                            .font(.system(.body, design: .rounded, weight: .bold))
                            .foregroundStyle(palette.accentText)
                            .frame(minWidth: Metrics.minTap, minHeight: Metrics.minTap)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.steady)
                }
                if !list.online.isEmpty {
                    heading(Text("Online")) {
                        Circle().fill(palette.live.color).frame(width: 12, height: 12)
                    }
                    ForEach(list.online, id: \.uuid) { row($0) }
                }
                if !list.recent.isEmpty {
                    heading(Text("Seen recently")) { IconView(.activity, size: 16, weight: 2.4) }
                    ForEach(list.recent, id: \.uuid) { row($0) }
                }
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.top, Metrics.section)
        }
        .foregroundStyle(palette.ink)
        .fontDesign(.rounded)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(palette.pop.color)
        .presentationCornerRadius(Metrics.sheet)
        .onDisappear {
            if selection != chosen { save(selection) }
        }
    }

    private func heading(_ title: Text, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: Metrics.small) {
            mark()
            title.font(.system(.subheadline, design: .rounded, weight: .bold))
        }
        .foregroundStyle(palette.muted)
        .padding(.top, 12)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ player: Player) -> some View {
        let selected = selection.contains { $0.uuid == player.uuid }
        let full = !selected && selection.count >= NoticeModel.followLimit
        return Button {
            if selected {
                selection.removeAll { $0.uuid == player.uuid }
            } else {
                selection.append(player)
            }
        } label: {
            HStack(spacing: Metrics.edge) {
                AvatarView(player, me: me, size: 48)
                Text(verbatim: player.name)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Circle()
                    .fill(selected ? palette.accent.color : .clear)
                    .frame(width: 30, height: 30)
                    .overlay {
                        Circle().strokeBorder(
                            (selected ? palette.accent : palette.muted).color, lineWidth: 2.5)
                    }
                    .overlay {
                        if selected {
                            IconView(.check, size: 20, weight: 3).foregroundStyle(palette.accentInk)
                        }
                    }
            }
            .frame(minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.steady)
        .disabled(full)
        .opacity(full ? 0.55 : 1)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
