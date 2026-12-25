import Foundation
import WaypostKit

#if canImport(SwiftUI)
import SwiftUI

/// The notifications of one server.
struct NoticeScreen: View {
    let store: ServerStore
    let model: TimelineModel
    let openMenu: () -> Void
    let back: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Metrics.small) {
                Button(action: back) {
                    IconView(.back, size: 28, weight: 2.6)
                        .frame(width: Metrics.minTap, height: Metrics.field)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.steady)
                .foregroundStyle(palette.accentText)
                .accessibilityLabel("Back")
                // The arrow itself lines up with the content, not its touch area.
                .padding(.leading, -10)
                Text("Notifications")
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                // Out of reach there is no other server to set up from here.
                if model.link != .offline {
                    ServerButton(name: model.server.name, action: openMenu)
                }
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.bottom, Metrics.small)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.ground.color.ignoresSafeArea())
    }
}
#endif
