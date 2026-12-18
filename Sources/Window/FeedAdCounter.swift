import WebKit

/// Counts the feed ads FeedAds hides on Facebook and X: each one is an ad blocked on its page's Force Field card and in
/// Force Field's totals, as a blocked request is.
@MainActor
final class FeedAdCounter: NSObject, WKScriptMessageHandler {
    static let shared = FeedAdCounter()
    /// Each set of pages gets it once (a pop-up shares its opener's).
    private let attached = NSHashTable<WKUserContentController>.weakObjects()

    func attach(_ controller: WKUserContentController) {
        guard !attached.contains(controller) else { return }
        attached.add(controller)
        // In Ufolio's own script world, as FeedAds runs: the page never sees the handler.
        controller.add(self, contentWorld: .defaultClient, name: FeedAds.handlerName)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the top page of Facebook or X itself may report (the script runs nowhere else).
        guard message.frameInfo.isMainFrame, let webView = message.webView, FeedAds.applies(to: webView.url?.host),
              let n = message.body as? Int, (1...50).contains(n),
              let window = AppDelegate.shared?.allWindows.first(where: { $0.tabID(of: webView) != nil }) else { return }
        window.noteFeedAds(n, in: webView)
    }
}
