import WebKit

/// A page that couldn't be opened (the address is wrong, the Mac is offline, the site isn't
/// answering): instead of a blank page, a short page saying why, as Safari's. The address stays,
/// so Reload and Try Again try that address again.
@MainActor
enum PageError {
    static func show(_ error: any Error, in webView: WKWebView) {
        let error = error as NSError
        // Stopped by you, or the link became a download: nothing went wrong.
        guard error.domain == NSURLErrorDomain, error.code != NSURLErrorCancelled,
              let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        arriving[ObjectIdentifier(webView)] = url
        // Offline: the alien who's lost contact, and a game while you wait.
        if [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed].contains(error.code) {
            webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: OfflinePage.html)
            return
        }
        let (title, detail) = words(for: error.code, host: url.host ?? url.absoluteString)
        webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: page(title: title, detail: detail))
    }

    /// The page's process ended again soon after it was reloaded for the same reason: a page that keeps crashing
    /// (it was reloaded for ever, the tab flickering and the fans running). Shown once, rather than reloading again.
    static func showCrashed(in webView: WKWebView) {
        let html = page(title: "This page keeps having a problem",
                        detail: "Ufolio reloaded it, and the problem came back. Reload to try again.")
        // A page whose process ended can have lost its address: then the one in its history, else
        // the message on its own. Giving up there left the tab blank, with nothing to say why.
        guard let url = webView.url ?? webView.backForwardList.currentItem?.url else {
            webView.loadHTMLString(html, baseURL: nil)
            return
        }
        arriving[ObjectIdentifier(webView)] = url
        webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
    }

    /// Web views whose next page is one of these, and those showing one now: neither goes in
    /// History (nor its title over the address's real one).
    /// Kept with the address it's for: an error page you left before it arrived (typing another address at once)
    /// marked the next real page as one, which then never went in History.
    private static var arriving: [ObjectIdentifier: URL] = [:], showing = Set<ObjectIdentifier>()

    /// A page arrived in this web view: true when it's one of these.
    static func committed(_ webView: WKWebView) -> Bool {
        let id = ObjectIdentifier(webView)
        if let expected = arriving.removeValue(forKey: id), expected == webView.url { showing.insert(id); return true }
        showing.remove(id)
        return false
    }
    static func isShowing(_ webView: WKWebView) -> Bool { showing.contains(ObjectIdentifier(webView)) }
    /// A web view closed.
    static func forget(_ webView: WKWebView) {
        arriving[ObjectIdentifier(webView)] = nil; showing.remove(ObjectIdentifier(webView))
    }

    private static func words(for code: Int, host: String) -> (String, String) {
        switch code {
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            ("Ufolio can’t find the server", "Ufolio can’t find “\(host)”. Check the address for typos.")
        case NSURLErrorTimedOut:
            ("The page took too long to answer", "“\(host)” didn’t respond in time. It may be busy, or down for a while.")
        case NSURLErrorCannotConnectToHost:
            ("Ufolio can’t connect to the server", "“\(host)” isn’t accepting connections right now.")
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorClientCertificateRejected:
            ("This connection isn’t private", "Ufolio can’t confirm that this is the real “\(host)”, so it didn’t open the page.")
        default:
            ("Ufolio can’t open this page", "Something went wrong opening “\(host)”.")
        }
    }

    private static func page(title: String, detail: String) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>\(escaped(title))</title>
        <meta name="color-scheme" content="light dark"><style>
        html, body { height: 100%; margin: 0; }
        body { display: flex; align-items: center; justify-content: center; font: 13px -apple-system, sans-serif;
               color: #1d1d1f; background: #f5f5f7; -webkit-user-select: none; }
        @media (prefers-color-scheme: dark) { body { color: #f5f5f7; background: #1e1e20; } p { color: #a1a1a6; } }
        main { max-width: 420px; padding: 24px; text-align: center; }
        h1 { font-size: 22px; font-weight: 600; letter-spacing: -0.01em; margin: 0 0 8px; }
        p { color: #6e6e73; line-height: 1.45; margin: 0 0 20px; }
        button { font: inherit; font-weight: 500; padding: 6px 16px; border-radius: 999px; border: 0;
                 color: #fff; background: #0a84ff; cursor: default; }
        button:active { opacity: 0.8; }
        </style></head><body><main><h1>\(escaped(title))</h1><p>\(escaped(detail))</p>
        <button onclick="location.reload()">Try Again</button></main></body></html>
        """
    }
}
