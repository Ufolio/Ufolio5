import AppKit
import WebKit

/// Holds the web views of tabs that aren't suspended and shows the selected one.
@MainActor
final class WebContainer: NSView {
    private(set) var webViews: [TabID: WKWebView] = [:]
    private weak var shown: WKWebView?

    func webView(for id: TabID) -> WKWebView? { webViews[id] }

    func add(_ webView: WKWebView, for id: TabID) { webViews[id] = webView }

    func show(_ id: TabID?) {
        let next = id.flatMap { webViews[$0] }
        guard next !== shown else { return }
        shown?.removeFromSuperview()
        if let next {
            next.frame = bounds
            next.autoresizingMask = [.width, .height]
            addSubview(next)
        }
        shown = next
    }

    /// Lets a tab's web view go (closing or suspending the tab).
    func remove(_ id: TabID) {
        guard let webView = webViews.removeValue(forKey: id) else { return }
        if webView === shown { shown = nil }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
        // End the page now, as Safari does when a tab closes, so WebKit never keeps a page whose
        // view has gone (with 250 tabs, a GPU restart then crashed resetting such a page).
        let close = NSSelectorFromString("_close")
        if webView.responds(to: close) { webView.perform(close) }
    }
}
