import AppKit
import WebKit

// Boomerang in the window: throwing a tab away until a time you pick, its menus, and bringing it back.

extension BrowserWindowController {
    /// A web page that isn't pinned, in a window that keeps things.
    func canThrow(_ id: TabID) -> Bool {
        guard !isPrivate, let state = tab(id), state.pinnedPage == nil, tabs.glance?.tab != id, let url = pageURL(id) else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// The times to pick from, for one tab.
    func boomerangTimes(for id: TabID) -> [NSMenuItem] {
        var items: [NSMenuItem] = BoomerangTimes.choices(now: Date()).map { choice in
            // The time as the menu opened: an hour from then, not whenever the item is picked.
            ActionMenuItem(title: choice.title) { [weak self] in self?.throwTab(id, until: choice.date) }
        }
        items.append(.separator())
        items.append(ActionMenuItem(title: "Choose a Time…") { [weak self] in self?.chooseBoomerangTime(id) })
        return items
    }

    /// Boomerang ▸ in a tab's right-click menu.
    func boomerangMenuItem(for id: TabID) -> NSMenuItem {
        let item = NSMenuItem(title: "Boomerang", action: nil, keyEquivalent: "")
        item.isEnabled = canThrow(id)
        let sub = NSMenu(title: "Boomerang")
        boomerangTimes(for: id).forEach(sub.addItem)
        item.submenu = sub
        return item
    }

    private func chooseBoomerangTime(_ id: TabID) {
        guard let window, canThrow(id) else { NSSound.beep(); return }
        let alert = UfolioAlert()
        alert.symbol = "arrow.uturn.left"
        alert.messageText = "When Should It Come Back?"
        alert.informativeText = "The tab goes now, and comes back by itself at the time you pick. If Ufolio isn’t open then, it’s there when you next open it."
        alert.addButton(withTitle: "Throw")
        alert.addButton(withTitle: "Cancel")
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinute]
        picker.minDate = Date()
        picker.dateValue = BoomerangTimes.choices(now: Date()).first { $0.title.hasPrefix("Tomorrow") }?.date ?? Date().addingTimeInterval(86_400)
        picker.setAccessibilityLabel("Comes back")
        picker.sizeToFit()
        alert.accessoryView = picker
        alert.window.initialFirstResponder = picker
        alert.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated {
                guard answer == .alertFirstButtonReturn else { return }
                self?.throwTab(id, until: picker.dateValue)
            }
        }
    }

    /// The tab goes, and its page comes back at `due`.
    func throwTab(_ id: TabID, until due: Date) {
        guard canThrow(id) else { NSSound.beep(); return }
        guard let page = webView(for: id) else { finishThrow(id, until: due, scrollY: tab(id)?.scrollY ?? 0); return }
        // How far down you were, asked of the page: one that's hung never answers, so it isn't waited on for long.
        var thrown = false
        let go: (Double) -> Void = { [weak self] y in
            guard !thrown else { return }
            thrown = true
            self?.finishThrow(id, until: due, scrollY: y)
        }
        page.evaluateJavaScript("window.scrollY", in: nil, in: .defaultClient) { go(((try? $0.get()) as? NSNumber)?.doubleValue ?? 0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { go(0) }
    }

    private func finishThrow(_ id: TabID, until due: Date, scrollY: Double) {
        guard canThrow(id), let state = tab(id) else { return }
        let page = webView(for: id)
        guard let url = page.flatMap({ shownURL($0) }) ?? state.url else { return }
        // A page still waking has "" for a title, not nil: the name the tab slept with (it was listed by its site).
        let live = page?.title ?? ""
        let title = page.map(PageError.isShowing) == true ? "" : live.isEmpty ? state.title : live
        guard let item = Boomerang.shared.add(url, title: title, profile: space.id, orbit: state.orbit.raw,
                                               scrollY: keptPlace(id, scrollY), due: due) else {
            notices.show(.feature("boomerang", symbol: "arrow.uturn.left", title: "That tab couldn’t be thrown",
                                  detail: "Ufolio couldn’t save it to the list of Boomerangs, so the tab stays where it is."))
            return
        }
        Boomerang.shared.flush()   // on disk before the tab goes
        // The last tab: your page takes its place, as when you close it, so the window stays. (This tab, not one in another
        // Orbit: Throw Again on that opened an empty tab over the only one here.)
        if visibleTabs.map(\.id) == [id] { _ = openTab(Self.newPage(Prefs.lastTabPage), select: true) }
        closeTabs([id], remembering: false)   // not "recently closed": it's coming back
        notices.show(.feature("boomerang", symbol: "arrow.uturn.left", title: "Back \(BoomerangTimes.said(due))",
                              detail: "“\(MenuFiller.shortened(StartPageModel.named(item.title, or: TileIcons.host(item.url))))” comes back by itself. See what’s away in Window › Boomerang."),
                     buttons: [NoticeButton(title: "Undo", help: "Bring it back now") { [weak self] in
                         // Gone back already (from the menu): nothing to undo.
                         guard let self, Boomerang.shared.items.contains(where: { $0.id == item.id }) else { return }
                         self.catchBoomerang(item, select: true)
                     }])
    }

    /// Its tab, back where it was thrown from: asleep at the end of its Orbit until you go to it, or in front.
    @discardableResult
    func catchBoomerang(_ item: Boomerang.Item, select: Bool) -> TabID {
        let orbit = item.orbit.map(OrbitID.init).flatMap { orbitStore.orbit($0)?.id } ?? currentOrbit
        let last = tabs.visible(in: orbitStore.resolve(orbit)).last?.id
        let id = openTab(item.url, select: false, after: last, asleep: true)
        tabs.update(id) { $0.title = item.title; $0.scrollY = item.scrollY; $0.orbit = orbit }
        reloadTabBar()
        if select { self.select(id) }
        AppDelegate.shared?.saveSession(waiting: true)   // in the saved session before it leaves the list: never in neither
        Boomerang.shared.remove(item.id)
        return id
    }
}

/// Window › Boomerang: the times for the tab in front, then what's away. Filled each time it opens.
@MainActor
final class BoomerangMenuFiller: NSObject, NSMenuDelegate {
    static let shared = BoomerangMenuFiller()

    /// No shortcuts in here. Without saying so, AppKit filled it, icons and all, before every shortcut you typed.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let front = (NSApp.mainWindow?.windowController as? BrowserWindowController) ?? AppDelegate.shared?.frontNormalWindow
        if let front, let id = front.tabs.selectedID, front.canThrow(id) {
            menu.addItem(.sectionHeader(title: "Throw This Tab Until"))
            front.boomerangTimes(for: id).forEach(menu.addItem)
        } else {
            let item = NSMenuItem(title: "Open a Web Page to Throw It", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        // A private window doesn't show what's away in the others.
        let away = front?.isPrivate == true ? [] : Boomerang.shared.items
        guard !away.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Coming Back"))
        for thrown in away.prefix(30) {
            // Made safe as the reminder's is: a title of direction marks read as another site's name.
            let name = StartPageModel.named(thrown.title, or: TileIcons.host(thrown.url))
            let item = NSMenuItem(title: MenuFiller.shortened(name, limit: 44), action: nil, keyEquivalent: "")
            item.subtitle = BoomerangTimes.said(thrown.due)
            item.image = Favicons.shared.icon(for: thrown.url).map { icon in
                let copy = icon.copy() as? NSImage ?? icon
                copy.size = NSSize(width: 16, height: 16)
                return copy
            } ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            item.toolTip = thrown.url.absoluteString
            let sub = NSMenu(title: name)
            sub.autoenablesItems = false
            sub.addItem(ActionMenuItem(title: "Bring Back Now") { DueClock.shared.bringBack([thrown], select: true) })
            sub.addItem(ActionMenuItem(title: "Don’t Bring Back") { Boomerang.shared.remove(thrown.id) })
            item.submenu = sub
            menu.addItem(item)
        }
    }
}
