import AppKit

/// A window's tab folders: named groups of pinned tabs in the current Orbit, as Dia's. They belong to the Orbit, so every
/// window showing it has them.
extension BrowserWindowController {
    func setUpFolders() {
        sidebar.onDropTab = { [weak self] in self?.dropTab($0, on: $1) }
        sidebar.tileNamed = { [weak self] raw in self?.orbitModel.tiles.first { $0.id.raw.uuidString == raw }?.id }
        sidebar.onToggleFolder = { [weak self] id in
            guard let self, let folder = self.orbitStore.folder(id) else { return }
            self.orbitStore.setFolder(id, open: !folder.isOpen)
            self.reloadTabBar()   // now, not once the other windows have heard
        }
        sidebar.onMoveFolder = { [weak self] id, index in
            self?.orbitStore.moveFolder(id, to: index)
            self?.reloadTabBar()
        }
        sidebar.folderMenu = { [weak self] in self?.folderMenu($0, listing: false) }
        tabBar.folderMenu = { [weak self] in self?.folderMenu($0, listing: true) }
    }

    func folder(of id: TabID) -> UUID? {
        tab(id)?.pinnedPage.flatMap(orbitStore.pinnedPage)?.folder.flatMap { orbitStore.folder($0)?.id }
    }

    /// The tabs to go through from the keyboard, and to land on when one closes: not those out of sight in a closed
    /// folder (along the top every folder is a button), but for the one in front.
    var reachableTabs: [TabState] {
        let orbit = shownOrbit
        guard !orbit.folders.isEmpty else { return visibleTabs }
        let closed = Set(orbit.folders.filter { !$0.isOpen || TabLayout.current() != .side }.map(\.id))
        let hidden = Set(orbit.pinned.filter { $0.folder.map(closed.contains) == true }.map(\.id))
        return visibleTabs.filter { $0.id == tabs.selectedID || $0.pinnedPage.map(hidden.contains) != true }
    }

    /// A pinned tab becomes an ordinary one, kept even if its page was never opened.
    func detachPin(_ id: TabID) {
        guard let page = tab(id)?.pinnedPage else { return }
        tabs.update(id) {
            $0.pinnedPage = nil
            // Never opened here: seen now, or Automatically close tabs would take it at once.
            if $0.lastSelected == .distantPast { $0.lastSelected = Date() }
        }
        orbitStore.unpin(page)
    }

    func dropTab(_ id: TabID, on target: SidebarController.DropTarget) {
        switch target {
        case .loose(let index):
            detachPin(id)
            moveShown(id, to: index, among: visibleTabs.filter { $0.pinnedPage == nil }.map(\.id))
        case .folder(let folder, let index): put(id, in: folder, at: index)
        case .tiles: put(id, in: nil, at: Int.max)
        }
        reloadTabBar()
    }

    /// Puts a tab in a folder (nil: among the pinned tiles), pinning it if it wasn't.
    @discardableResult
    func put(_ id: TabID, in folder: UUID?, at index: Int = Int.max) -> Bool {
        guard !isPrivate, let state = tab(id) else { return false }
        let done: Bool
        if let page = state.pinnedPage {
            done = orbitStore.placePinned(page, in: folder, at: index)
        } else if let url = pageURL(id), let page = orbitStore.pin(url, title: pinTitle(id, state), to: state.orbit, folder: folder) {
            tabs.update(id) { $0.pinnedPage = page.id }
            if index != Int.max { orbitStore.placePinned(page.id, in: folder, at: index) }
            done = true
        } else { done = false }
        if !done { NSSound.beep() }
        reloadTabBar()
        return done
    }

    /// Asks for a name, makes the folder and puts the tab in it (nil: empty).
    func newFolder(with id: TabID?) {
        guard !isPrivate else { NSSound.beep(); return }
        let orbit = shownOrbit
        guard orbit.folders.count < OrbitStore.folderLimit else {
            let alert = UfolioAlert()
            alert.symbol = "folder.fill"
            alert.messageText = "You have \(OrbitStore.folderLimit) folders here already"
            alert.informativeText = "Delete one to make room for another."
            if let window { alert.beginSheetModal(for: window) } else { _ = alert.runModal() }
            return
        }
        askFolderName(title: "New Folder", button: "Create") { [weak self] name in
            guard let self, let folder = self.orbitStore.addFolder(name: name, to: orbit.id) else { return }
            if let id, self.tab(id) != nil { self.put(id, in: folder.id) } else { self.reloadTabBar() }
        }
    }

    private func askFolderName(title: String, button: String, initial: String = "", done: @escaping (String) -> Void) {
        OrbitLook.askName(title: title, button: button, initial: initial, placeholder: initial.isEmpty ? "Folder" : initial,
                          symbol: "folder.fill", detail: "A folder keeps pinned tabs together, ready whenever you need them.", in: window, done: done)
    }

    @objc func newTabFolder(_ sender: Any?) {
        // With the tab in front, if it's a page in no folder yet.
        let front = tabs.selectedID.flatMap { pageURL($0) != nil && folder(of: $0) == nil ? $0 : nil }
        newFolder(with: front)
    }
    @objc func togglePinTab(_ sender: Any?) { if let id = tabs.selectedID { togglePin(id) } }

    /// `listing`: its tabs first (along the top, where they show only here).
    func folderMenu(_ id: UUID, listing: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let folder = orbitStore.folder(id) else { return menu }
        let pages = Set(shownOrbit.pages(in: id).map(\.id))
        let inside = visibleTabs.filter { $0.pinnedPage.map(pages.contains) == true }
        func add(_ title: String, enabled: Bool = true, _ run: @escaping () -> Void) {
            let item = ActionMenuItem(title: title, run: run)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        if listing {
            for tab in inside {
                let item = ActionMenuItem(title: MenuFiller.shortened(StartPageModel.named(tab.title, or: tab.url?.host ?? "Tab"))) { [weak self] in self?.clickedTab(tab.id) }
                item.state = tab.id == tabs.selectedID ? .on : .off
                if let icon = (Favicons.shared.icon(for: tab.url) ?? tab.url.flatMap(TileIcons.shared.icon(for:)) ?? Favicons.placeholder)?.copy() as? NSImage {
                    icon.size = NSSize(width: 16, height: 16)
                    item.image = icon
                }
                menu.addItem(item)
            }
            if inside.isEmpty { add("No tabs yet", enabled: false) {} }
            menu.addItem(.separator())
        }
        let front = tabs.selectedID
        add("Add Current Tab", enabled: front.map { pageURL($0) != nil && self.folder(of: $0) != id } ?? false) { [weak self] in
            if let front { self?.put(front, in: id) }
        }
        add("Rename…") { [weak self] in
            self?.askFolderName(title: "Rename “\(folder.name)”", button: "Rename", initial: folder.name) { name in
                self?.orbitStore.renameFolder(id, to: name)
                self?.reloadTabBar()
            }
        }
        menu.addItem(.separator())
        add("Ungroup", enabled: !inside.isEmpty) { [weak self] in self?.ungroup(id) }
        add(inside.isEmpty ? "Delete Folder" : "Delete Folder…") { [weak self] in self?.deleteFolder(id) }
        return menu
    }

    /// The folder goes; its tabs stay, as ordinary ones.
    private func ungroup(_ id: UUID) {
        let pages = Set(shownOrbit.pages(in: id).map(\.id))
        for tab in visibleTabs where tab.pinnedPage.map(pages.contains) == true { detachPin(tab.id) }
        orbitStore.removeFolder(id)
        reloadTabBar()
    }

    private func deleteFolder(_ id: UUID) {
        guard let folder = orbitStore.folder(id) else { return }
        let count = shownOrbit.pages(in: id).count
        let delete = { [weak self] in
            guard let self else { return }
            let pages = Set(self.shownOrbit.pages(in: id).map(\.id))
            let inside = self.visibleTabs.filter { $0.pinnedPage.map(pages.contains) == true }.map(\.id)
            // Its tabs are the only ones here: your page opens first, or closing them closed the whole window.
            if !inside.isEmpty, inside.count == self.visibleTabs.count { _ = self.openTab(Self.newPage(Prefs.lastTabPage), select: true) }
            self.orbitStore.removeFolder(id)   // first, or closing them would put them back, pinned
            self.closeTabs(inside)
            self.reloadTabBar()
        }
        guard count > 0 else { delete(); return }
        let alert = UfolioAlert()
        alert.symbol = "trash.fill"
        alert.messageText = "Delete “\(folder.name)”?"
        alert.informativeText = count == 1 ? "The tab in it closes too." : "The \(count) tabs in it close too."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let run = { (answer: NSApplication.ModalResponse) in if answer == .alertFirstButtonReturn { delete() } }
        if let window { alert.beginSheetModal(for: window) { answer in MainActor.assumeIsolated { run(answer) } } } else { run(alert.runModal()) }
    }

    /// The tab menu's folder item: the Orbit's folders, then a new one.
    func folderItems(for id: TabID) -> [NSMenuItem] {
        let hasPage = pageURL(id) != nil || tab(id)?.pinnedPage != nil
        let here = folder(of: id)
        var items: [NSMenuItem] = []
        let item = NSMenuItem(title: here == nil ? "Add to Folder" : "Move to Folder", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: item.title)
        sub.autoenablesItems = false
        for folder in shownOrbit.folders where folder.id != here {
            let choice = ActionMenuItem(title: folder.name) { [weak self] in self?.put(id, in: folder.id) }
            choice.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            sub.addItem(choice)
        }
        if !sub.items.isEmpty { sub.addItem(.separator()) }
        sub.addItem(ActionMenuItem(title: "New Folder…") { [weak self] in self?.newFolder(with: id) })
        item.submenu = sub
        item.isEnabled = hasPage
        items.append(item)
        if here != nil { items.append(ActionMenuItem(title: "Move Out of Folder") { [weak self] in self?.put(id, in: nil) }) }
        return items
    }
}
