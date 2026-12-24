import SwiftUI
import WaypostKit

/// Who is in the game, on a sheet from the bottom.
struct PlayersSheet: View {
    let players: [Player]
    let me: Player
    let pick: (Player) -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(players.count) players online")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .padding(.bottom, Metrics.small)
                    .accessibilityAddTraits(.isHeader)
                if players.isEmpty {
                    IconView(.people, size: 64, weight: 1.5)
                        .foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                }
                ForEach(players, id: \.uuid) { player in
                    Rectangle().fill(palette.line.color).frame(height: 1)
                    if player.uuid == me.uuid {
                        row(player, canMessage: false)
                            .accessibilityElement(children: .combine)
                            .accessibilityValue(Text("You"))
                    } else {
                        Button {
                            pick(player)
                        } label: {
                            row(player, canMessage: true)
                        }
                        .buttonStyle(.steady)
                        .accessibilityHint("Message \(player.name)")
                    }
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
    }

    private func row(_ player: Player, canMessage: Bool) -> some View {
        HStack(spacing: Metrics.edge) {
            AvatarView(player, me: me, size: 48)
            Text(verbatim: player.name)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .frame(maxWidth: .infinity, alignment: .leading)
            if canMessage {
                IconView(.chat, size: 24, weight: 2).foregroundStyle(palette.accentText)
            }
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
    }
}
