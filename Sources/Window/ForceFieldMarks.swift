import WebKit

/// Force Field's panel, from the window's side: putting its changes into the page beside it, and Show on Page.
extension BrowserWindowController {
    /// A setting changed for the site in tab `id`. With the page in view beside the panel, it loads again a moment
    /// after the last change; under the card, once that's put away.
    func siteShieldsChanged(_ id: TabID) {
        shieldSiteChanged.insert(id)
        guard forceFieldCard.isAside else { return }
        pendingSiteLoad?.cancel()
        let load = DispatchWorkItem { [weak self] in self?.loadChangedSitesWhenReady() }
        pendingSiteLoad = load
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: load)
    }

    /// Not while a company's exception is still being made: the page would load with it stopped as before. (Ten tries
    /// at most, so it can't wait for ever.)
    func loadChangedSitesWhenReady(tries: Int = 10) {
        pendingSiteLoad?.cancel()   // the panel closing as one waits: one load, not two
        guard AllowRules.shared.isBusy, tries > 0 else { loadChangedSites(); return }
        let load = DispatchWorkItem { [weak self] in self?.loadChangedSitesWhenReady(tries: tries - 1) }
        pendingSiteLoad = load
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: load)
    }

    func loadChangedSites() {
        pendingSiteLoad?.cancel()
        pendingSiteLoad = nil
        let changed = shieldSiteChanged
        shieldSiteChanged = []
        for id in changed { webView(for: id)?.reload() }
    }

    /// Show on Page: a mark in each place an advert was taken out of the tab's page, or the marks taken off again.
    func markBlocked(_ show: Bool, in id: TabID) {
        guard let page = webView(for: id), let count = blockCounts[id] else { return }
        page.evaluateJavaScript(BlockedMarks.script(show: show), in: nil, in: .defaultClient) { [weak self, weak count] result in
            guard show, case .success(let value) = result, let n = value as? Int else { count?.shownOnPage = nil; return }
            // The panel closed before the page answered: its marks go too (they stayed until it next loaded).
            guard let self, self.madeForceFieldCard?.isOpen == true else { self?.markBlocked(false, in: id); return }
            count?.shownOnPage = n
        }
    }

    /// The panel's gone: no page keeps its marks.
    func clearPageMarks() {
        for (id, count) in blockCounts where count.shownOnPage != nil { markBlocked(false, in: id) }
    }
}
