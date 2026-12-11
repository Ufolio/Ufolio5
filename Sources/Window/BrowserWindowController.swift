import AppKit
import WebKit

/// One browser window: toolbar, tabs and the web content.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    let tabs = TabList()
    let container = WebContainer()
    let tabBar = TabBar()
    let split = NSSplitViewController()
    var onClose: (BrowserWindowController) -> Void = { _ in }

    let addressField = NSTextField()
    var backForward: NSToolbarItemGroup?
    private var observations: [TabID: [NSKeyValueObservation]] = [:]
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
        split.addSplitViewItem(contentItem)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1280, height: 820))   // setting the controller shrank it to the empty view's size

        tabBar.onSelect = { [weak self] in self?.select($0) }
        tabBar.onClose = { [weak self] in self?.closeTab($0) }
        tabBarAccessory.view = tabBar
        tabBarAccessory.layoutAttribute = .bottom
        tabBar.frame.size.height = tabBar.intrinsicContentSize.height
        window.addTitlebarAccessoryViewController(tabBarAccessory)

        installToolbar()
        for url in urls { openTab(url, select: true) }
        window.center()
        window.setFrameAutosaveName("BrowserWindow")
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Tabs

    func webView(for id: TabID) -> WKWebView? { container.webView(for: id) }
    var selectedWebView: WKWebView? { tabs.selectedID.flatMap(webView(for:)) }

    func openTab(_ url: URL?, select: Bool, configuration: WKWebViewConfiguration? = nil) {
        let id = tabs.open(url, after: tabs.selectedID, select: select, now: Date())
        let webView = makeWebView(for: id, configuration: configuration)
        if let url { webView.load(URLRequest(url: url)) }
        if select { self.select(id) } else { reloadTabBar() }
        if url == nil && select { focusAddressField() }
    }

    /// The web view for a tab created from a page (target=_blank, window.open): WebKit supplies the configuration.
    func openTabFromPage(configuration: WKWebViewConfiguration) -> WKWebView {
        let id = tabs.open(nil, after: tabs.selectedID, select: true, now: Date())
        let webView = makeWebView(for: id, configuration: configuration)
        select(id)
        return webView
    }

    func select(_ id: TabID) {
        tabs.select(id, now: Date())
        if container.webView(for: id) == nil {   // a suspended tab comes back
            let webView = makeWebView(for: id, configuration: nil)
            if let url = tabs.tabs.first(where: { $0.id == id })?.url { webView.load(URLRequest(url: url)) }
        }
        container.show(id)
        reloadTabBar()
        refreshChrome()
        if let webView = container.webView(for: id) { window?.makeFirstResponder(webView) }
    }

    func closeTab(_ id: TabID) {
        container.remove(id)
        observations[id] = nil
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

    func reloadTabBar() { tabBar.reload(tabs.tabs, selected: tabs.selectedID) }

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

    func windowWillClose(_ notification: Notification) {
        for tab in tabs.tabs { container.remove(tab.id) }
        observations.removeAll()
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

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
}
