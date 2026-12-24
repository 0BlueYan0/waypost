import SwiftUI
import WaypostKit

struct PlayersSheet: View {
    let players: [Player]
    let me: Player
    let pick: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(players, id: \.uuid) { player in
                if player.uuid == me.uuid {
                    Label {
                        Text(verbatim: player.name)
                    } icon: {
                        Image(systemName: "person.fill").accessibilityLabel("You")
                    }
                } else {
                    Button {
                        pick(player.name)
                    } label: {
                        Label {
                            Text(verbatim: player.name)
                        } icon: {
                            Image(systemName: "envelope").accessibilityHidden(true)
                        }
                    }
                    .accessibilityHint("Message \(player.name)")
                }
            }
            .navigationTitle("Players online")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
