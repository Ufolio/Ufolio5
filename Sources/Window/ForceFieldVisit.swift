import WebKit

/// Lower for This Visit, from the window's side: Force Field off for one tab's web view until
/// that tab goes to another site (VisitLowering keeps which tabs, ContentBlocker their rules).
extension BrowserWindowController {
    /// The Force Field pop-up's Lower for This Visit / Raise Again, for the tab in front.
    func setLoweredForVisit(_ lower: Bool) {
        guard let id = tabs.selectedID, let webView = selectedWebView else { return }
        if lower {
            guard let host = webView.url?.host else { return }
            loweredVisits.lower(id, on: host)
        } else {
            loweredVisits.raise(id)
        }
        ContentBlocker.shared.setLowered(lower, for: webView.configuration.userContentController)
        webView.reload()
    }

    /// A tab's main frame is going to `host`: leaving the site it was lowered on brings Force
    /// Field back, before the new site's first request (so nothing from it gets through).
    func raiseVisitIfLeaving(_ webView: WKWebView, for host: String?) {
        guard let id = tabID(of: webView), loweredVisits.navigated(id, to: host) else { return }
        ContentBlocker.shared.setLowered(false, for: webView.configuration.userContentController)
    }

    /// The pop-up's controls for the visit in front.
    func visitControls() -> VisitControls {
        let lowered = tabs.selectedID.map(loweredVisits.isLowered) ?? false
        return VisitControls(lowered: lowered, setLowered: { [weak self] lower in self?.setLoweredForVisit(lower) },
                             pageURL: selectedWebView?.url)
    }
}
