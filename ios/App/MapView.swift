import Foundation
import WaypostKit

#if canImport(SwiftUI)
import SwiftUI

/// The map tab. Until the map itself is here it shows the same as before.
struct MapScreen: View {
    let store: ServerStore
    let model: TimelineModel
    let openMenu: () -> Void

    var body: some View {
        LaterScreen(model: model, quests: false, openMenu: openMenu)
    }
}
#endif
