import SwiftUI
import WaypostKit

@main
struct WaypostApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = Self.makeStore()

    var body: some Scene {
        WindowGroup {
            RootView(store: store)
                .preferredColorScheme(Self.sampleScheme)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    // `.inactive` is a pulled-down notification shade, not leaving the app.
                    if phase == .active { store.setActive(true) }
                    if phase == .background { store.setActive(false) }
                }
                .onOpenURL { url in
                    // Any web page can make this link, so it only fills the form.
                    guard let link = PairLink.parse(url) else { return }
                    store.pairing = PairPrefill(address: link.base.absoluteString, code: link.code)
                }
        }
    }

    /// The screenshot tests ask for dark mode here, because the simulator setting they can
    /// reach does not take effect.
    private static var sampleScheme: ColorScheme? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-dark") { return .dark }
        #endif
        return nil
    }

    private static func makeStore() -> ServerStore {
        #if DEBUG
        if let sample = SampleData.store(arguments: ProcessInfo.processInfo.arguments) { return sample }
        #endif
        return ServerStore(
            directory: URL.applicationSupportDirectory.appending(path: "Waypost"),
            tokens: KeychainTokenStore(),
            makeTransport: { URLSessionTransport(onConnection: $0) })
    }
}

private struct RootView: View {
    @Bindable var store: ServerStore

    var body: some View {
        if let model = store.model {
            MainView(store: store, model: model)
                // A new model is another server or pairing: nothing on screen carries over.
                .id(ObjectIdentifier(model))
                .schemePalette()
                // Joining is a page of its own. Closing it clears `pairing`.
                .fullScreenCover(item: $store.pairing) { prefill in
                    NavigationStack {
                        PairView(store: store, prefill: prefill, cancellable: true)
                    }
                    // Another pairing link while this is up starts a new form.
                    .id(prefill.id)
                }
        } else {
            NavigationStack {
                PairView(store: store, prefill: store.pairing ?? PairPrefill(), cancellable: false)
                    .id(store.pairing?.id)
            }
        }
    }
}
