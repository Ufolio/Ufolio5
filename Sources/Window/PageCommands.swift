import AppKit
import UniformTypeIdentifiers
import WebKit

/// The everyday page and tab commands every browser has (menus in MainMenu.swift).
extension BrowserWindowController {
    // MARK: Find

    /// Edit › Find (⌘F, ⌘G, ⇧⌘G, ⌘E): the find bar under the tabs (FindBar). The menu item's
    /// tag is the NSTextFinder.Action it stands for.
    @objc func performFindAction(_ sender: NSMenuItem) {
        guard frontWebView?.url != nil, let bar = findBar else { NSSound.beep(); return }
        switch NSTextFinder.Action(rawValue: sender.tag) {
        case .nextMatch?, .previousMatch?:
            if findAccessory.isHidden { showFindBar() }
            bar.find(backwards: sender.tag == NSTextFinder.Action.previousMatch.rawValue)
        case .setSearchString?:
            showFindBar()
            bar.useSelection()
        default:
            showFindBar()
            bar.field.selectText(nil)
        }
    }

    func showFindBar() {
        findAccessory.isHidden = false
        window?.makeFirstResponder(findBar?.field)
    }

    /// Done, Esc, or another tab: the highlight goes and the page has the keys again.
    func hideFindBar() {
        guard isFinding else { return }
        findAccessory.isHidden = true
        findBar?.forgetFound()   // (the Find bar's own close clears its match; this ran on the new tab's page too)
        if let target = keyTarget { window?.makeFirstResponder(target) }
    }

    // MARK: Zoom

    /// View › Zoom In / Zoom Out (⌘+ / ⌘−) and Actual Size (⌘0: your normal size, Settings ›
    /// Page zoom), remembered for the site.
    @objc func zoomIn(_ sender: Any?) { changeZoom(by: 1) }
    @objc func zoomOut(_ sender: Any?) { changeZoom(by: -1) }
    @objc func actualSize(_ sender: Any?) { changeZoom(by: 0) }

    private func changeZoom(by direction: Int) {
        // In Reader, its text size, as Safari's: ⌘+ zoomed the page hidden under it instead.
        if let style = readerStyleShown {
            switch direction {
            case 1: style.bigger()
            case -1: style.smaller()
            default: style.size = 19
            }
            return
        }
        guard let webView = frontWebView else { return }
        let zoom = direction == 0 ? normalZoom : SiteZoom.step(webView.pageZoom, by: direction)
        webView.pageZoom = zoom
        guard let host = committedURL(webView)?.host else { return }   // the page you see, not one on its way
        // Not written down from a private window: the site would be on disk after it closed. Kept in memory while
        // private windows are open instead (it went back to normal at the next link).
        if isPrivate { Self.privateZooms[Domains.site(host)] = zoom } else { SiteZoom.set(zoom, for: host, normal: normalZoom) }
        // The site's other open pages too, as Safari has it (they kept the old size until reloaded).
        let site = Domains.site(host)
        for window in AppDelegate.shared?.allWindows ?? [] where window.isPrivate == isPrivate {
            for other in window.container.webViews.values where other !== webView
                && other.url?.host.map(Domains.site) == site && abs(other.pageZoom - zoom) > 0.001 { other.pageZoom = zoom }
        }
    }
    /// Zoom chosen in private windows, by site, until Ufolio quits (never on disk).
    static var privateZooms: [String: Double] = [:]

    /// The tab in front shows Reader.
    var showsReader: Bool { readerStyleShown != nil }

    /// Reader's choices, while the tab in front shows Reader.
    private var readerStyleShown: ReaderStyle? {
        guard frontReader != nil else { return nil }
        return ReaderStyle.shared
    }

    private var normalZoom: Double { Prefs.double(Prefs.defaultZoom) > 0 ? Prefs.double(Prefs.defaultZoom) : 1 }

    /// A page arrived: the zoom you chose for its site (or Settings' default).
    func applySiteZoom(_ webView: WKWebView) {
        guard let host = webView.url?.host else { return }
        let zoom = (isPrivate ? Self.privateZooms[Domains.site(host)] : nil) ?? SiteZoom.zoom(for: host) ?? normalZoom
        if abs(webView.pageZoom - zoom) > 0.001 { webView.pageZoom = zoom }
    }

    // MARK: Print, PDF, Save

    /// File › Print… (⌘P).
    @objc func printPage(_ sender: Any?) {
        guard let webView = shownForPrinting, webView.url != nil, let window else { NSSound.beep(); return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        let operation = webView.printOperation(with: info)
        operation.view?.frame = webView.bounds   // WebKit's print view starts empty-sized
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// File › Export as PDF…: the whole page as one PDF.
    @objc func exportPDF(_ sender: Any?) {
        guard let webView = shownForPrinting, let page = frontWebView, webView.url != nil else { NSSound.beep(); return }
        webView.createPDF { [weak self] result in
            MainActor.assumeIsolated {
                guard let data = try? result.get() else { NSSound.beep(); return }
                // Named after the page, not Reader's own (whose address is blank, so every one was "Page").
                self?.save(data, name: self?.suggestedName(for: page) ?? "Page", type: .pdf)
            }
        }
    }

    /// What Print and Export as PDF make: the article while Reader shows it, as Safari does (it printed the page hidden
    /// under Reader, ads, menus and all), else the page.
    private var shownForPrinting: WKWebView? {
        frontReader ?? frontWebView
    }

    /// File › Save As… (⌘S): the page and everything it shows, as a web archive.
    @objc func savePage(_ sender: Any?) {
        guard let webView = frontWebView, webView.url != nil else { NSSound.beep(); return }
        webView.createWebArchiveData { [weak self] result in
            MainActor.assumeIsolated {
                guard let data = try? result.get() else { NSSound.beep(); return }
                self?.save(data, name: self?.suggestedName(for: webView) ?? "Page", type: .webArchive)
            }
        }
    }

    private func suggestedName(for webView: WKWebView) -> String {
        let title = (webView.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.isEmpty ? (webView.url?.host ?? "Page") : title
        // As a download's name is made safe: a title starting with "." saved a hidden file, and one with text-reversing
        // marks showed a false extension.
        return DownloadNames.safe(String(name.prefix(120)))
    }

    private func save(_ data: Data, name: String, type: UTType) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            // Written away from the main thread: a long page's PDF, or a save to a slow or network disk, held every window.
            // Counted, so quitting straight after waits for it (it quit mid-write and the file was never there).
            PendingWrites.run {
                do {
                    try data.write(to: url, options: .atomic)
                    // Marked as from the web, as a download is: a saved page carries the site's scripts, and opened
                    // later it ran them as a file on this Mac, able to read the folder it was saved in.
                    var file = url, values = URLResourceValues()
                    values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Ufolio",
                                                   kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String]
                    try? file.setResourceValues(values)
                } catch {
                    let problem = error as NSError
                    DispatchQueue.main.async { _ = UfolioAlert(error: problem).runModal() }
                }
            }
        }
    }

    // MARK: Open, Stop, Home, Paste and Go

    /// File › Open File… (⌘O): a page, PDF, picture or web archive from your Mac, in a new tab.
    @objc func openFile(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html, .pdf, .image, .plainText, .webArchive, .svg]
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url, let self else { return }
                // Into an empty New Tab rather than beside it (one was left behind, empty).
                let id = self.selectedTabIsEmpty ? (self.tabs.selectedID ?? self.openTab(nil, select: true)) : self.openTab(nil, select: true)
                // A page downloaded from the web can read only itself: given its folder (usually Downloads), it could
                // read every other file there and send them anywhere. One made on this Mac keeps its folder, for its
                // pictures and styles.
                if let page = self.webView(for: id) {
                    self.userLoad(page, url)
                    self.window?.makeFirstResponder(page)   // as go(to:): a new tab's address field kept the keyboard, and stayed empty
                }
            }
        }
    }

    /// View › Stop (⌘.).
    @objc func stopLoading(_ sender: Any?) { frontWebView?.stopLoading() }

    /// History › Home (⇧⌘H): your homepage (Settings › General).
    @objc func goHome(_ sender: Any?) {
        let home = Prefs.string(Prefs.homepage)
        guard !home.isEmpty else { NSSound.beep(); return }
        go(to: home)
    }

    /// Edit › Paste and Go: opens the address (or searches for the words) on the clipboard.
    @objc func pasteAndGo(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { NSSound.beep(); return }
        // An address broken over lines is joined up, other text's line breaks become spaces (AddressInput.joiningLines).
        go(to: String(AddressInput.joiningLines(text).prefix(4000)))
    }

    // MARK: Tabs

    /// Window › Duplicate Tab: the same page in a new tab next to it.
    @objc func duplicateTab(_ sender: Any?) {
        if let id = tabs.selectedID { duplicate(id) }
    }

    /// Loads a tab's page again. One that never arrived (stopped, or its process ended first) is nothing WebKit can
    /// reload, and the tab stayed blank: its address is loaded afresh.
    func reloadTab(_ id: TabID) {
        guard let webView = webView(for: id) else { return }
        if webView.backForwardList.currentItem == nil, let url = tab(id)?.url, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") {
            userLoad(webView, url)
        } else {
            webView.reload()
        }
    }

    func pageURL(_ id: TabID) -> URL? { webView(for: id)?.url ?? tabs.tabs.first { $0.id == id }?.url }

    private func duplicate(_ id: TabID) {
        guard let url = pageURL(id) else { NSSound.beep(); return }
        if tabs.selectedID != id { select(id) }
        // Next to it, whatever Settings › Tabs says of new tabs. With its Back and Forward, as Safari duplicates a tab.
        _ = openTab(url, select: true, after: id, history: history(of: id))
    }

    /// Window › Mute Tab / Unmute Tab.
    @objc func toggleMuteTab(_ sender: Any?) {
        if let id = tabs.selectedID { toggleMute(id) }
    }

    /// Mutes or unmutes one tab (the speaker on it, or Window › Mute Tab).
    func toggleMute(_ id: TabID) {
        // A tab gone while its menu was open: nothing to mute (its id was kept in the muted list for good).
        guard tabs.index(of: id) != nil else { return }
        let mute = !mutedTabs.contains(id)
        if mute { mutedTabs.insert(id) } else { mutedTabs.remove(id) }
        if let webView = webView(for: id) { WebKitExtras.setMuted(mute, webView) }
        updateAudio(id)
    }

    /// Window › Move Tab to New Window.
    @objc func moveTabToNewWindow(_ sender: Any?) {
        if let id = tabs.selectedID { moveToNewWindow(id) }
    }

    private func moveToNewWindow(_ id: TabID) {
        guard visibleTabs.count > 1, let url = pageURL(id) else { NSSound.beep(); return }
        // In the new window the tab stays in its Orbit (it took whichever Orbit another window last showed).
        if let app = AppDelegate.shared, let orbit = tab(id)?.orbit {
            // A Stealth tab stays in its Stealth session (a fresh one signed it out of everything).
            let fresh = app.openWindow([url], isPrivate: isPrivate, profile: space.id, privateStore: isPrivate ? websiteData : nil)
            // With its Back and Forward, as Safari moves a tab (it arrived with no history).
            // A sleeping tab's too (it kept its history while its page was closed, and lost it here).
            if let moved = fresh.tabs.selectedID { fresh.takeHistory(history(of: id), for: moved) }
            if mutedTabs.contains(id), let moved = fresh.tabs.selectedID { fresh.toggleMute(moved) }   // still muted (it started playing aloud)
            if let moved = fresh.tabs.selectedID, fresh.orbitStore.orbit(orbit) != nil, orbit != fresh.currentOrbit {
                fresh.tabs.update(moved) { $0.orbit = orbit }
                fresh.switchOrbit(to: orbit, force: true)
            }
        } else { onNewWindow(url, true) }
        closeTabs([id], remembering: false)   // moved, not closed: it's no "recently closed" page
    }

    /// You closed a tab. The last one goes back to your page (Settings › General › Closing the
    /// last tab shows: the start page or your homepage) and the window stays; closing that page
    /// then closes the window.
    func closeTabByUser(_ id: TabID, confirmed: Bool = false) {
        if !confirmed, askBeforeClosing(id) { return }   // Settings › Tabs: a pinned tab, or Picture in Picture
        if tab(id)?.pinnedPage != nil, !isPrivate { unloadPinned(id); return }   // a pinned tab only goes to sleep
        guard visibleTabs.count == 1, let current = pageURL(id) else { closeTab(id); return }
        let page = Self.newPage(Prefs.lastTabPage)
        if let page, PageRules.same(page, current) { closeTab(id); return }   // already there
        _ = openTab(page, select: true)
        closeTab(id)
    }

    /// A tab's right-click menu (along the top or in the sidebar).
    func tabMenu(_ id: TabID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false   // its own enabled states (AppKit turned the greyed-out items back on)
        let shown = visibleTabs
        let hasPage = pageURL(id) != nil, many = shown.count > 1
        func add(_ title: String, enabled: Bool = true, _ run: @escaping () -> Void) {
            let item = ActionMenuItem(title: title, run: run)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add("Reload Tab", enabled: hasPage) { [weak self] in
            // The tab gone while its menu was open: nothing to reload (selecting it picked a tab that isn't there).
            guard let self, self.tabs.index(of: id) != nil else { return }
            if self.webView(for: id) != nil { self.reloadTab(id) } else { self.select(id) }   // a sleeping tab wakes
        }
        add("Duplicate Tab", enabled: hasPage) { [weak self] in self?.duplicate(id) }
        add(mutedTabs.contains(id) ? "Unmute Tab" : "Mute Tab") { [weak self] in self?.toggleMute(id) }
        if !isPrivate { menu.addItem(boomerangMenuItem(for: id)) }
        menu.addItem(.separator())
        let pinning = orbitItems(for: id)
        if !pinning.isEmpty { pinning.forEach(menu.addItem); menu.addItem(.separator()) }
        add("Move Tab to New Window", enabled: hasPage && many) { [weak self] in self?.moveToNewWindow(id) }
        menu.addItem(splitMenuItem(for: id))
        menu.addItem(.separator())
        add("Close Tab") { [weak self] in self?.closeTabByUser(id) }
        // Only when there's another tab it would close (pinned tabs stay): it was on with only pinned ones, and did nothing.
        add("Close Other Tabs", enabled: shown.contains { $0.id != id && $0.pinnedPage == nil }) { [weak self] in
            // The tab gone while its menu was open (its page closed itself): there's no tab to keep, and every
            // other tab of the Orbit closed (the window too, with no pinned tabs or other Orbits).
            guard let self, self.tabs.index(of: id) != nil else { return }
            if self.tabs.selectedID != id { self.select(id) }
            // This Orbit's other tabs; pinned tabs stay.
            self.closeTabs(self.visibleTabs.filter { $0.id != id && $0.pinnedPage == nil }.map(\.id))
        }
        let right = shown.firstIndex { $0.id == id }.map { shown[($0 + 1)...].filter { $0.pinnedPage == nil }.count } ?? 0
        add("Close Tabs to the Right", enabled: right > 0) { [weak self] in
            guard let self else { return }
            let now = self.visibleTabs
            guard let i = now.firstIndex(where: { $0.id == id }) else { return }
            self.closeTabs(now[(i + 1)...].filter { $0.pinnedPage == nil }.map(\.id))
        }
        return menu
    }

    /// Develop (Settings › Advanced › Show features for web developers): Web Inspector (⌥⌘I).
    @objc func showWebInspector(_ sender: Any?) {
        guard Prefs.bool(Prefs.developerFeatures), let webView = frontWebView else { NSSound.beep(); return }
        let get = NSSelectorFromString("_inspector")
        guard webView.responds(to: get), let inspector = webView.perform(get)?.takeUnretainedValue() as? NSObject,
              inspector.responds(to: NSSelectorFromString("show")) else { NSSound.beep(); return }
        inspector.perform(NSSelectorFromString("show"))
    }

    // MARK: Last session

    /// This window's tabs for the next launch (nil for a private window, or one with no pages).
    var savedWindow: SavedSession.Window? {
        guard !isPrivate, let window else { return nil }
        let kept = tabs.tabs.filter { $0.id != tabs.glance?.tab }   // a page only glanced at isn't a tab to bring back
        let pages = kept.map { tab -> SavedSession.Page in
            let live = webView(for: tab.id)
            // Not the title of Ufolio's "can't open this page" page: the tab came back asleep, named after the error.
            // (A page still on its way in has "" for a title, not nil: a tab waking as Ufolio quit came back with no name.)
            let shown = live?.title ?? ""
            let title = live.map(PageError.isShowing) == true ? "" : shown.isEmpty ? tab.title : shown
            return (live?.url ?? tab.url, title, tab.orbit.raw, tab.pinnedPage)
        }
        let selected = kept.firstIndex { $0.id == tabs.selectedID } ?? 0
        // One on screen is seen now, whenever it was chosen (Split View's other side was closed as unseen after a relaunch):
        // to the hour, or the session would differ, and be written again, at every look.
        let hour = Date(timeIntervalSinceReferenceDate: (Date().timeIntervalSinceReferenceDate / 3600).rounded(.down) * 3600)
        let seen = kept.map { (lastSelected: tabs.isOnScreen($0.id) ? max($0.lastSelected, hour) : $0.lastSelected,
                               scrollY: $0.isSuspended ? $0.scrollY : keptPlace($0.id, 0)) }
        let frame = window.styleMask.contains(.fullScreen) ? frameBeforeFullScreen ?? window.frameDescriptor : window.frameDescriptor
        return SavedSession.window(profile: space.id, tabs: pages, selected: selected, frame: frame, seen: seen)
    }

    /// Puts back a window from last session: every tab asleep (no page loaded, so launch stays
    /// quick) but the one you were on.
    func restore(_ saved: SavedSession.Window) {
        // Its size and place as you left it (saved with the session, but every window came back at one size, the
        // first window's, stacked on the one before).
        func putBack() {
            guard !saved.frame.isEmpty, let window else { return }
            window.setFrame(from: saved.frame)
            if let screen = window.screen ?? NSScreen.main {
                window.setFrame(window.constrainFrameRect(window.frame, to: screen), display: false)   // a screen since unplugged
            }
        }
        putBack()
        if !saved.frame.isEmpty { rememberSize() }
        var ids: [TabID] = []
        let first = orbitStore.orbits[0].id
        for page in saved.tabs {
            // A tab from before Orbits, or from an Orbit since deleted, belongs to the first one.
            let orbit = page.orbit.map(OrbitID.init).flatMap { orbitStore.orbit($0)?.id } ?? first
            let id = tabs.open(page.url, after: ids.last, select: false, now: Date(), orbit: orbit)
            tabs.update(id) {
                $0.title = page.title; $0.pinnedPage = page.pinnedPage
                if let seen = page.lastSelected { $0.lastSelected = seen }
                if let y = page.scrollY { $0.scrollY = y }
            }
            ids.append(id)
            ExtensionEvents.tabOpened(id, in: self)
        }
        guard !ids.isEmpty else { return }
        tabs.markSuspended(ids)
        putBack()
        let selected = ids[min(max(saved.selected, 0), ids.count - 1)]
        currentOrbit = tab(selected)?.orbit ?? first
        tabs.ensurePinned(shownOrbit, now: Date())   // pinned since, or never opened in this window
        select(selected)
        // The first tab opened was counted as the one just left: it came forward in its Orbit, and never closed by itself.
        if ids[0] != selected, let seen = saved.tabs[0].lastSelected { tabs.update(ids[0]) { $0.lastSelected = seen } }
        refreshOrbitUI()
    }

    // MARK: Menus

    /// Greys out what doesn't apply, and names the mute item for the tab.
    func validatePageCommand(_ item: NSMenuItem) -> Bool? {
        let hasPage = frontWebView?.url != nil
        switch item.action {
        case #selector(performFindAction(_:)), #selector(printPage(_:)), #selector(exportPDF(_:)), #selector(savePage(_:)),
             #selector(duplicateTab(_:)), #selector(autofillForm(_:)):   // AutoFill Form was on over the start page, and beeped
            return hasPage
        // Only with a web page open in this Orbit to bookmark (it was on with none, and beeped).
        case #selector(addBookmarksForOpenTabs(_:)):
            return visibleTabs.contains { tab in
                (webView(for: tab.id)?.url ?? tab.url).map { ["http", "https"].contains($0.scheme ?? "") } == true
            }
        case #selector(zoomIn(_:)) where readerStyleShown != nil: return readerStyleShown!.size < ReaderStyle.sizes.last!
        case #selector(zoomOut(_:)) where readerStyleShown != nil: return readerStyleShown!.size > ReaderStyle.sizes.first!
        case #selector(actualSize(_:)) where readerStyleShown != nil: return readerStyleShown!.size != 19
        case #selector(zoomIn(_:)): return hasPage && (frontWebView?.pageZoom ?? 3) < SiteZoom.levels.last! - 0.001
        case #selector(zoomOut(_:)): return hasPage && (frontWebView?.pageZoom ?? 0) > SiteZoom.levels.first! + 0.001
        case #selector(actualSize(_:)): return hasPage && abs((frontWebView.map { Double($0.pageZoom) } ?? normalZoom) - normalZoom) > 0.001
        case #selector(stopLoading(_:)): return frontWebView?.isLoading == true
        case #selector(goBack(_:)): return frontWebView?.canGoBack == true
        case #selector(goForward(_:)): return frontWebView?.canGoForward == true
        case #selector(selectTabByNumber(_:)): return Prefs.bool(Prefs.commandNumberTabs) && !visibleTabs.isEmpty
        // Off with nowhere to go, as Safari's: with one tab, Next and Previous Tab looked available; with none closed,
        // Reopen Last Closed Tab only beeped.
        case #selector(nextTab(_:)), #selector(previousTab(_:)): return reachableTabs.count > 1   // (not those in closed folders)
        case #selector(reopenClosedTab(_:)): return !recentlyClosedTabs.isEmpty
        case #selector(addTrialReminder(_:)), #selector(addReceiptByHand(_:)): return !isPrivate
        case #selector(openFavouriteByNumber(_:)):
            return Prefs.bool(Prefs.commandOptionNumberFavourites) && space.bookmarks.favourites.indices.contains(item.tag - 1)
        case #selector(moveTabToNewWindow(_:)): return hasPage && visibleTabs.count > 1
        case #selector(nextOrbit(_:)), #selector(previousOrbit(_:)): return orbitStore.inUse && !isPrivate
        case #selector(newOrbit(_:)), #selector(importFromArc(_:)): return !isPrivate
        case #selector(selectOrbit(_:)):
            item.state = (item.representedObject as? UUID) == currentOrbit.raw ? .on : .off
            return true
        case #selector(showWebInspector(_:)):
            item.isHidden = !Prefs.bool(Prefs.developerFeatures)
            return hasPage
        case #selector(togglePinTab(_:)):
            let pinned = tabs.selectedID.flatMap(tab)?.pinnedPage != nil
            item.title = pinned ? "Unpin Tab" : "Pin Tab"
            return !isPrivate && (pinned || hasPage)
        case #selector(newTabFolder(_:)): return !isPrivate
        case #selector(toggleMuteTab(_:)):
            item.title = tabs.selectedID.map { mutedTabs.contains($0) } == true ? "Unmute Tab" : "Mute Tab"
            return hasPage
        case #selector(goHome(_:)): return !Prefs.string(Prefs.homepage).isEmpty
        case #selector(toggleTabSidebar(_:)):   // tabs down the side only
            let side = TabLayout.current() == .side
            item.title = side && !sidebarItem.isCollapsed ? "Hide Sidebar" : "Show Sidebar"
            return side
        case #selector(toggleSplitView(_:)):
            item.title = tabs.shownSplit != nil ? "Close Split View" : "Split View"
            return tabs.selectedID != nil
        case #selector(toggleCompactMode(_:)):   // tabs along the top only
            item.state = Prefs.bool(Prefs.compactMode) ? .on : .off
            return TabLayout.current() == .top
        default: return nil
        }
    }
}

/// A menu item that runs a closure (no target to keep alive elsewhere).
final class ActionMenuItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func runAction() { run() }
}
