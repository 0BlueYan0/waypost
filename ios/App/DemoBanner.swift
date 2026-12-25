#if canImport(SwiftUI)
import SwiftUI

extension EnvironmentValues {
    /// The screens are those of the demo, which has no name of a server and no menu of servers.
    @Entry var demo = false
}

/// On top of every page of the demo: what this is, and the two ways out of it.
struct DemoBanner: View {
    let join: () -> Void
    let leave: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Metrics.small) {
            IconView(.eye, size: 24, weight: 2.2)
            Text("Demo")
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            Button(action: join) {
                Text("Join a server")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .foregroundStyle(palette.sun.color)
                    .background(palette.sunInk.color, in: Capsule())
            }
            .buttonStyle(.steady)
            Button(action: leave) {
                IconView(.close, size: 22, weight: 2.6)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.steady)
            .accessibilityLabel("Leave the demo")
        }
        .font(.system(.body, design: .rounded, weight: .bold))
        .padding(.leading, 16)
        .padding(.trailing, 2)
        .frame(minHeight: 48)
        .foregroundStyle(palette.sunInk.color)
        .background(palette.sun.color, in: Capsule())
        // Larger text than this pushes the buttons off a small screen.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .padding(.horizontal, Metrics.edge)
        .padding(.bottom, Metrics.small)
    }
}
#endif
