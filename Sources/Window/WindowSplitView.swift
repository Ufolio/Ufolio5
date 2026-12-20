import AppKit
import WebKit

/// Split View: two of the window's tabs side by side (View › Split View, ⌃⌘S). The pair and its
/// ratio live in the TabList; this puts them on screen and answers the page area's controls.
extension BrowserWindowController {
    /// Wires the page area's divider, side buttons and link drops to the tabs.
    func setUpSplitView() {
        tabs.splitRatio = Prefs.double(Prefs.splitRatio)
        container.splitRatio = tabs.splitRatio
        container.onFocusSide = { [weak self] id in self?.select(id) }
        container.onCloseSide = { [weak self] id in self?.closeSplitSide(id) }
        container.onSwapSides = { [weak self] in
            self?.tabs.swapSplit()
            self?.showPages()
        }
        container.onRatioChanged = { [weak self] ratio in
            self?.tabs.splitRatio = ratio
            UserDefaults.standard.set(ratio, forKey: Prefs.splitRatio)   // the next split starts the same
        }
        container.onDropLink = { [weak self] url, id, newTab in
            guard let self else { return }
            if newTab { self.openTab(url, select: false); return }
            if let page = self.webView(for: id) { self.userLoad(page, url) }
            self.select(id)
        }
    }

    /// The selected tab's page, or the Split View it's part of.
    func showPages() {
        refreshGlance()   // first: a page opened from it as a tab has left it by then
        container.show(tabs.selectedID, split: tabs.shownSplit)
    }

    /// The tabs of the pair (shown or not), for the small mark on their tabs.
    var splitTabs: Set<TabID> { tabs.split.map { [$0.left, $0.right] } ?? [] }

    /// View › Split View / Close Split View.
    @objc func toggleSplitView(_ sender: Any?) {
        if tabs.shownSplit != nil { closeSplitView() } else { openSplitView(with: nil) }
    }

    /// Shows `other` beside the selected tab; with none, the next tab, or a new one when the
    /// selected tab is the last (it's then the active side, ready for an address).
    func openSplitView(with other: TabID?) {
        guard let current = tabs.selectedID else { return }
        var partner = other ?? TabList.splitPartner(for: current, in: reachableTabs.map(\.id))
        let fresh = partner == nil
        if partner == nil { partner = openTab(nil, select: false, after: current) }
        let replaced = tabs.shownSplit?.partner(of: current)
        guard let partner, tabs.openSplit(with: partner, now: Date()) else {
            if fresh, let partner { closeTab(partner) }   // the empty tab made for it isn't left behind
            return
        }
        // The side it takes the place of goes out of sight: its video was left playing there.
        if let replaced, replaced != partner { wentOutOfSight(replaced) }
        if fresh {
            select(partner)
            focusAddressField()
        } else {
            select(current)   // shows the pair, waking the other side if it was asleep
        }
    }

    /// Ends Split View, keeping the active side; the other side's tab stays open, out of sight.
    func closeSplitView() {
        guard let shown = tabs.shownSplit, let selected = tabs.selectedID, let hidden = shown.partner(of: selected) else { return }
        tabs.closeSplit(now: Date())
        wentOutOfSight(hidden)
        showPages()
        reloadTabBar()
        refreshChrome()   // the other side's start page is put away (it kept reloading with every visit)
    }

    /// A tab leaving this window's view (put back to its pinned page, or moved to another Orbit):
    /// a split it's in ends first, so it never comes back with that tab beside it.
    func leaveSplit(_ id: TabID) {
        guard tabs.split?.partner(of: id) != nil else { return }
        if tabs.shownSplit != nil { closeSplitSide(id) } else { tabs.closeSplit(now: Date()) }
    }

    /// A side's close button: that side goes (its tab stays open) and the other is shown alone.
    func closeSplitSide(_ id: TabID) {
        guard let other = tabs.split?.partner(of: id) else { return }
        if tabs.selectedID == id { select(other) }   // still split, so nothing is left behind yet
        tabs.closeSplitSide(id, now: Date())
        wentOutOfSight(id)
        showPages()
        reloadTabBar()
        refreshChrome()
    }

    /// A side no longer on screen pauses its sound and video, as a tab you leave does (Settings).
    func wentOutOfSight(_ id: TabID) {
        // The page floating over it too, whatever Settings say (as `select`): it's in no list, so nothing shows where its sound is.
        if let g = tabs.glance, g.over == id { webView(for: g.tab)?.pauseAllMediaPlayback(completionHandler: nil) }
        guard let page = webView(for: id), Prefs.bool(Prefs.pauseBackgroundMedia) || PerformanceMode.current.pausesBackgroundMedia else { return }
        page.pauseAllMediaPlayback(completionHandler: nil)
    }

    /// The tab menu's Split View item: with that tab beside the selected one, or (on a tab of
    /// the pair) Close Split View.
    func splitMenuItem(for id: TabID) -> NSMenuItem {
        if let split = tabs.split, split.contains(id) {
            return ActionMenuItem(title: "Close Split View") { [weak self] in
                guard let self else { return }
                if self.tabs.shownSplit == nil { self.select(id) }
                self.closeSplitView()
            }
        }
        let withSelected = id == tabs.selectedID
        return ActionMenuItem(title: withSelected ? "Open Split View" : "Open in Split View") { [weak self] in
            self?.openSplitView(with: withSelected ? nil : id)
        }
    }
}
