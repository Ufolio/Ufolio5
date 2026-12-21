import AppKit
import Combine
import SwiftUI

/// A window's Orbits: which one it shows, switching, pinned tabs, and the menus for them.
extension BrowserWindowController {
    /// The Orbit a new window opens on: the one you used last in this profile.
    private var lastOrbitKey: String { "orbits.last.\(space.id.uuidString)" }

    var shownOrbit: Orbit { orbitStore.resolve(currentOrbit) }
    /// The tabs this window shows: the current Orbit's, its pinned tabs first.
    var visibleTabs: [TabState] { tabs.visible(in: shownOrbit) }

    func tab(_ id: TabID) -> TabState? { tabs.tabs.first { $0.id == id } }

    /// The Orbit you were last in (a spare window was built before you may have changed it).
    func showSavedOrbit() {
        guard !isPrivate else { return }
        let last = UserDefaults.standard.string(forKey: lastOrbitKey).flatMap(UUID.init(uuidString:)).map(OrbitID.init)
        let orbit = orbitStore.resolve(last).id
        guard orbit != currentOrbit else { return }
        currentOrbit = orbit
        if orbitWatch != nil { refreshOrbitUI() }   // already set up
    }
    func makePinnedTabs() { tabs.ensurePinned(shownOrbit, now: Date()) }

    func setUpOrbits() {
        showSavedOrbit()
        orbitModel.onSelectTab = { [weak self] in self?.clickedTab($0) }
        orbitModel.onMovePinned = { [weak self] id, index in
            guard let self, let page = self.tab(id)?.pinnedPage else { return }
            self.orbitStore.movePinned(page, to: index)   // every window showing this Orbit follows
            self.reloadTabBar()
        }
        orbitModel.menuForTab = { [weak self] in self?.tabMenu($0) }
        orbitModel.onSelectOrbit = { [weak self] in self?.switchOrbit(to: $0) }
        orbitModel.onNewOrbit = { [weak self] in self?.newOrbit(nil) }
        orbitModel.menuForOrbit = { [weak self] in self?.orbitMenu($0) }
        sidebar.onSwipeOrbit = { [weak self] offset in   // silent with one Orbit (no beep for a stray swipe)
            guard let self, orbitStore.inUse else { return }
            switchOrbit(to: orbitStore.neighbour(of: currentOrbit, offset: offset))
        }
        // Another window (or Settings) changed the Orbits: catch up once the change has landed.
        orbitWatch = orbitStore.$orbits.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.orbitsChanged() }
        }
        refreshOrbitUI()
    }

    private func orbitsChanged() {
        if isSpare { showSavedOrbit(); refreshOrbitUI(); return }   // no tabs to move, and none to open yet
        let known = Set(orbitStore.orbits.map(\.id))
        for orphan in Set(tabs.tabs.map(\.orbit)).subtracting(known) {
            dropPlaceholders(in: orphan)   // Undo of an Arc import goes this way too, not through OrbitActions
            tabs.moveTabs(from: orphan, to: orbitStore.orbits[0].id)
        }
        if !known.contains(currentOrbit) {
            // Its tabs moved on (to the Orbit after it): the window goes with them.
            let heir = tabs.selectedID.flatMap { id in tabs.tabs.first { $0.id == id }?.orbit }
            switchOrbit(to: heir.flatMap { known.contains($0) ? $0 : nil } ?? orbitStore.orbits[0].id, force: true)
            return
        }
        tabs.ensurePinned(shownOrbit, now: Date())
        reloadTabBar()
        refreshOrbitUI()
    }

    /// An Orbit's pinned tabs never opened in this window are only placeholders: they go with it, rather than arriving in
    /// the next Orbit as ordinary tabs (the same set in every window that had ever shown it).
    func dropPlaceholders(in orbit: OrbitID) {
        let placeholders = tabs.tabs.filter {
            $0.orbit == orbit && $0.pinnedPage != nil && $0.lastSelected == .distantPast
                && $0.id != tabs.selectedID && tabs.split?.partner(of: $0.id) == nil
        }.map(\.id)
        if !placeholders.isEmpty, placeholders.count < tabs.tabs.count { closeTabs(placeholders, remembering: false) }
    }

    /// Selecting a tab in another Orbit shows that Orbit (without picking a tab for it).
    func showOrbit(of id: TabID) {
        guard let orbit = tab(id)?.orbit, orbit != currentOrbit, orbitStore.orbit(orbit) != nil else { return }
        currentOrbit = orbit
        if !isPrivate { UserDefaults.standard.set(orbit.raw.uuidString, forKey: lastOrbitKey) }
        tabs.ensurePinned(shownOrbit, now: Date())
        refreshOrbitUI()
    }

    /// Shows another Orbit's tabs: the one you last had in front there, or a new tab.
    func switchOrbit(to id: OrbitID, force: Bool = false) {
        guard (id != currentOrbit || force), orbitStore.orbit(id) != nil else { return }
        currentOrbit = id
        if !isPrivate { UserDefaults.standard.set(id.raw.uuidString, forKey: lastOrbitKey) }
        tabs.ensurePinned(shownOrbit, now: Date())
        if let last = tabs.lastSelected(in: id), let state = tab(last), state.lastSelected > .distantPast {
            select(last)
        } else {
            openTab(nil, select: true)
        }
        refreshOrbitUI()
    }

    /// A tab dragged to `index` in the list the tab bar or sidebar shows (one Orbit's tabs), put
    /// in the matching place in the window's whole list.
    func moveShown(_ id: TabID, to index: Int, among shown: [TabID]) {
        let others = shown.filter { $0 != id }
        let rest = tabs.tabs.map(\.id).filter { $0 != id }
        let target: Int
        if index < others.count, let at = rest.firstIndex(of: others[index]) { target = at }
        else if let last = others.last, let at = rest.firstIndex(of: last) { target = at + 1 }
        else { return }
        tabs.move(id, to: target)
        reloadTabBar()
    }

    /// The sidebar's row of Orbits and the toolbar's Orbit button (with tabs along the top).
    func refreshOrbitUI() {
        let orbits = isPrivate ? [] : orbitStore.orbits
        if orbitModel.orbits != orbits { withMotion { self.orbitModel.orbits = orbits } }
        if orbitModel.current != currentOrbit { orbitModel.current = currentOrbit }
        updateOrbitItem()
    }

    private func withMotion(_ change: @escaping () -> Void) {
        if let animation = Motion.smooth { withAnimation(animation, change) } else { change() }
    }

    /// The pinned tiles at the top of the sidebar.
    func updatePinnedTiles(_ pinned: [TabState]) {
        let tiles = pinned.map { OrbitSidebarModel.Tile(id: $0.id, title: $0.title, url: $0.url, asleep: $0.isSuspended, capture: $0.capture) }
        if orbitModel.tiles != tiles { orbitModel.tiles = tiles }
        if orbitModel.selected != tabs.selectedID { orbitModel.selected = tabs.selectedID }
    }

    func updateOrbitItem() {
        guard let item = orbitItem else { return }
        let shown = orbitStore.inUse && !isPrivate && TabLayout.current() != .side
        let orbit = shownOrbit
        let signature = shown ? "\(orbit.id.raw)|\(orbit.name)|\(orbit.icon)|\(orbit.colour)|" + orbitStore.orbits.map { "\($0.id.raw)\($0.name)\($0.icon)\($0.colour)" }.joined() : "off"
        guard signature != orbitSignature else { return }
        orbitSignature = signature
        item.isHidden = !shown
        guard shown else { return }
        item.title = orbit.name
        item.label = "Orbit"
        item.toolTip = "\(orbit.name) Orbit"
        item.image = OrbitLook.image(orbit)
    }

    /// The Orbit button's menu, gliding out of the button (GlideMenu), made as it opens.
    @objc func showOrbitMenu(_ sender: Any?) {
        guard let item = sender as? NSToolbarItem else { return }
        let menu = NSMenu(title: "Orbits")
        OrbitLook.menuItems(orbitStore, current: currentOrbit).forEach(menu.addItem)
        showToolbarMenu(menu, for: item)
    }

    // MARK: Menu commands (Window › Orbits, the toolbar, the sidebar)

    @objc func selectOrbit(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? UUID else { return }
        switchOrbit(to: OrbitID(raw))
    }
    @objc func nextOrbit(_ sender: Any?) {
        guard orbitStore.inUse else { NSSound.beep(); return }
        switchOrbit(to: orbitStore.neighbour(of: currentOrbit, offset: 1))
    }
    @objc func previousOrbit(_ sender: Any?) {
        guard orbitStore.inUse else { NSSound.beep(); return }
        switchOrbit(to: orbitStore.neighbour(of: currentOrbit, offset: -1))
    }

    /// Window › Orbits › New Orbit… (⌃⌘N): named, then shown straight away.
    @objc func newOrbit(_ sender: Any?) {
        guard !isPrivate else { NSSound.beep(); return }
        guard orbitStore.orbits.count < OrbitStore.limit else {
            let alert = UfolioAlert()
            alert.symbol = "circle.grid.2x2.fill"
            alert.messageText = "You have \(OrbitStore.limit) Orbits already"
            alert.informativeText = "Delete one in Settings › Tabs to make room for another."
            if let window { alert.beginSheetModal(for: window) } else { _ = alert.runModal() }
            return
        }
        // The name an empty field gets, worked out as the store does: with "Orbit 3" taken, the field offered "Orbit 3"
        // and the Orbit made was called "Orbit 4".
        var number = orbitStore.orbits.count + 1
        while orbitStore.orbits.contains(where: { $0.name == "Orbit \(number)" }) { number += 1 }
        OrbitLook.askName(title: "New Orbit", button: "Create", placeholder: "Orbit \(number)", in: window) { [weak self] name in
            guard let self, let orbit = self.orbitStore.add(name: name) else { return }
            self.switchOrbit(to: orbit.id)
        }
    }

    @objc func editOrbits(_ sender: Any?) { SettingsWindow.show(.tabs) }

    /// An Orbit's right-click menu in the sidebar.
    func orbitMenu(_ id: OrbitID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false   // its own enabled states (AppKit turned the greyed-out items back on)
        let name = orbitStore.orbit(id)?.name ?? "Orbit"
        menu.addItem(ActionMenuItem(title: "Rename…") { [weak self] in
            guard let self else { return }
            OrbitLook.askName(title: "Rename “\(name)”", button: "Rename", initial: name, placeholder: name, in: self.window) { self.orbitStore.rename(id, to: $0) }
        })
        menu.addItem(ActionMenuItem(title: "Edit Orbits…") { SettingsWindow.show(.tabs) })
        menu.addItem(.separator())
        let delete = ActionMenuItem(title: "Delete Orbit…") { [weak self] in self?.confirmDeleteOrbit(id) }
        delete.isEnabled = orbitStore.inUse
        menu.addItem(delete)
        return menu
    }

    /// A pinned page's name: never the title of Ufolio's "can't open this page", nor blank (its tile and tooltip were).
    func pinTitle(_ id: TabID, _ state: TabState) -> String {
        let live = webView(for: id).flatMap { PageError.isShowing($0) ? "" : $0.title } ?? state.title
        return live.isEmpty ? (pageURL(id).map(TileIcons.host) ?? "") : live
    }

    func confirmDeleteOrbit(_ id: OrbitID) {
        guard let orbit = orbitStore.orbit(id), orbitStore.inUse else { return }
        guard let heir = orbitStore.heir(of: id) else { return }
        let target = orbitStore.resolve(heir)
        let alert = UfolioAlert()
        alert.symbol = "trash.fill"
        alert.messageText = "Delete “\(orbit.name)”?"
        alert.informativeText = "Its open tabs move to “\(target.name)”, and its pinned tabs are unpinned."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let run = { [weak self] (answer: NSApplication.ModalResponse) in
            guard answer == .alertFirstButtonReturn, let self else { return }
            OrbitActions.delete(id, in: self.space, store: self.orbitStore)
        }
        if let window { alert.beginSheetModal(for: window) { answer in MainActor.assumeIsolated { run(answer) } } } else { run(alert.runModal()) }
    }

    // MARK: Pinned tabs

    /// Pins a tab to its Orbit (its page becomes the pinned page), or unpins it.
    func togglePin(_ id: TabID) {
        guard let state = tab(id) else { return }
        if state.pinnedPage != nil {
            detachPin(id)
        } else {
            guard let url = pageURL(id), let page = orbitStore.pin(url, title: pinTitle(id, state), to: state.orbit) else {
                NSSound.beep(); return
            }
            tabs.update(id) { $0.pinnedPage = page.id }
        }
        reloadTabBar()
    }

    /// Closing a pinned tab: it goes back to its pinned page and to sleep, and stays pinned.
    func unloadPinned(_ id: TabID) {
        guard let pageID = tab(id)?.pinnedPage, let page = orbitStore.pinnedPage(pageID) else { closeTab(id); return }
        leaveSplit(id)
        if let g = tabs.glance, g.over == id { closeTabs([g.tab]) }   // the page floating over it goes too, as when a tab closes
        if tabs.selectedID == id {
            let others = visibleTabs.filter { $0.pinnedPage == nil }.map(\.id)
            if let next = others.max(by: { (tab($0)?.lastSelected ?? .distantPast) < (tab($1)?.lastSelected ?? .distantPast) }) {
                select(next)
            } else {
                openTab(nil, select: true)
            }
        }
        forgetTab(id)
        tabs.update(id) {
            $0.url = page.url; $0.title = page.title; $0.scrollY = 0
            $0.isSuspended = true; $0.lastSelected = .distantPast
        }
        refreshTabUI(id)
        ForgetOnClose.noteChange()   // its page is closed, though the tab stays (the site it was on was never forgotten)
    }

    /// Back to Pinned Page: the pinned tab returns to its home page.
    func backToPinnedPage(_ id: TabID) {
        guard let pageID = tab(id)?.pinnedPage, let page = orbitStore.pinnedPage(pageID) else { return }
        if let webView = webView(for: id) { userLoad(webView, page.url) }
        else {
            tabs.update(id) { $0.url = page.url; $0.title = page.title; $0.scrollY = 0 }
            dropSleptHistory(of: id)   // or it woke on the page it had left, not its home page
            refreshTabUI(id)   // asleep: its tile showed the old page's title and icon
        }
    }

    /// Moves a tab into another Orbit (the window shows the next tab here, or a new one).
    func moveTab(_ id: TabID, to orbit: OrbitID) {
        guard let state = tab(id), state.orbit != orbit, state.pinnedPage == nil else { return }
        leaveSplit(id)
        // The page floating over it goes along.
        let moving = [id] + (tabs.glance.flatMap { $0.over == id ? [$0.tab] : nil } ?? [])
        if tabs.selectedID == id {
            if let next = TabList.neighbour(of: id, in: reachableTabs.map(\.id), closing: [id]) {
                select(next)
            } else {
                for tab in moving { tabs.update(tab) { $0.orbit = orbit } }
                openTab(nil, select: true)
                return
            }
        }
        for tab in moving { tabs.update(tab) { $0.orbit = orbit } }
        reloadTabBar()
    }

    /// The Orbit items in a tab's right-click menu: Pin/Unpin, Back to Pinned Page, Move to Orbit.
    func orbitItems(for id: TabID) -> [NSMenuItem] {
        guard !isPrivate, let state = tab(id) else { return [] }
        var items: [NSMenuItem] = []
        let pin = ActionMenuItem(title: state.pinnedPage == nil ? "Pin Tab" : "Unpin Tab") { [weak self] in self?.togglePin(id) }
        pin.isEnabled = state.pinnedPage != nil || pageURL(id) != nil
        items.append(pin)
        if let pageID = state.pinnedPage, let page = orbitStore.pinnedPage(pageID) {
            let back = ActionMenuItem(title: "Back to Pinned Page") { [weak self] in self?.backToPinnedPage(id) }
            back.isEnabled = !PageRules.same(pageURL(id) ?? page.url, page.url)
            items.append(back)
            let use = ActionMenuItem(title: "Pin This Page Instead") { [weak self] in
                guard let self, let url = self.pageURL(id), let state = self.tab(id) else { return }
                self.orbitStore.setPinned(pageID, url: url, title: self.pinTitle(id, state))
            }
            use.isEnabled = back.isEnabled
            items.append(use)
        }
        items += folderItems(for: id)
        if orbitStore.inUse, state.pinnedPage == nil {
            let move = NSMenuItem(title: "Move to Orbit", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Move to Orbit")
            for orbit in orbitStore.orbits where orbit.id != state.orbit {
                let item = ActionMenuItem(title: orbit.name) { [weak self] in self?.moveTab(id, to: orbit.id) }
                item.image = OrbitLook.image(orbit)
                sub.addItem(item)
            }
            move.submenu = sub
            items.append(move)
        }
        return items
    }

    // MARK: Arc

    /// File › Import from Arc…
    @objc func importFromArc(_ sender: Any?) {
        guard !isPrivate else { NSSound.beep(); return }
        let message = ArcImporter.run(space: space, undo: window?.undoManager)
        let alert = UfolioAlert()
        alert.messageText = message.title
        alert.informativeText = message.detail
        if let window { alert.beginSheetModal(for: window) } else { _ = alert.runModal() }
    }
}

/// Changes to Orbits that every window of the profile must follow at once.
@MainActor
enum OrbitActions {
    /// Deletes an Orbit; its tabs, in every window of the profile, move to the next one.
    static func delete(_ id: OrbitID, in space: ProfileSpace, store: OrbitStore) {
        guard let target = store.delete(id) else { return }
        for window in AppDelegate.shared?.allWindows ?? [] where window.space === space && !window.isPrivate {
            window.dropPlaceholders(in: id)
            window.tabs.moveTabs(from: id, to: target)
        }
    }
}

/// Brings Arc's Spaces, pinned tabs, folders and Favourites over, as one step Undo takes back.
@MainActor
enum ArcImporter {
    struct Message { var title: String; var detail: String }

    static func run(space: ProfileSpace, undo: UndoManager?) -> Message {
        guard let data = try? Data(contentsOf: ArcSidebar.file) else {
            return Message(title: "Arc isn’t on this Mac", detail: "Ufolio couldn’t find Arc’s sidebar. If Arc is installed, open it once, then try again.")
        }
        guard let arc = ArcSidebar.read(data) else {
            return Message(title: "Ufolio couldn’t read Arc’s sidebar", detail: "Arc may have changed how it saves its sidebar. Your bookmarks and Orbits are unchanged.")
        }
        let bookmarks = space.bookmarks.snapshot, orbits = space.orbits.snapshot
        let summary = arc.apply(to: space.orbits, bookmarks: space.bookmarks)
        if !summary.isEmpty { register(space: space, bookmarks: bookmarks, orbits: orbits, undo: undo) }
        return Message(title: summary.isEmpty ? "Nothing new from Arc" : "Imported from Arc", detail: summary.message)
    }

    /// Undo takes out what came from Arc, and nothing you've added, pinned or deleted since (the whole lists were put
    /// back as they were, and those changes were lost); Redo brings the import back.
    private static func register(space: ProfileSpace, bookmarks: BookmarkStore.Snapshot, orbits: [Orbit], undo: UndoManager?) {
        // Weakly: the undo manager kept itself alive through its own Undo action.
        let marksAfter = space.bookmarks.snapshot, orbitsAfter = space.orbits.snapshot
        undo?.registerUndo(withTarget: space) { [weak undo] space in
            MainActor.assumeIsolated {
                let nowMarks = space.bookmarks.snapshot, nowOrbits = space.orbits.snapshot
                space.bookmarks.restore(UndoMerge.bookmarks(before: bookmarks, after: marksAfter, now: nowMarks))
                space.orbits.restore(UndoMerge.orbits(before: orbits, after: orbitsAfter, now: nowOrbits))
                register(space: space, bookmarks: nowMarks, orbits: nowOrbits, undo: undo)
            }
        }
        undo?.setActionName("Import from Arc")
    }
}
