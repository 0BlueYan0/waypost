import Foundation
import WaypostKit

#if canImport(SwiftUI) && canImport(WebKit)
import SwiftUI
import WebKit

/// A page that can be put on screen.
@MainActor
protocol MapSurface: MapWeb {
    var view: UIView { get }
    var report: (MapReport) -> Void { get set }
}

/// Where the map tab gets its client and its page. Samples put their own here, since they have no
/// token in the keychain and no web map to load.
@MainActor
enum MapSource {
    static var client: (SavedServer) -> APIClient? = { server in
        KeychainTokenStore().token(for: server.id).map { token in
            APIClient(
                baseURL: server.address, token: token,
                transport: URLSessionTransport(onConnection: { _ in }))
        }
    }

    static var page: (MapAddress) -> any MapSurface = { MapPage(address: $0) }
}

/// The web page of BlueMap in a web view that keeps nothing on the device. It only does what
/// `MapModel` says and reports back.
@MainActor
final class MapPage: NSObject, MapSurface, WKNavigationDelegate, WKScriptMessageHandler {
    private static let handler = "waypost"

    /// Stays while web views come and go, so that SwiftUI has one view to hold.
    let view = UIView()
    var report: (MapReport) -> Void = { _ in }

    private let address: MapAddress
    private var web: WKWebView?

    init(address: MapAddress) {
        self.address = address
        super.init()
        // VoiceOver gets the players and the maps from the buttons around the page.
        view.accessibilityElementsHidden = true
    }

    func open(_ url: URL, cookie: String) {
        close()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(self, name: Self.handler)
        if let file = Bundle.main.url(forResource: "map", withExtension: "js"),
            let source = try? String(contentsOf: file, encoding: .utf8)
        {
            // In the page's own world: the script needs `window.bluemap`.
            configuration.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: view.bounds, configuration: configuration)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        web.allowsLinkPreview = false
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(web)
        self.web = web
        Task {
            await set(cookie, in: web)
            // Closed or replaced while the cookie was being set.
            if self.web === web { web.load(URLRequest(url: url)) }
        }
    }

    func renew(cookie: String) {
        guard let web else { return }
        Task { await set(cookie, in: web) }
    }

    private func set(_ line: String, in web: WKWebView) async {
        let store = web.configuration.websiteDataStore.httpCookieStore
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": line], for: address.base) {
            await store.setCookie(cookie)
        }
    }

    func run(_ action: MapAction) {
        let script = action.script
        web?.callAsyncJavaScript(
            script.body, arguments: script.arguments, in: nil, in: .page, completionHandler: nil)
    }

    func close() {
        guard let web else { return }
        self.web = nil
        web.navigationDelegate = nil
        web.stopLoading()
        // The content controller holds its handler, which would keep this object alive.
        web.configuration.userContentController.removeScriptMessageHandler(forName: Self.handler)
        web.removeFromSuperview()
    }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        // Anything on the page can post, so only our own page and the known words count.
        guard message.webView === web, message.frameInfo.isMainFrame,
            let url = message.frameInfo.request.url, address.allows(url),
            let said = MapReport(message: message.body)
        else { return }
        report(said)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy
    {
        // No new windows, downloads, phone calls or other sites.
        guard navigationAction.targetFrame != nil, !navigationAction.shouldPerformDownload,
            let url = navigationAction.request.url, address.allows(url)
        else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async
        -> WKNavigationResponsePolicy
    {
        guard webView === web else { return .cancel }
        if navigationResponse.isForMainFrame,
            let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode, status >= 400
        {
            report(status == 401 ? .unauthorized : .failed)
            return .cancel
        }
        return navigationResponse.canShowMIMEType ? .allow : .cancel
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        failed(webView, error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(webView, error)
    }

    private func failed(_ webView: WKWebView, _ error: any Error) {
        let error = error as NSError
        // A navigation this delegate refused itself ends in one of these two.
        let refused =
            (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
        if webView === web && !refused { report(.failed) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === web { report(.terminated) }
    }
}

/// The page inside SwiftUI.
struct MapPageView: UIViewRepresentable {
    let surface: any MapSurface

    func makeUIView(context: Context) -> UIView { surface.view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Holds the map of the server on screen across the tabs, and tells it when the app leaves the
/// front, which it has to hear also while another tab is shown.
@MainActor
enum MapHolder {
    private static let keeper = MapKeeper()
    private static var watching = false

    /// `nil` without a way to ask the server.
    static func model(for timeline: TimelineModel, store: ServerStore) -> MapModel? {
        watch()
        guard let client = MapSource.client(timeline.server) else { return nil }
        return keeper.model(for: timeline, current: { [weak store] in store?.model }) {
            let page = MapSource.page(MapAddress(client.mapAddress))
            let key = "map.last.\(timeline.server.id.uuidString.lowercased())"
            let model = MapModel(
                me: timeline.server.player, client: client,
                online: { [weak timeline] in timeline?.online ?? [] }, web: page,
                remembered: (
                    get: { UserDefaults.standard.string(forKey: key) },
                    set: { UserDefaults.standard.set($0, forKey: key) }))
            page.report = { [weak model] in model?.report($0) }
            return model
        }
    }

    private static func watch() {
        guard !watching else { return }
        watching = true
        let center = NotificationCenter.default
        center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { keeper.background() } }
        center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { keeper.foreground() } }
    }
}
#endif
