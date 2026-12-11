import AppKit
import SwiftUI
import WebKit

/// One browser window: toolbar, tabs and the web content.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let tabs = TabList()
    let container = WebContainer()
    let tabBar = TabBar()
    let split = NSSplitViewController()
    let sidebar = SidebarController()
    lazy var sidebarItem: NSSplitViewItem = {
        let item = NSSplitViewItem(sidebarWithViewController: sidebar)
        item.minimumThickness = 180
        item.maximumThickness = 420
        item.canCollapse = true
        return item
    }()
    private var layout: TabLayout?
    private var defaultsObserver: NSObjectProtocol?
    private var sleepTimer: Timer?
    private var pendingScroll: [TabID: Double] = [:]
    var onClose: (BrowserWindowController) -> Void = { _ in }

    let addressField = NSTextField()
    var backForward: NSToolbarItemGroup?
    private var observations: [TabID: [NSKeyValueObservation]] = [:]
    var blockCounts: [TabID: PageBlockCount] = [:]
    lazy var shieldPopover: NSPopover = {
        let p = NSPopover(); p.behavior = .transient; return p
    }()
    private var tabBarAccessory = NSTitlebarAccessoryViewController()

    init(open urls: [URL?] = [nil]) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Ufolio Browser"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 520, height: 360)
        super.init(window: window)
        window.delegate = self

        let content = NSViewController(); content.view = container
        let contentItem = NSSplitViewItem(viewController: content)
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1280, height: 820))   // setting the controller shrank it to the empty view's size

        tabBar.onSelect = { [weak self] in self?.select($0) }
        tabBar.onClose = { [weak self] in self?.closeTab($0) }
        sidebar.onSelect = { [weak self] in self?.select($0) }
        sidebar.onClose = { [weak self] in self?.closeTab($0) }
        sidebar.onMove = { [weak self] id, index in self?.tabs.move(id, to: index); self?.reloadTabBar() }
        tabBarAccessory.view = tabBar
        tabBarAccessory.layoutAttribute = .bottom
        tabBar.frame.size.height = tabBar.intrinsicContentSize.height
        window.addTitlebarAccessoryViewController(tabBarAccessory)

        installToolbar()
        applyLayout(TabLayout.current())
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyLayout(TabLayout.current()) }
        }
        for url in urls { openTab(url, select: true) }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepIdleTabs() }
        }
        sleepTimer?.tolerance = 10
        window.center()
        window.setFrameAutosaveName("BrowserWindow")
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Tabs

    func webView(for id: TabID) -> WKWebView? { container.webView(for: id) }
    var selectedWebView: WKWebView? { tabs.selectedID.flatMap(webView(for:)) }

    func openTab(_ url: URL?, select: Bool, configuration: WKWebViewConfiguration? = nil) {
        let id = tabs.open(url, after: tabs.selectedID, select: select, now: Date())
        if url != nil, configuration == nil,
           TabSleepPolicy.opensAsleep(selected: select, liveCount: container.webViews.count) {
            tabs.markSuspended([id])   // loads when first selected
            reloadTabBar()
            return
        }
        let webView = makeWebView(for: id, configuration: configuration)
        if let url { webView.load(URLRequest(url: url)) }
        if select { self.select(id) } else { reloadTabBar() }
        if url == nil && select { focusAddressField() }
    }

    /// The web view for a tab created from a page (target=_blank, window.open): WebKit supplies the configuration.
    func openTabFromPage(configuration: WKWebViewConfiguration) -> WKWebView {
        let id = tabs.open(nil, after: tabs.selectedID, select: true, now: Date())
        configuration.userContentController = WKUserContentController()   // its own page rules, not the opener's
        let webView = makeWebView(for: id, configuration: configuration)
        select(id)
        return webView
    }

    func select(_ id: TabID) {
        tabs.select(id, now: Date())
        if container.webView(for: id) == nil {   // a sleeping tab wakes
            let webView = makeWebView(for: id, configuration: nil)
            if let tab = tabs.tabs.first(where: { $0.id == id }), let url = tab.url {
                if tab.scrollY > 0 { pendingScroll[id] = tab.scrollY }
                webView.load(URLRequest(url: url))
            }
        }
        container.show(id)
        reloadTabBar()
        refreshChrome()
        if let webView = container.webView(for: id) { window?.makeFirstResponder(webView) }
    }

    func closeTab(_ id: TabID) {
        observations[id] = nil
        container.remove(id)
        blockCounts[id] = nil
        if let next = tabs.close(id) { select(next) } else { window?.close() }
    }

    func selectTab(offset: Int) {
        guard let id = tabs.selectedID, let i = tabs.index(of: id), !tabs.tabs.isEmpty else { return }
        let n = tabs.tabs.count
        select(tabs.tabs[((i + offset) % n + n) % n].id)
    }

    func selectTab(number: Int) {   // ⌘1–⌘8 pick that tab, ⌘9 the last one (as Safari)
        guard !tabs.tabs.isEmpty else { return }
        let i = number == 9 ? tabs.tabs.count - 1 : number - 1
        if tabs.tabs.indices.contains(i) { select(tabs.tabs[i].id) }
    }

    private func makeWebView(for id: TabID, configuration: WKWebViewConfiguration?) -> WKWebView {
        let webView = WebViewFactory.make(configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        container.add(webView, for: id)
        if blockCounts[id] == nil { blockCounts[id] = PageBlockCount() }
        observations[id] = [
            webView.observe(\.title) { [weak self] wv, _ in MainActor.assumeIsolated { self?.pageChanged(id, wv) } },
            webView.observe(\.url) { [weak self] wv, _ in MainActor.assumeIsolated { self?.pageChanged(id, wv) } },
            webView.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshChrome() } },
            webView.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshChrome() } },
        ]
        return webView
    }

    private func pageChanged(_ id: TabID, _ webView: WKWebView) {
        tabs.update(id) {
            if let url = webView.url { $0.url = url }
            $0.title = webView.title ?? ""
        }
        reloadTabBar()
        if id == tabs.selectedID { refreshChrome() }
    }

    func reloadTabBar() {
        if layout == .side { sidebar.reload(tabs.tabs, selected: tabs.selectedID) } else { tabBar.reload(tabs.tabs, selected: tabs.selectedID) }
    }

    /// Original (tabs along the top) or Vertical (tabs in the sidebar), switched live from Settings.
    func applyLayout(_ new: TabLayout) {
        guard new != layout else { return }
        layout = new
        let vertical = new == .side
        tabBarAccessory.isHidden = vertical
        sidebarItem.isCollapsed = !vertical
        if let toolbar = window?.toolbar {
            let hasToggle = toolbar.items.first?.itemIdentifier == .toggleSidebar
            if vertical && !hasToggle {
                toolbar.insertItem(withItemIdentifier: .toggleSidebar, at: 0)
                toolbar.insertItem(withItemIdentifier: .sidebarTrackingSeparator, at: 1)
            } else if !vertical && hasToggle {
                toolbar.removeItem(at: 1)
                toolbar.removeItem(at: 0)
            }
        }
        if vertical {
            let width = CGFloat(UserDefaults.standard.double(forKey: Prefs.sideTabsWidth))
            split.splitView.setPosition(width > 0 ? width : 250, ofDividerAt: 0)
        }
        reloadTabBar()
    }

    func refreshChrome() {
        let webView = selectedWebView
        if window?.firstResponder !== addressField.currentEditor() {
            addressField.stringValue = webView?.url.map(displayAddress) ?? ""
        }
        backForward?.subitems.first?.isEnabled = webView?.canGoBack ?? false
        backForward?.subitems.last?.isEnabled = webView?.canGoForward ?? false
        window?.title = webView?.title ?? "Ufolio Browser"
    }

    private func displayAddress(_ url: URL) -> String {
        url.scheme == "about" ? "" : url.absoluteString
    }

    // MARK: Address field

    func focusAddressField() {
        window?.makeFirstResponder(addressField)
        addressField.currentEditor()?.selectAll(nil)
    }

    @objc func addressEntered(_ sender: NSTextField) {
        guard let url = AddressInput.resolve(sender.stringValue, search: Prefs.searchURL(for:)) else { return }
        if let webView = selectedWebView {
            webView.load(URLRequest(url: url))
            window?.makeFirstResponder(webView)
        } else {
            openTab(url, select: true)
        }
    }

    // MARK: Window

    /// Lets go of the web views of tabs nobody has looked at for a while (Settings › Memory Saver
    /// and its minutes, as in Ufolio2). The tab keeps its place, title and scroll position.
    func sleepIdleTabs() {
        guard let idle = TabSleepPolicy.idleAfter(minutes: UserDefaults.standard.double(forKey: Prefs.tabSleepMinutes)) else { return }
        sleepTabs(keepRecent: TabSleepPolicy.keepRecent, idleAfter: idle)
    }

    /// The Mac is short of memory: only the last few tabs stay awake (as Ufolio2 did).
    func memoryPressure(critical: Bool) {
        let rule = TabSleepPolicy.underPressure(critical: critical)
        sleepTabs(keepRecent: rule.keepRecent, idleAfter: rule.idleAfter)
    }

    func sleepTabs(keepRecent: Int, idleAfter: TimeInterval) {
        for id in tabs.suspendCandidates(now: Date(), keepRecent: keepRecent, idleAfter: idleAfter) {
            guard let webView = container.webView(for: id) else { tabs.markSuspended([id]); continue }
            if (webView.value(forKey: "_isPlayingAudio") as? Bool) == true { continue }   // keep music playing
            webView.evaluateJavaScript("window.scrollY") { [weak self] y, _ in
                MainActor.assumeIsolated { self?.putToSleep(id, scrollY: (y as? Double) ?? 0) }
            }
        }
    }

    private func putToSleep(_ id: TabID, scrollY: Double) {
        guard tabs.selectedID != id, container.webView(for: id) != nil else { return }
        tabs.update(id) { $0.scrollY = scrollY }
        tabs.markSuspended([id])
        observations[id] = nil
        container.remove(id)
    }

    func windowWillClose(_ notification: Notification) {
        sleepTimer?.invalidate()
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        if layout == .side, !sidebarItem.isCollapsed {
            UserDefaults.standard.set(Double(sidebar.view.frame.width), forKey: Prefs.sideTabsWidth)
        }
        observations.removeAll()
        for tab in tabs.tabs { container.remove(tab.id) }
        onClose(self)
    }
}

extension BrowserWindowController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        openTabFromPage(configuration: configuration)
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let id = container.webViews.first(where: { $0.value === webView })?.key { closeTab(id) }
    }

    /// A page's process ended (often macOS reclaiming memory): the tab in front reloads; a background
    /// tab goes to sleep instead, so memory pressure doesn't bring every page straight back.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let id = tabID(of: webView), id != tabs.selectedID else { webView.reload(); return }
        putToSleep(id, scrollY: tabs.tabs.first { $0.id == id }?.scrollY ?? 0)
    }

    func tabID(of webView: WKWebView) -> TabID? { container.webViews.first { $0.value === webView }?.key }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        if mainFrame {
            // Per-site shields must be in place before the page starts loading.
            ContentBlocker.shared.update(webView.configuration.userContentController, forHost: action.request.url?.host)
        }
        // Script blocking: the site's Force Field setting (Block all turns JavaScript off for it).
        let scriptHost = mainFrame ? action.request.url?.host : webView.url?.host
        let siteOn = !(scriptHost.map(ContentBlocker.shared.isShieldsDown) ?? false)
        let scriptsBlocked = siteOn && ShieldSettings.shared.effective(for: scriptHost).scripts == .blockAll
        preferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript) && !scriptsBlocked
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let id = tabID(of: webView), let y = pendingScroll.removeValue(forKey: id) {
            webView.evaluateJavaScript("window.scrollTo(0, \(y))") { _, _ in }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let id = tabID(of: webView) { blockCounts[id]?.reset() }
    }

    /// WebKit reports each blocked request here: part of WebKit's private navigation-delegate API
    /// (the one Safari uses for its counts). If WebKit drops it, blocking still works; only the count stops.
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func ufolio_webView(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String,
                        performedAction action: NSObject, forURL url: URL) {
        guard action.responds(to: NSSelectorFromString("blockedLoad")),
              (action.value(forKey: "blockedLoad") as? Bool) == true,
              BuiltInRules.category(of: identifier) != .other else { return }
        BlockStats.shared.record(identifier)
        guard let id = tabID(of: webView), let total = blockCounts[id]?.note() else { return }
        // Tell the page's ad-space collapser that ads really were blocked (again at the 5th and 20th,
        // in case the first came before the page's script was ready).
        if [1, 5, 20].contains(total) && Prefs.bool(Prefs.collapseAdSpace) {
            webView.evaluateJavaScript("window.__hushAdsBlocked = true; window.__hushSweep && window.__hushSweep();",
                                       in: nil, in: .defaultClient) { _ in }
        }
    }
}

// MARK: Force Field button

extension BrowserWindowController {
    @objc func showForceField(_ sender: Any?) {
        if shieldPopover.isShown { shieldPopover.close(); return }
        guard let id = tabs.selectedID, let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == .shield }) else { return }
        let host = selectedWebView?.url?.host
        let page = blockCounts[id] ?? PageBlockCount()
        shieldPopover.contentViewController = NSHostingController(rootView: ForceFieldPanel(host: host, page: page) { [weak self] up in
            guard let host else { return }
            ContentBlocker.shared.setShields(up, for: host)
            self?.selectedWebView?.reload()
        })
        shieldPopover.show(relativeTo: item)
    }
}
