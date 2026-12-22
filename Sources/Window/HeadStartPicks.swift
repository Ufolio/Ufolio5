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
    /// Worked out at most every 5 minutes for each profile: every window walked all of History for it every 4 minutes.
    /// Made again sooner when pages have left History since (cleared, or a site removed): sites you'd just erased
    /// went on being fetched ahead for up to 5 minutes.
    @MainActor private static var warmLists: [UUID: (made: Date, pages: Int, marks: [URL], list: [URL])] = [:]

    @MainActor static func warmList(space: ProfileSpace) -> [URL] {
        let pages = space.history.entries.count
        // Made again when Favourites change too: one you'd just removed went on being connected to ahead for 5 minutes.
        let marks = space.bookmarks.favourites.map(\.url)
        // (Not "from the future" either: with the clock set back, one list was kept for as long as it had gone back.)
        if let kept = warmLists[space.id], (0..<300).contains(Date().timeIntervalSince(kept.made)), pages >= kept.pages,
           kept.marks == marks { return kept.list }
        let list = makeWarmList(space: space)
        warmLists[space.id] = (Date(), pages, marks, list)
        return list
    }

    @MainActor private static func makeWarmList(space: ProfileSpace) -> [URL] {
        let frequent = space.history.entries.values
            .filter { $0.url.scheme?.lowercased() == "https" }
            .map { [now = Date()] in ($0.url, $0.score(at: now)) }
            // Only pages scoring enough to be picked are looked up: every page in History was, each against its site's settings.
            .filter { $0.1 >= HeadStartPlan.minimumScore }
            // Not a site set to be forgotten when closed: warming it at launch put its cookies back for nothing.
            .filter { !ForgetOnClose.shouldForget(Domains.site($0.0.host ?? "")) }
        return HeadStartPlan.warmList(favourites: space.bookmarks.favourites.map(\.url)
            .filter { !ForgetOnClose.shouldForget(Domains.site($0.host ?? "")) }, frequent: frequent)
    }

    /// The sites Head Start has learned you visit often, worked out from History in one pass and kept a minute
    /// (asked on every page that arrives, so it mustn't walk all of History each time).
    @MainActor static func learned(_ url: URL, space: ProfileSpace) -> Bool {
        // By the profile's id: an ObjectIdentifier can be given to the next profile's space once a deleted one's has gone.
        let key = space.id, pages = space.history.entries.count
        if let cached = learnedSites[key], (0..<60).contains(Date().timeIntervalSince(cached.at)), pages >= cached.pages {   // (as warmList)
            return cached.sites.contains(TileIcons.host(url))
        }
        let now = Date()
        var scores: [String: Double] = [:]
        for entry in space.history.entries.values where ["http", "https"].contains(entry.url.scheme ?? "") {
            scores[TileIcons.host(entry.url), default: 0] += entry.score(at: now)
        }
        let sites = Set(scores.filter { $0.value >= HeadStartPlan.minimumScore }.keys)
        learnedSites[key] = (now, pages, sites)
        return sites.contains(TileIcons.host(url))
    }
    @MainActor private static var learnedSites: [UUID: (at: Date, pages: Int, sites: Set<String>)] = [:]

    /// A profile deleted: what was learned from its History goes with it.
    @MainActor static func forget(profile id: UUID) {
        warmLists[id] = nil
        learnedSites[id] = nil
    }

    /// Your likeliest next sites, best first: Favourites you use, then the sites you visit most. History is scored off the
    /// main thread (up to 10,000 pages, just as the start page appears and you start typing), then `done` on the main thread.
    @MainActor static func likely(limit: Int = 6, space given: ProfileSpace? = nil, then done: @escaping @MainActor ([Pick]) -> Void) {
        let space = given ?? .personal
        let entries = Array(space.history.entries.values)
        let marks = space.bookmarks.favourites.prefix(12).map { (url: $0.url, title: $0.title) }
        DispatchQueue.global(qos: .userInitiated).async {
            let ranked = rank(entries: entries, marks: marks, now: Date())
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Not a site set to be forgotten when closed, as in warmList: loading it ahead put its cookies back.
                    done(ranked.filter { !ForgetOnClose.shouldForget(Domains.site($0.url.host ?? "")) }.prefix(limit).map { $0 })
                }
            }
        }
    }

    /// The scoring itself: pure, so it runs on any thread.
    nonisolated static func rank(entries: [HistoryEntry], marks: [(url: URL, title: String)], now: Date) -> [Pick] {
        var visits: [String: Double] = [:]
        // Each web page scored once, for both its site's visits and the best pages below (History was walked and
        // scored twice).
        let pages = entries.compactMap { entry -> (entry: HistoryEntry, score: Double)? in
            ["http", "https"].contains(entry.url.scheme ?? "") ? (entry, entry.score(at: now)) : nil
        }
        for page in pages { visits[TileIcons.host(page.entry.url), default: 0] += page.score }
        var scored: [(Pick, Double)] = []
        var seen = Set<String>()
        for (i, mark) in marks.enumerated() {
            let host = TileIcons.host(mark.url)
            guard seen.insert(host).inserted else { continue }
            let used = visits[host] ?? 0
            // (An untitled favourite goes by its site: its notice had a blank for the name. So does one named only in
            // spaces, and its name loses any characters that would have turned it round.)
            // A favourite you never open still ranks by its place in the bar, behind ones you do.
            scored.append((Pick(url: mark.url, title: StartPageModel.named(mark.title, or: host), frequent: used >= 3), used + 1.5 / Double(i + 1)))
        }
        // The 20 best pages, scored once each (as many pages of one site may be among them).
        let frequent = pages.sorted { $0.score > $1.score }.prefix(20).map(\.entry)
        for entry in frequent {
            let host = TileIcons.host(entry.url)
            guard seen.insert(host).inserted, let used = visits[host], used >= 3 else { continue }
            scored.append((Pick(url: entry.url, title: host, frequent: true), used * 0.8))
        }
        return scored.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Runs `work` on the main thread if the connection is fast and unmetered, and the Mac isn't
    /// in Low Power Mode: Head Start never spends your data or battery.
    static func onFastConnection(_ work: @escaping @MainActor () -> Void) {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            monitor.cancel()
            monitor.pathUpdateHandler = nil   // it held the monitor, and the monitor it: neither ever went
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
///
/// One web view does every site on the list: making a new one each time (a new page process,
/// every Force Field rule and script set up again) cost more than some of the fetches saved,
/// right after your own page had loaded. Between sites it shows a blank page with its history
/// cleared; it's closed once the list is done.
@MainActor
final class CacheWarmer: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let shared = CacheWarmer()
    /// When each site was last fetched ahead: not again within half an hour.
    private static var warmed: [String: Date] = [:]
    private var queue: [URL] = []
    /// The view, while a site is loading in it (nil between sites and when done).
    private var view: WKWebView?
    /// The same view between sites, blank, kept for the next one.
    private var spare: WKWebView?
    /// The site's own load: callbacks for the blank page, or a load that was stopped, don't count.
    private var current: WKNavigation?
    /// The site being fetched (as listed, not where it went on to).
    private var loading: URL?
    private var timeout: DispatchWorkItem?
    private var paused = false
    private var resumeWork: DispatchWorkItem?

    /// Adds `urls` to the list (sites already listed, or fetched in the last half hour, are skipped).
    static func warm(_ urls: [URL]) {
        let w = shared
        // Sites fetched over half an hour ago (or "from the future") count as never fetched: let go, as every start page's
        // picks added theirs for the rest of the session.
        warmed = warmed.filter { (0...1800).contains(Date().timeIntervalSince($0.value)) }
        for url in urls {
            let site = Domains.site(url.host ?? "")
            // https only, and never a sign-out or "remove" page (as HeadStartPlan): the start page's picks weren't checked.
            // (A fetch "from the future", the clock set back since, is old too: the site wasn't fetched again until it caught up.)
            guard url.scheme?.lowercased() == "https", !PageRules.hasSideEffects(url), !site.isEmpty,
                  !(0...1800).contains(Date().timeIntervalSince(warmed[site] ?? .distantPast)),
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

    /// You're opening a page: the one being fetched is stopped, the rest wait (for resume(), or
    /// 15 seconds if your page never finishes).
    static func pause() {
        let w = shared
        guard !w.queue.isEmpty || w.view != nil else { return }   // nothing to wait
        // The site it was fetching, as asked for: the view's own address was still the blank page between sites until the
        // site had answered, so that went back on the list and the site was dropped.
        if w.view != nil, let current = w.loading { w.queue.insert(current, at: 0) }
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
        guard HeadStart.enabled, !ProcessInfo.processInfo.isLowPowerModeEnabled, !queue.isEmpty else { finish(); return }
        let url = queue.removeFirst()
        Self.warmed[Domains.site(url.host ?? "")] = Date()
        let webView = reusableView() ?? makeView()
        ContentBlocker.shared.update(webView.configuration.userContentController, forHost: url.host)
        current = webView.load(URLRequest(url: url))
        loading = url
        view = webView
        let work = DispatchWorkItem { [weak self] in self?.next() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func makeView() -> WKWebView {
        // Warm pages are never shown: no extension content scripts run in them.
        let webView = WebViewFactory.make(extensions: false)
        webView.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        WebKitExtras.setMuted(true, webView)
        webView.setAllMediaPlaybackSuspended(true)
        return webView
    }

    /// The view from the last site, its history (and the page kept with it) cleared; nil if this
    /// WebKit can't clear a history, or there's none.
    private func reusableView() -> WKWebView? {
        guard let spare else { return nil }
        self.spare = nil
        let list = spare.backForwardList
        guard list.responds(to: Self.clearHistory) else { WebKitExtras.close(spare); return nil }
        list.perform(Self.clearHistory)
        WebViewFactory.apply(spare.configuration.preferences)   // Settings may have changed since
        return spare
    }

    /// WebKit's own: clears a history but for the current page (as Head Start uses it).
    private static let clearHistory = NSSelectorFromString("_clear")

    /// The site being fetched is stopped; the view waits on a blank page (no scripts left running
    /// in it) for the next one.
    private func close() {
        timeout?.cancel()
        current = nil
        guard let view else { return }
        self.view = nil
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
        spare = view
    }

    /// The list is done: the view goes, and its page process with it.
    private func finish() {
        queue.removeAll()
        close()
        if let spare {
            self.spare = nil
            spare.navigationDelegate = nil
            spare.uiDelegate = nil
            spare.stopLoading()
            WebKitExtras.close(spare)
        }
    }

    private func isCurrent(_ webView: WKWebView, _ navigation: WKNavigation?) -> Bool {
        webView === view && navigation != nil && navigation === current
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isCurrent(webView, navigation) else { return }
        // A moment for the files it asks for once loaded, then the next.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.view === webView, self.current === navigation else { return }
            self.next()
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if isCurrent(webView, navigation) { next() }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if isCurrent(webView, navigation) { next() }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Its process is gone: the view isn't kept for another site.
        if webView === spare { spare = nil; WebKitExtras.close(webView) }
        guard webView === view else { return }
        timeout?.cancel(); current = nil; view = nil
        webView.navigationDelegate = nil; webView.uiDelegate = nil
        WebKitExtras.close(webView)
        next()
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        // A link for a new tab never opens from here, and isn't this page going anywhere (as Head Start's).
        guard action.targetFrame != nil else { return decisionHandler(.cancel, preferences) }
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        // Nor on to plain http or a look-alike site (a redirect, a script), as Head Start turns them away: fetched
        // unseen, with your cookies, and no warning anyone could see.
        let unasked = (action.targetFrame?.isMainFrame ?? true)
            && (scheme == "http" || Lookalike.check(host: action.request.url?.host ?? "") != nil)
        // Nor a download (an <a download> its script clicks), as Head Start turns away: allowed, WebKit makes it one, from
        // a page fetched unseen.
        let ok = ["http", "https", "about", "blob", "data"].contains(scheme) && !unasked && !action.shouldPerformDownload
        // Each page it moves on to has its own site's rules, as Head Start's: a redirect kept the first site's.
        if ok, action.targetFrame?.isMainFrame ?? true { ContentBlocker.shared.update(webView.configuration.userContentController, forHost: action.request.url?.host) }
        // A site set to Force Field's "Block all" scripts runs none here either, as in a tab or Head Start (its scripts
        // ran each time it was fetched ahead).
        let host = (action.targetFrame?.isMainFrame ?? true) ? action.request.url?.host : webView.url?.host
        let blocked = host.map { !ContentBlocker.shared.isShieldsDown($0, privately: false)
            && ShieldSettings.shared.effective(for: $0, privately: false).scripts == .blockAll } ?? false
        preferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript) && !blocked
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
    /// The camera and microphone: never for a page fetched unseen (WebKit's own prompt asked otherwise, past your settings).
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}
