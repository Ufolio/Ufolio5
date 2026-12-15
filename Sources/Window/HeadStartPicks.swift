import AppKit
import Combine
import Network
import SwiftUI
import WebKit

// MARK: Head Start's picks

/// The sites Head Start loads ahead on the start page, best first: your Favourites, ranked by how
/// much you visit them (recent visits count most), then other sites you visit a lot.
enum HeadStartPicks {
    struct Pick: Equatable {
        let url: URL
        /// What the notice calls it: the favourite's own name, else the site ("bbc.co.uk").
        let title: String
        /// You visit it a lot (rather than it simply being first in Favourites).
        let frequent: Bool
    }

    /// The sites CacheWarmer fetches when Ufolio opens (see HeadStartPlan).
    @MainActor static func warmList(space: ProfileSpace) -> [URL] {
        let frequent = space.history.entries.values
            .filter { $0.url.scheme?.lowercased() == "https" }
            .map { [now = Date()] in ($0.url, $0.score(at: now)) }
        return HeadStartPlan.warmList(favourites: space.bookmarks.favourites.map(\.url), frequent: frequent)
    }

    /// You visit `url`'s site often, by History.
    @MainActor static func visitedOften(_ url: URL, space: ProfileSpace) -> Bool {
        let host = TileIcons.host(url)
        let now = Date()
        return HeadStartPlan.visitedOften(scores: space.history.entries.values
            .filter { TileIcons.host($0.url) == host }.map { $0.score(at: now) })
    }

    @MainActor static func likely(limit: Int = 6, space given: ProfileSpace? = nil) -> [Pick] {
        let space = given ?? .personal
        var visits: [String: Double] = [:]
        let now = Date()
        for entry in space.history.entries.values where ["http", "https"].contains(entry.url.scheme ?? "") {
            visits[TileIcons.host(entry.url), default: 0] += entry.score(at: now)
        }
        let marks = space.bookmarks.favourites
        var scored: [(Pick, Double)] = []
        var seen = Set<String>()
        for (i, mark) in marks.prefix(12).enumerated() {
            let host = TileIcons.host(mark.url)
            guard seen.insert(host).inserted else { continue }
            let used = visits[host] ?? 0
            // A favourite you never open still ranks by its place in the bar, behind ones you do.
            scored.append((Pick(url: mark.url, title: mark.title, frequent: used >= 3), used + 1.5 / Double(i + 1)))
        }
        // The 20 best pages, scored once each (as many pages of one site may be among them).
        let frequent = space.history.entries.values
            .filter { ["http", "https"].contains($0.url.scheme ?? "") }
            .map { (entry: $0, score: $0.score(at: now)) }
            .sorted { $0.score > $1.score }
            .prefix(20).map(\.entry)
        for entry in frequent {
            let host = TileIcons.host(entry.url)
            guard seen.insert(host).inserted, let used = visits[host], used >= 3 else { continue }
            scored.append((Pick(url: entry.url, title: host, frequent: true), used * 0.8))
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Runs `work` on the main thread if the connection is fast and unmetered, and the Mac isn't
    /// in Low Power Mode: Head Start never spends your data or battery.
    static func onFastConnection(_ work: @escaping @MainActor () -> Void) {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            monitor.cancel()
            guard path.status == .satisfied, !path.isExpensive, !path.isConstrained else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated(work) }
        }
        monitor.start(queue: .global(qos: .utility))
    }
}

/// Loads pages out of sight, one at a time, only so their files land in the cache: each is let go
/// as soon as it has loaded (or after 8 seconds), so at most one extra page is ever in memory.
/// Muted, with no pop-ups, downloads or dialogs, and your blocking rules applied. Steps aside
/// while you open a page (the network is yours) and carries on once it has loaded.
@MainActor
final class CacheWarmer: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let shared = CacheWarmer()
    /// When each site was last fetched ahead: not again within half an hour.
    private static var warmed: [String: Date] = [:]
    private var queue: [URL] = []
    private var view: WKWebView?
    private var timeout: DispatchWorkItem?
    private var paused = false
    private var resumeWork: DispatchWorkItem?

    /// Adds `urls` to the list (sites already listed, or fetched in the last half hour, are skipped).
    static func warm(_ urls: [URL]) {
        let w = shared
        for url in urls {
            let site = Domains.site(url.host ?? "")
            guard !site.isEmpty, Date().timeIntervalSince(warmed[site] ?? .distantPast) > 1800,
                  !w.queue.contains(where: { Domains.site($0.host ?? "") == site }) else { continue }
            w.queue.append(url)
        }
        if w.view == nil, !w.paused { w.next() }
    }

    /// When Ufolio opens: Favourites and most-visited sites (HeadStartPlan), shortly after the
    /// first window is up, on a fast unmetered connection only.
    static func warmAtLaunch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard HeadStart.enabled else { return }
            HeadStartPicks.onFastConnection { warm(HeadStartPicks.warmList(space: .personal)) }
        }
    }

    /// You're opening a page: the one being fetched is let go, the rest wait (for resume(), or
    /// 15 seconds if your page never finishes).
    static func pause() {
        let w = shared
        guard !w.queue.isEmpty || w.view != nil else { return }   // nothing to wait
        if let current = w.view?.url { w.queue.insert(current, at: 0) }
        w.paused = true
        w.close()
        w.carryOn(after: 15)
    }

    /// Your page has loaded: carry on a moment later (unless you open another first).
    static func resume() {
        guard shared.paused else { return }
        shared.carryOn(after: 2)
    }

    private func carryOn(after delay: TimeInterval) {
        resumeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.paused = false
            if self.view == nil { self.next() }
        }
        resumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Shred Site Data: nothing more is fetched.
    static func stop() {
        shared.resumeWork?.cancel()
        shared.paused = false
        shared.finish()
    }

    private func next() {
        close()
        guard !paused else { return }   // the list waits for resume()
        guard HeadStart.enabled, !ProcessInfo.processInfo.isLowPowerModeEnabled, !queue.isEmpty else { queue.removeAll(); return }
        let url = queue.removeFirst()
        Self.warmed[Domains.site(url.host ?? "")] = Date()
        // Warm pages are never shown: no extension content scripts run in them.
        let webView = WebViewFactory.make(extensions: false)
        webView.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        WebKitExtras.setMuted(true, webView)
        webView.setAllMediaPlaybackSuspended(true)
        ContentBlocker.shared.update(webView.configuration.userContentController, forHost: url.host)
        webView.load(URLRequest(url: url))
        view = webView
        let work = DispatchWorkItem { [weak self] in self?.next() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func close() {
        timeout?.cancel()
        guard let view else { return }
        self.view = nil
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
        WebKitExtras.close(view)
    }

    private func finish() { queue.removeAll(); close() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A moment for the files it asks for once loaded, then the next.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.view === webView else { return }
            self.next()
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { next() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { next() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { next() }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let ok = ["http", "https", "about", "blob", "data"].contains(action.request.url?.scheme?.lowercased() ?? "")
        preferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript)
        decisionHandler(ok ? .allow : .cancel, preferences)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && !response.canShowMIMEType ? .cancel : .allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) { completionHandler() }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }
}
