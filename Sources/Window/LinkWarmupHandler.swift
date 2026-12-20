import WebKit

/// Opens the connections, and fetches the pages, LinkWarmup's page script asks for (see LinkWarmup), through the tab's own
/// network session.
@MainActor
final class LinkWarmupHandler: NSObject, WKScriptMessageHandler {
    static let shared = LinkWarmupHandler()
    private let attached = NSHashTable<WKUserContentController>.weakObjects()
    private static let preconnect = NSSelectorFromString("_preconnectToServer:")
    /// A page asking far more often than a pointer moves gets no more: at most 10 a second, everywhere.
    /// By the Mac's running time: by the clock, set back, the asks "from the future" never aged out, and no link was
    /// warmed until it caught up.
    private var recent: [TimeInterval] = []
    /// The site each tab's page came from, if it lets its pages be kept (LinkAhead).
    private let reusable = NSMapTable<WKWebView, NSString>.weakToStrongObjects()

    /// A page is arriving in a tab (or loading ahead of one): whether its site's links are worth fetching early.
    func pageAnswered(_ response: URLResponse, in webView: WKWebView) {
        guard let answer = response as? HTTPURLResponse, (200..<300).contains(answer.statusCode), let host = answer.url?.host?.lowercased(),
              LinkAhead.isReusable(cacheControl: answer.value(forHTTPHeaderField: "Cache-Control"), vary: answer.value(forHTTPHeaderField: "Vary"))
        else { reusable.removeObject(forKey: webView); return }
        reusable.setObject(host as NSString, forKey: webView)
    }

    /// Fetched by the page itself, as WebKit's own link prefetch: the one kind of early fetch a click then uses.
    private static let fetch = """
    const link = document.createElement('link');
    link.rel = 'prefetch'; link.href = page;
    link.onload = link.onerror = () => link.remove();
    (document.head || document.documentElement).append(link);
    """

    private func fetchPage(_ text: String, in webView: WKWebView) {
        // Not in a private window: nothing fetched is kept there, so WebKit asked for the page again at the click.
        guard webView.configuration.websiteDataStore.isPersistent, text.count <= 2000, let url = URL(string: text), let host = url.host?.lowercased(), host == webView.url?.host?.lowercased(),
              reusable.object(forKey: webView) as String? == host, LinkAhead.mayFetch(url), Live.isOn("headStart", host: host),
              // One that would be cleaned or skipped on its way opens at another address: this one would go to waste.
              CleanLinks.skipRedirect(url) == nil, !CleanLinks.isEnabled || CleanLinks.cleaned(url) == nil, mayAsk() else { return }
        HeadStartPicks.onFastConnection { [weak webView] in
            guard let webView, webView.url?.host?.lowercased() == host else { return }   // it has moved on
            webView.callAsyncJavaScript(Self.fetch, arguments: ["page": url.absoluteString], in: nil, in: .defaultClient)
        }
    }

    /// At most 10 a second, everywhere (see `recent`).
    private func mayAsk() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        recent.removeAll { now - $0 > 1 }
        guard recent.count < 10 else { return false }
        recent.append(now)
        return true
    }

    func attach(_ controller: WKUserContentController) {
        guard !attached.contains(controller) else { return }
        attached.add(controller)
        controller.add(self, contentWorld: .defaultClient, name: LinkWarmup.handlerName)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard LinkWarmup.isOn, message.frameInfo.isMainFrame, let webView = message.webView else { return }
        if let page = (message.body as? [String: Any])?["page"] as? String { fetchPage(page, in: webView); return }
        guard let text = message.body as? String, text.count <= 300,
              let url = URL(string: text), url.scheme == "https", let host = url.host, !host.isEmpty,
              host.lowercased() != webView.url?.host?.lowercased(),
              webView.responds(to: Self.preconnect), mayAsk() else { return }
        webView.perform(Self.preconnect, with: url as NSURL)
    }
}
