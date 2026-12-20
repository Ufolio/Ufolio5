import AppKit
import WebKit

/// What the menu bar fills in as it opens, as Safari's does: today's pages and the days before in
/// History, the tabs you closed, your Favourites, the tab layout. Each list is read only when its
/// menu opens, from the window in front.
@MainActor
final class MenuFiller: NSObject, NSMenuDelegate {
    static let shared = MenuFiller()

    private override init() {
        super.init()
        // All History cleared: the windows you closed (and the last session's) went on offering every page they had,
        // and reopening them put the pages back in History.
        // Only that profile's: clearing Work's history took away Personal's closed windows as well.
        NotificationCenter.default.addObserver(forName: HistoryStore.clearedAll, object: nil, queue: .main) { [weak self] note in
            let cleared = note.object as? HistoryStore
            MainActor.assumeIsolated {
                guard let self else { return }
                for profile in Set((self.closedWindows + (self.lastSession?.windows ?? [])).map(\.profile))
                    where ProfileSpace.space(for: profile).history === cleared { self.forgetWindows(of: profile) }
            }
        }
    }

    /// The History menu's pages go after the item with this tag, and are tagged `pageTag`.
    static let historyMarkTag = 7_000
    static let pageTag = 7_001

    enum Kind: Int { case history = 1, recentlyClosed, favourites, tabLayout }

    /// The browser window in front (or the last one used, when Settings or the Library is in front).
    static var front: BrowserWindowController? {
        (NSApp.mainWindow?.windowController as? BrowserWindowController)
            ?? NSApp.orderedWindows.lazy.compactMap { $0.windowController as? BrowserWindowController }.first
    }

    /// A menu filled by this, as it opens.
    static func menu(_ title: String, _ kind: Kind) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.delegate = shared
        menu.identifier = NSUserInterfaceItemIdentifier("filler.\(kind.rawValue)")
        return menu
    }

    /// A ⌘ shortcut: answered from the items already there. Without this AppKit filled History (up to 380 pages,
    /// each with its icon) before every shortcut you typed anywhere in Ufolio, a stall on older Macs. The pages
    /// added have no shortcuts of their own, so the fixed items are all there is to look through.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        guard let item = Self.item(in: menu, matching: event), let selector = item.action else { return false }
        let receiver = item.target ?? NSApp.target(forAction: selector, to: nil, from: item)
        if let validator = receiver as? NSMenuItemValidation, !validator.validateMenuItem(item) { return false }
        target.pointee = receiver as AnyObject?
        action.pointee = selector
        return true
    }

    /// The item (here, or in a fixed submenu) whose shortcut is this key press.
    static func item(in menu: NSMenu, matching event: NSEvent) -> NSMenuItem? {
        let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let pressed = event.modifierFlags.intersection(relevant)
        // The key itself, without Shift's change to it (⇧] types "}"), and the Delete key as the menus write it: History
        // answers its own shortcuts, and Shred Site Data's ⇧⌘⌫ was never found there, so it did nothing.
        // With ⌘ down, as the Mac's own menus have it: a Russian, Greek or Hebrew keyboard types Latin letters then, and
        // by the letter printed on the key none of History's shortcuts worked there.
        let typed = event.characters(byApplyingModifiers: .command).flatMap { $0.isEmpty ? nil : $0 } ?? event.characters(byApplyingModifiers: [])
        var key = (typed ?? event.charactersIgnoringModifiers ?? "").lowercased()
        if key == "\u{7f}" { key = "\u{8}" }
        for item in menu.items where item.isEnabled || item.action != nil {
            if let sub = item.submenu, sub.delegate == nil, let found = Self.item(in: sub, matching: event) { return found }
            guard !item.keyEquivalent.isEmpty else { continue }
            var wanted = item.keyEquivalentModifierMask.intersection(relevant)
            let equivalent = item.keyEquivalent
            if equivalent != equivalent.lowercased() { wanted.insert(.shift) }   // "D" means ⇧ as well
            if equivalent.lowercased() == key, wanted == pressed { return item }
        }
        return nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let raw = menu.identifier?.rawValue, raw.hasPrefix("filler."),
              let kind = Int(raw.dropFirst("filler.".count)).flatMap(Kind.init) else { return }
        switch kind {
        case .history: fillHistory(menu)
        case .recentlyClosed: fillRecentlyClosed(menu)
        case .favourites: fillFavourites(menu)
        case .tabLayout: fillTabLayout(menu)
        }
    }

    // MARK: History

    /// Today's latest pages in the menu itself, the rest of today under Earlier Today, then a
    /// menu for each of the six days before.
    private func fillHistory(_ menu: NSMenu) {
        menu.items.filter { $0.tag == Self.pageTag }.forEach(menu.removeItem)
        guard let mark = menu.items.firstIndex(where: { $0.tag == Self.historyMarkTag }),
              let window = Self.front, !window.isPrivate, window.space.history.isLoaded else { return }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let since = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let entries = window.space.history.entries.values
            .filter { $0.lastVisit >= since && ["http", "https"].contains($0.url.scheme ?? "") }
            .sorted { $0.lastVisit > $1.lastVisit }
        guard !entries.isEmpty else { return }
        var items: [NSMenuItem] = []
        let todays = entries.filter { $0.lastVisit >= today }
        items += todays.prefix(20).map { pageItem($0, for: window) }
        if todays.count > 20 { items.append(dayItem("Earlier Today", Array(todays.dropFirst(20)), for: window)) }
        for back in 1...6 {
            guard let start = calendar.date(byAdding: .day, value: -back, to: today),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
            let day = entries.filter { $0.lastVisit >= start && $0.lastVisit < end }
            if !day.isEmpty { items.append(dayItem(start.formatted(.dateTime.weekday(.wide).day().month(.wide)), day, for: window)) }
        }
        let separator = NSMenuItem.separator()
        items.append(separator)
        for (offset, item) in items.enumerated() {
            item.tag = Self.pageTag
            menu.insertItem(item, at: mark + 1 + offset)
        }
    }

    private func dayItem(_ title: String, _ entries: [HistoryEntry], for window: BrowserWindowController) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        entries.prefix(60).map { pageItem($0, for: window) }.forEach(sub.addItem)
        item.submenu = sub
        return item
    }

    private func pageItem(_ entry: HistoryEntry, for window: BrowserWindowController) -> NSMenuItem {
        // A title of spaces alone, or one with characters that turn it round, by its site or cleaned (a blank or reversed row).
        page(StartPageModel.named(entry.title, or: TileIcons.host(entry.url)), entry.url, for: window)
    }

    /// A page to open in `window` (the one in front), with its icon. The window is found once per menu and handed in:
    /// looked for again for each of History's 380-odd pages, with Settings or the Library in front every window was
    /// gone through for each one.
    private func page(_ title: String, _ url: URL, for window: BrowserWindowController?) -> NSMenuItem {
        let item = NSMenuItem(title: Self.shortened(title), action: #selector(BrowserWindowController.openFromMenu(_:)), keyEquivalent: "")
        item.representedObject = url
        item.target = window   // not the key window: from Settings or the Library they were all greyed out
        item.toolTip = url.absoluteString
        item.image = Favicons.shared.icon(for: url).map(Self.menuSized)
            ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        return item
    }

    /// Long titles shortened in the middle, as Safari's menus do.
    static func shortened(_ title: String, limit: Int = 60) -> String {
        guard title.count > limit else { return title }
        let half = (limit - 1) / 2
        return title.prefix(half) + "…" + title.suffix(half)
    }

    private static func menuSized(_ image: NSImage) -> NSImage {
        let copy = image.copy() as? NSImage ?? image
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }

    // MARK: Recently Closed and Favourites

    private func fillRecentlyClosed(_ menu: NSMenu) {
        menu.removeAllItems()
        let front = Self.front
        let closed = front?.recentlyClosedTabs ?? []
        guard !closed.isEmpty else {
            let none = NSMenuItem(title: "No Recently Closed Tabs", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        for tab in closed.prefix(20) {
            // Named by its site when it closed before it had a title (a blank row), and reopened as a tab, in its
            // own Orbit, leaving the list (it replaced the page you were on, and stayed listed).
            let item = page(StartPageModel.named(tab.title, or: TileIcons.host(tab.url)), tab.url, for: front)
            item.action = #selector(BrowserWindowController.reopenClosedFromMenu(_:))
            item.representedObject = tab
            menu.addItem(item)
        }
    }

    private func fillFavourites(_ menu: NSMenu) {
        menu.removeAllItems()
        let front = Self.front
        let marks = front?.space.bookmarks.favourites ?? []
        guard !marks.isEmpty else {
            let none = NSMenuItem(title: "No Favourites", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
            return
        }
        for mark in marks.prefix(40) {
            let item = page(StartPageModel.named(mark.title, or: TileIcons.host(mark.url)), mark.url, for: front)
            item.action = #selector(BrowserWindowController.openBookmarkFromMenu(_:))   // Settings › Tabs › bookmarks in new tabs
            menu.addItem(item)
        }
    }

    // MARK: View options

    private func fillTabLayout(_ menu: NSMenu) {
        menu.removeAllItems()
        for (layout, title, symbol) in [(TabLayout.top, "Tabs on Top", "rectangle.topthird.inset.filled"),
                                        (.side, "Tabs at the Side", "sidebar.left")] {
            let item = NSMenuItem(title: title, action: #selector(setTabLayout(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = layout.rawValue
            item.state = TabLayout.current() == layout ? .on : .off
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
    }

    @objc private func setTabLayout(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        UserDefaults.standard.set(raw, forKey: Prefs.tabLayout)
    }

    /// View › Always Show Toolbar in Full Screen (off: it slides away with the menu bar, as macOS does).
    static let toolbarInFullScreenKey = "alwaysShowToolbarInFullScreen"

    @objc func toggleToolbarInFullScreen(_ sender: Any?) {
        let defaults = UserDefaults.standard
        let always = !defaults.bool(forKey: Self.toolbarInFullScreenKey)
        defaults.set(always, forKey: Self.toolbarInFullScreenKey)
        // Already in full screen: now, not only the next time (the toolbar went on hiding until you left full screen).
        // The toolbar may only hide along with the menu bar.
        var options = NSApp.presentationOptions
        guard options.contains(.fullScreen), options.contains(.autoHideMenuBar) else { return }
        if always { options.remove(.autoHideToolbar) } else { options.insert(.autoHideToolbar) }
        if options != NSApp.presentationOptions { NSApp.presentationOptions = options }
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleToolbarInFullScreen(_:)):
            item.state = UserDefaults.standard.bool(forKey: Self.toolbarInFullScreenKey) ? .on : .off
        case #selector(reopenLastClosedWindow(_:)): return !closedWindows.isEmpty
        case #selector(reopenLastSession(_:)): return lastSession != nil
        default: break
        }
        return true
    }

    // MARK: Windows

    /// File › Close All Windows.
    @objc func closeAllWindows(_ sender: Any?) {
        NSApp.windows.filter { $0.windowController is BrowserWindowController && ($0.isVisible || $0.isMiniaturized) }.forEach { $0.performClose(nil) }
    }

    /// The windows you closed this run, latest last (not private ones).
    private(set) var closedWindows: [SavedSession.Window] = []
    /// The windows open when Ufolio last quit, when it didn't open with them (set at launch).
    var lastSession: SavedSession?

    func windowClosed(_ saved: SavedSession.Window?) {
        guard let saved, !saved.tabs.isEmpty else { return }
        closedWindows.append(saved)
        if closedWindows.count > 10 { closedWindows.removeFirst() }
    }

    /// A profile deleted: its windows are never offered again. Its windows, closed as it went, came back from
    /// Reopen Last Closed Window in Personal, every page it had open with them.
    func forgetWindows(of profile: UUID) {
        closedWindows.removeAll { $0.profile == profile }
        if let session = lastSession {
            let left = session.windows.filter { $0.profile != profile }
            lastSession = left.isEmpty ? nil : SavedSession(windows: left)
        }
    }

    /// History › Reopen Last Closed Window.
    @objc func reopenLastClosedWindow(_ sender: Any?) {
        guard let saved = closedWindows.popLast() else { NSSound.beep(); return }
        reopen([saved])
    }

    /// History › Reopen All Windows from Last Session.
    @objc func reopenLastSession(_ sender: Any?) {
        guard let session = lastSession else { NSSound.beep(); return }
        lastSession = nil
        reopen(session.windows)
    }

    private func reopen(_ windows: [SavedSession.Window]) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        let profiles = Set(Profiles.all().map(\.id))
        for saved in windows {
            let profile = Prefs.bool(Prefs.profilesEnabled) && profiles.contains(saved.profile) ? saved.profile : Profiles.personalID
            app.openWindow([], profile: profile).restore(saved)
        }
    }

    // MARK: Help

    @objc func showHelp(_ sender: Any?) {
        if let url = URL(string: "https://github.com/\(Signing.repo)#readme") { NSWorkspace.shared.open(url) }
    }
}

@MainActor
extension MenuFiller: NSMenuItemValidation {}

// MARK: The window's menu commands

extension BrowserWindowController {
    /// A page picked from History, Recently Closed or Favourites: in this tab, or a new one with ⌘.
    /// History › Recently Closed: that tab back, as ⇧⌘T brings back the last.
    @objc func reopenClosedFromMenu(_ sender: NSMenuItem) {
        guard let tab = sender.representedObject as? RecentlyClosed.Tab else { return }
        comeForward()
        forgetClosed(tab)
        reopen(tab)
    }

    /// Picked from the menu bar with Settings or the Library in front: the page opened out of sight behind them.
    func comeForward() { if window?.isKeyWindow == false { window?.makeKeyAndOrderFront(nil) } }

    @objc func openFromMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        comeForward()
        if NSEvent.modifierFlags.contains(.command) { openTab(url, select: true) } else { go(to: url.absoluteString) }
    }

    /// Bookmarks › Show Start Page: a new tab on the start page (this one, if it's already empty).
    @objc func showStartPage(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        guard !selectedTabIsEmpty else { return }
        openTab(nil, select: true)
    }

    /// File › Share…: the system's picker, under the address field.
    @objc func sharePage(_ sender: Any?) {
        guard let url = selectedWebView?.url, ["http", "https"].contains(url.scheme ?? ""), let page = selectedWebView else { NSSound.beep(); return }
        // From the top of the page when the field is out of sight (Compact Mode with the toolbar tucked away, or the
        // sidebar shut): a picker can't hang from a view that isn't on screen.
        guard addressField.window == nil || addressField.isHiddenOrHasHiddenAncestor else {
            NSSharingServicePicker(items: [url]).show(relativeTo: addressField.bounds, of: addressField, preferredEdge: .minY)
            return
        }
        let top = NSRect(x: page.bounds.midX, y: page.isFlipped ? page.bounds.minY : page.bounds.maxY - 1, width: 1, height: 1)
        NSSharingServicePicker(items: [url]).show(relativeTo: top, of: page, preferredEdge: page.isFlipped ? .maxY : .minY)
    }

    /// Bookmarks › Add Bookmarks for Open Tabs…: every page open here into a new folder you name.
    @objc func addBookmarksForOpenTabs(_ sender: Any?) {
        // The tabs of the Orbit you're looking at, each page once (every Orbit's went in, and a page open twice
        // was bookmarked twice).
        var seen = Set<URL>()
        let pages = visibleTabs.compactMap { tab -> (URL, String)? in
            guard let url = webView(for: tab.id)?.url ?? tab.url, ["http", "https"].contains(url.scheme ?? ""),
                  seen.insert(url).inserted else { return nil }
            let page = webView(for: tab.id)
            return (url, page.map { PageError.isShowing($0) ? "" : ($0.title ?? "") } ?? tab.title)   // never an error page's title
        }
        guard !pages.isEmpty else { NSSound.beep(); return }
        askName(title: "Add Bookmarks for \(pages.count == 1 ? "1 Tab" : "\(pages.count) Tabs")",
                message: "They go into a new folder in your bookmarks.", placeholder: "Saved Tabs", button: "Add Bookmarks") { [weak self] name in
            guard let self else { return }
            self.space.bookmarks.addFolder(name)
            for (url, title) in pages { self.space.bookmarks.add(url: url, title: title.isEmpty ? TileIcons.host(url) : title, folder: name) }
        }
    }

    /// Bookmarks › Add Bookmark Folder.
    @objc func addBookmarkFolder(_ sender: Any?) {
        askName(title: "New Bookmark Folder", message: "", placeholder: "Untitled Folder", button: "Add Folder") { [weak self] name in
            self?.space.bookmarks.addFolder(name)
        }
    }

    /// A sheet asking for a name (the placeholder if left empty).
    private func askName(title: String, message: String, placeholder: String, button: String, done: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = UfolioAlert()
        alert.symbol = "pencil"
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // A name a folder already has gets a number ("Saved Tabs 2"): the new bookmarks were poured into the
            // existing folder unasked, and Add Bookmark Folder did nothing at all.
            let base = typed.isEmpty ? placeholder : typed
            let taken = Set((self?.space.bookmarks.folders ?? []).map { $0.lowercased() })
            var name = base, n = 2
            while taken.contains(name.lowercased()) { name = "\(base) \(n)"; n += 1 }
            done(name)
        }
    }

    /// Edit › AutoFill Form (⇧⌘A): offers what fits the box you're typing in, as clicking into it does.
    @objc func autofillForm(_ sender: Any?) {
        guard let webView = frontWebView else { NSSound.beep(); return }
        let ask = """
            (() => { const el = document.activeElement;
              if (!el || !/^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName)) return false;
              el.dispatchEvent(new FocusEvent('focusin', { bubbles: true })); return true; })()
            """
        webView.evaluateJavaScript(ask, in: nil, in: .defaultClient) { result in
            if case .success(let offered) = result, offered as? Bool == true { return }
            NSSound.beep()
        }
    }

    /// Full screen keeps the toolbar showing when you've asked for it (View › Always Show Toolbar).
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        UserDefaults.standard.bool(forKey: MenuFiller.toolbarInFullScreenKey) ? proposed.subtracting(.autoHideToolbar) : proposed
    }
}
