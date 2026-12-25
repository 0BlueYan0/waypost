import SwiftUI
import WaypostKit

@main
struct WaypostApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = Self.makeStore()
    @State private var heads = Self.makeHeads()

    var body: some Scene {
        WindowGroup {
            RootView(store: store)
                // Around everything, so that sheets get it too.
                .environment(heads)
                .preferredColorScheme(Self.sampleScheme)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    // Set here, where both exist, and before anything connects.
                    store.onReconnect = { [heads] in heads.reconnected() }
                    // `.inactive` is a pulled-down notification shade, not leaving the app.
                    if phase == .active {
                        store.setActive(true)
                        heads.setActive(true)
                    }
                    if phase == .background {
                        store.setActive(false)
                        heads.setActive(false)
                    }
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

    private static func makeHeads() -> Heads {
        #if DEBUG
        if let sample = SampleData.heads(arguments: ProcessInfo.processInfo.arguments) { return sample }
        #endif
        let download = HeadDownload()
        return Heads(
            folder: URL.cachesDirectory.appending(path: "heads"),
            fetch: { try await download.head($0) })
    }
}

private struct RootView: View {
    @Bindable var store: ServerStore

    var body: some View {
        if let model = store.model {
            MainView(store: store, model: model)
                .environment(\.skins, model.skins)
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
