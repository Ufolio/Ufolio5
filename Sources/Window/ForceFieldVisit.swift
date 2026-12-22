import WebKit

/// Lower for This Visit, from the window's side: Force Field off for one tab's web view until
/// that tab goes to another site (VisitLowering keeps which tabs, ContentBlocker their rules).
extension BrowserWindowController {
    /// The Force Field pop-up's Lower for This Visit / Raise Again, for the tab in front.
    /// `reload`: false when something else loads the page again straight after (Force Field switched off on the site).
    func setLoweredForVisit(_ lower: Bool, reload: Bool = true) {
        guard let id = tabs.selectedID, let webView = selectedWebView else { return }
        // Your choice now: with a page of another site still on its way, the reload stopped that load, and
        // lowerAgainIfStayed lowered what you'd just raised.
        pendingRaise[id] = nil
        if lower {
            // The page on screen, as the pop-up names: lowered for a site still loading, the reload raised it again at once.
            guard let host = committedURL(webView)?.host else { return }
            loweredVisits.lower(id, on: host)
        } else {
            loweredVisits.raise(id)
        }
        ContentBlocker.shared.setLowered(lower, for: webView.configuration.userContentController)
        guard reload else { return }
        reloadTab(id)
        if madeForceFieldCard?.isOpen == true { prepareForceField() }   // its "Lowered for this visit" is this tab's
    }

    /// A tab's main frame is going to `host`: leaving the site it was lowered on brings Force
    /// Field back, before the new site's first request (so nothing from it gets through).
    func raiseVisitIfLeaving(_ webView: WKWebView, for host: String?) {
        guard let id = tabID(of: webView), let site = loweredVisits.sites[id], loweredVisits.navigated(id, to: host) else { return }
        ContentBlocker.shared.setLowered(false, for: webView.configuration.userContentController)
        pendingRaise[id] = site   // until the new page arrives: if it never does, the visit is lowered again
    }

    /// The page that was to take the tab off its lowered site never came (a download, an error, stopped): it's
    /// still on that site, so Force Field goes back down. It used to stay up, the pop-up saying it was raised.
    func lowerAgainIfStayed(_ webView: WKWebView) {
        guard let id = tabID(of: webView), let site = pendingRaise.removeValue(forKey: id) else { return }
        guard let host = committedURL(webView)?.host, Domains.site(host) == site else { return }   // (not a download's)
        loweredVisits.lower(id, on: host)
        ContentBlocker.shared.setLowered(true, for: webView.configuration.userContentController)
    }

    /// The pop-up's controls for the visit in front.
    func visitControls() -> VisitControls {
        let lowered = tabs.selectedID.map(loweredVisits.isLowered) ?? false
        return VisitControls(lowered: lowered, setLowered: { [weak self] lower in self?.setLoweredForVisit(lower) },
                             dropLowered: { [weak self] in self?.setLoweredForVisit(false, reload: false) },
                             pageURL: selectedWebView.flatMap(committedURL))   // the page on screen, not one still on its way
    }
}
