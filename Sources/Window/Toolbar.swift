import AppKit
import SwiftUI
import Combine
import CoreImage

extension NSToolbarItem.Identifier {
    static let backForward = Self("backForward")
    static let address = Self("address")
    static let extensions = Self("extensions")
    static let shield = Self("shield")
    static let newTab = Self("newTab")
    static let home = Self("home")
    /// The ⋯ button: a menu of Ufolio's features (it took the Share button's place; Share is in it).
    static let more = Self("more")
    static let downloads = Self("downloads")
    /// The window's profile, when Profiles is on: its icon and name, with a menu of new windows.
    static let profile = Self("profile")
    /// The window's Orbit, with tabs along the top and more than one Orbit: a menu of Orbits.
    static let orbit = Self("orbit")
    /// Show or hide the tabs sidebar, and the divider the items after it line up with.
    static let tabSidebar = Self("tabSidebar")
    static let tabSidebarSeparator = Self("tabSidebarSeparator")
    static let library = Self("library")
}

/// Safari's toolbar, from standard items only, so macOS 26 draws it in Liquid Glass.
extension BrowserWindowController: NSToolbarDelegate {
    func installToolbar() {
        // Its own name: macOS keeps toolbars of the same name in step across windows, so moving the
        // address field into one window's sidebar (Vertical) took it out of every other window too.
        let toolbar = NSToolbar(identifier: "BrowserToolbar-\(UUID().uuidString)")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.address]
        window?.toolbar = toolbar

        addressField.bezelStyle = .roundedBezel
        addressField.lineBreakMode = .byTruncatingTail
        addressField.usesSingleLineMode = true
        addressField.cell?.isScrollable = true
        addressField.focusRingType = .default
        addressField.target = self
        addressField.action = #selector(addressEntered(_:))
        addressField.delegate = self
        suggestions.onPick = { [weak self] in self?.go(to: $0) }
        suggestions.onPreload = { [weak self] url in
            guard let self else { return }
            if let url { self.preloadAhead(url) } else { self.headStart.discard() }
        }
        addressField.setAccessibilityLabel("Address and search")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Force Field on its own, then a space starts the next group. (Sync is in Settings, not here.)
        // Home on its own after Back and Forward (a space between, so it's a circle of its own, not part of their capsule).
        [.profile, .orbit, .backForward, .space, .home, .flexibleSpace, .address, .flexibleSpace, .shield, .space, .extensions, .downloads, .newTab, .more]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.tabSidebar, .library, .tabSidebarSeparator]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .tabSidebar:
            let item = symbolItem(id.rawValue, "sidebar.left", "Sidebar", #selector(toggleTabSidebar(_:)))
            item.toolTip = "Show or hide the sidebar"
            item.isNavigational = true   // at the leading edge, before Back and Forward, as the system's own
            return item
        case .library:
            let item = symbolItem(id.rawValue, "book", "History and Bookmarks", #selector(toggleSidebarLibrary(_:)))
            item.toolTip = "Show history and bookmarks"
            item.isNavigational = true
            return item
        case .tabSidebarSeparator:
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split.splitView, dividerIndex: 0)
        case .backForward:
            let back = symbolItem("backItem", "chevron.backward", "Back", #selector(goBack(_:)))
            let forward = symbolItem("forwardItem", "chevron.forward", "Forward", #selector(goForward(_:)))
            let group = NSToolbarItemGroup(itemIdentifier: id)
            group.subitems = [back, forward]
            group.label = "Back/Forward"
            // Not "navigational": those are drawn first, ahead of the sidebar's divider. Placed after it,
            // Back and Forward follow the sidebar's edge in Vertical layout, as Safari's do.
            backForward = group
            return group
        case .address:
            let item = NSToolbarItem(itemIdentifier: id)
            // macOS 26: the field sits in a glass capsule the height of the toolbar's other
            // buttons, as Safari's does. macOS 15: the standard rounded field.
            var shape: NSView = addressField
            // macOS 15: the standard field again (it may be back from the sidebar, made plain there).
            addressField.isBezeled = true
            addressField.drawsBackground = true
            addressField.focusRingType = .default
            addressField.capsuleDrawsFocus = false
            addressField.translatesAutoresizingMaskIntoConstraints = true
            addressField.onEditingChange = { _ in }
            if #available(macOS 26.0, *) {
                addressField.isBezeled = false
                addressField.drawsBackground = false
                addressField.translatesAutoresizingMaskIntoConstraints = false
                addressField.focusRingType = .none   // no ring: the caret and selection show where you are
                addressField.capsuleDrawsFocus = true
                let holder = NSView()
                holder.addSubview(addressField)
                securityIcon.removeFromSuperview()
                holder.addSubview(securityIcon)
                securityIcon.translatesAutoresizingMaskIntoConstraints = false
                addressField.onEditingChange = { [weak self] _ in self?.updateReloadButton() }
                reloadButton.removeFromSuperview()
                reloadButton.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(reloadButton)
                starButton.removeFromSuperview()
                starButton.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(starButton)
                captureCapsule.removeFromSuperview()
                holder.addSubview(captureCapsule)
                let glass = NSGlassEffectView()
                glass.contentView = holder
                glass.cornerRadius = Design.Radius.control(Design.Size.addressHeight)
                NSLayoutConstraint.activate([
                    securityIcon.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 14),
                    securityIcon.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    securityIcon.widthAnchor.constraint(equalToConstant: 14),
                    addressField.leadingAnchor.constraint(equalTo: securityIcon.trailingAnchor, constant: 6),
                    addressField.trailingAnchor.constraint(equalTo: captureCapsule.leadingAnchor, constant: -4),
                    captureCapsule.trailingAnchor.constraint(equalTo: starButton.leadingAnchor, constant: -2),
                    starButton.trailingAnchor.constraint(equalTo: reloadButton.leadingAnchor),
                    starButton.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    starButton.widthAnchor.constraint(equalToConstant: 24),
                    starButton.heightAnchor.constraint(equalToConstant: 24),
                    captureCapsule.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    reloadButton.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -Design.Space.s),
                    reloadButton.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    reloadButton.widthAnchor.constraint(equalToConstant: 24),
                    reloadButton.heightAnchor.constraint(equalTo: reloadButton.widthAnchor),
                    addressField.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    glass.heightAnchor.constraint(equalToConstant: Design.Size.addressHeight),
                ])
                shape = glass
            } else {
                // macOS 15: the field with the camera and microphone capsule after it.
                let holder = NSView()
                addressField.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(addressField)
                captureCapsule.removeFromSuperview()
                holder.addSubview(captureCapsule)
                starButton.removeFromSuperview()
                starButton.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(starButton)
                NSLayoutConstraint.activate([
                    addressField.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                    addressField.topAnchor.constraint(equalTo: holder.topAnchor),
                    addressField.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                    addressField.trailingAnchor.constraint(equalTo: captureCapsule.leadingAnchor, constant: -4),
                    captureCapsule.trailingAnchor.constraint(equalTo: starButton.leadingAnchor, constant: -2),
                    starButton.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                    starButton.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    starButton.widthAnchor.constraint(equalToConstant: 24),
                    starButton.heightAnchor.constraint(equalToConstant: 24),
                    captureCapsule.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                ])
                shape = holder
            }
            suggestions.anchor = shape
            item.view = shape
            item.label = "Address"
            item.visibilityPriority = .high
            shape.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
            shape.widthAnchor.constraint(lessThanOrEqualToConstant: 720).isActive = true
            let preferred = shape.widthAnchor.constraint(equalToConstant: 560)
            preferred.priority = .defaultLow
            preferred.isActive = true
            return item
        case .shield:
            return symbolItem(id.rawValue, "shield.lefthalf.filled", "Force Field", #selector(showForceField(_:)))
        case .extensions:
            let item = NSToolbarItem(itemIdentifier: id)
            let button = NSButton(image: NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: "Extensions")!,
                                  target: self, action: #selector(showExtensionsMenu(_:)))
            button.bezelStyle = .toolbar
            item.view = button
            item.label = "Extensions"
            item.toolTip = "Extensions"
            extensionsButtonView = button
            // Shown once you have an extension (straight away when you add your first). Never in a private or
            // other-profile window: extensions don't run there, and its menu ran them on the Personal window's tab.
            let personal = isPersonalWindow
            item.isHidden = !personal || ExtensionStore.shared.installed.isEmpty
            extensionsWatch = ExtensionStore.shared.$installed.receive(on: DispatchQueue.main)
                .sink { [weak item] list in item?.isHidden = !personal || list.isEmpty }
            return item
        case .profile:
            // Its menu glides out of the button (GlideMenu), as ⋯ does.
            let item = NSToolbarItem(itemIdentifier: id)
            item.isBordered = true
            item.target = self
            item.action = #selector(showProfileMenu(_:))
            profileItem = item
            profileSignature = ""
            updateProfileItem()
            return item
        case .orbit:
            let item = NSToolbarItem(itemIdentifier: id)
            item.isBordered = true
            item.target = self
            item.action = #selector(showOrbitMenu(_:))
            item.isHidden = true
            orbitItem = item
            orbitSignature = ""
            updateOrbitItem()
            return item
        case .downloads:
            let item = NSToolbarItem(itemIdentifier: id)
            let data = websiteData
            let button = DownloadsButton(data: data)
            button.target = self
            button.action = #selector(showDownloads(_:))
            item.view = button
            item.label = "Downloads"
            item.toolTip = "Downloads"
            // Appears with your first download, as Safari's; gone again when the list is cleared.
            item.isHidden = !DownloadCenter.shared.items.contains { $0.belongs(to: data) }
            downloadsWatch = DownloadCenter.shared.$items.receive(on: DispatchQueue.main)
                .sink { [weak item] list in item?.isHidden = !list.contains { $0.belongs(to: data) } }
            return item
        case .newTab:
            return symbolItem(id.rawValue, "plus", "New Tab", #selector(newTab(_:)))
        case .home:
            // The start page, as Bookmarks › Show Start Page: this tab if it's already empty, otherwise a new one, so
            // the page you're on stays where it is.
            let item = symbolItem(id.rawValue, "house", "Home", #selector(showStartPage(_:)))
            item.toolTip = "Show the start page"
            return item
        case .more:
            return makeMoreItem()
        default:
            return nil
        }
    }

    /// The address field for the top of the sidebar (tabs down the side): the same as the
    /// toolbar's, padlock first, in the same glass capsule (the system's field fill on macOS 15).
    func makeSidebarAddress() -> NSView {
        addressField.removeFromSuperview()
        let glass = Self.addressCapsule()
        let holder = NSView()
        reloadButton.removeFromSuperview()
        securityIcon.removeFromSuperview()
        captureCapsule.removeFromSuperview()   // the camera and microphone, as in the toolbar's
        starButton.removeFromSuperview()
        for v in [securityIcon, addressField, captureCapsule, starButton, reloadButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(v)
        }
        // Plain text in the capsule on every macOS (15's bezel drew a second border inside it).
        addressField.isBezeled = false
        addressField.drawsBackground = false
        addressField.focusRingType = .none
        addressField.capsuleDrawsFocus = true
        addressField.onEditingChange = { [weak self] _ in self?.updateReloadButton() }
        NSLayoutConstraint.activate([
            securityIcon.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 14),
            securityIcon.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            securityIcon.widthAnchor.constraint(equalToConstant: 14),
            addressField.leadingAnchor.constraint(equalTo: securityIcon.trailingAnchor, constant: 6),
            addressField.trailingAnchor.constraint(equalTo: captureCapsule.leadingAnchor, constant: -4),
            captureCapsule.trailingAnchor.constraint(equalTo: starButton.leadingAnchor, constant: -2),
            starButton.trailingAnchor.constraint(equalTo: reloadButton.leadingAnchor),
            starButton.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            starButton.widthAnchor.constraint(equalToConstant: 24),
            starButton.heightAnchor.constraint(equalToConstant: 24),
            captureCapsule.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            reloadButton.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -Design.Space.s),
            reloadButton.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            reloadButton.widthAnchor.constraint(equalToConstant: 24),
            reloadButton.heightAnchor.constraint(equalToConstant: 24),
            addressField.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        ])
        glass.setContent(holder)
        suggestions.anchor = glass
        return glass
    }

    private func symbolItem(_ id: String, _ symbol: String, _ label: String, _ action: Selector?) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .init(id))
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = label
        item.target = self
        item.action = action
        item.isBordered = true
        return item
    }
}

extension BrowserWindowController {
    /// The profile button: shown while Profiles is on, remade only when the profiles or this
    /// window's profile changed (settings are written often). In Private Browsing its place says
    /// the window is cloaked.
    func updateProfileItem() {
        MainMenu.refreshProfileItem()
        guard let item = profileItem else { return }
        if isPrivate {
            guard profileSignature != "cloaked" else { return }
            profileSignature = "cloaked"
            item.isHidden = false
            item.title = "Cloaked"
            item.label = "Cloaked"
            item.toolTip = "Private Browsing: this window is cloaked. Nothing you do here is remembered."
            item.image = PrivateChrome.cloakedMark
            return
        }
        let on = Prefs.bool(Prefs.profilesEnabled) && !isPrivate
        let profile = space.profile
        let signature = on ? "\(profile.name)|\(profile.symbol)|\(profile.color.rawValue)|" + Profiles.all().map { "\($0.id)\($0.name)\($0.symbol)\($0.color.rawValue)" }.joined() : "off"
        guard signature != profileSignature else { return }
        profileSignature = signature
        item.isHidden = !on
        guard on else { return }
        item.title = profile.name
        item.label = profile.name
        item.toolTip = "\(profile.name) profile"
        item.image = ProfileLook.image(profile)
    }

    /// The profile button's menu, made as it opens so it's always current.
    @objc func showProfileMenu(_ sender: Any?) {
        guard let item = sender as? NSToolbarItem else { return }
        let menu: NSMenu
        if isPrivate {
            menu = NSMenu(title: "Private Browsing")
            menu.addItem(withTitle: "New Private Window", action: #selector(AppDelegate.newPrivateWindow(_:)), keyEquivalent: "n")
                .keyEquivalentModifierMask = [.command, .shift]
        } else {
            menu = NSMenu(title: "Profiles")
            ProfileLook.newWindowItems().forEach(menu.addItem)
        }
        showToolbarMenu(menu, for: item)
    }

    /// The downloads pop-up, under the toolbar's downloads button.
    @objc func showDownloads(_ sender: Any?) {
        // Under its own button, or the ⋯ button's while there are no downloads to show one.
        let items = window?.toolbar?.items ?? []
        let downloadsButton = items.first(where: { $0.itemIdentifier == .downloads }).flatMap { $0.isHidden ? nil : $0.view }
        guard let anchor = (sender as? NSView) ?? downloadsButton ?? items.first(where: { $0.itemIdentifier == .more }).flatMap({ window?.drawnView(of: $0) }),
              anchor.window != nil, !anchor.isHiddenOrHasHiddenAncestor else { return }
        if downloadsPopover.closeIfOpen() { return }
        if downloadsPopover.contentViewController == nil { downloadsPopover.setSwiftUI(DownloadsList(data: websiteData)) }   // it follows the downloads by itself
        downloadsPopover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    /// Your extensions in a menu under the toolbar button; choosing one opens its pop-up.
    @objc func showExtensionsMenu(_ sender: NSButton) {
        let menu = NSMenu()
        if #available(macOS 15.4, *) {
            let tab = tabs.selectedID.map(extensionTab)
            for ext in ExtensionStore.shared.installed where ext.enabled {
                guard let context = ExtensionManager.shared.contexts[ext.id] else { continue }
                let item = NSMenuItem(title: ext.name, action: #selector(runExtension(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ext.id
                item.image = context.action(for: tab)?.icon(for: CGSize(width: 16, height: 16))
                    ?? context.webExtension.icon(for: CGSize(width: 16, height: 16))
                if let badge = context.action(for: tab)?.badgeText, !badge.isEmpty { item.badge = NSMenuItemBadge(string: badge) }
                menu.addItem(item)
            }
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "No extensions running", action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        let manage = NSMenuItem(title: "Manage Extensions…", action: #selector(manageExtensions(_:)), keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        // As the ⋯ menu, gliding; the Mac's own, which scrolls, when there are more than fit on the screen.
        let room = (sender.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        if CGFloat(menu.items.count) * 24 > room - 120 {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
        } else {
            GlideMenu.show(menu, from: sender)
        }
    }

    @objc func runExtension(_ sender: NSMenuItem) {
        guard #available(macOS 15.4, *), let id = sender.representedObject as? String else { return }
        ExtensionManager.shared.performAction(id)
    }

    @objc func manageExtensions(_ sender: Any?) { SettingsWindow.show(.extensions) }
}

extension BrowserWindowController: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        // Mid-composition (Japanese, Chinese): not searched, suggested or loaded ahead until the text is chosen.
        if (obj.userInfo?["NSFieldEditor"] as? NSTextView)?.hasMarkedText() == true { return }
        suggestions.update(addressField.stringValue)
        // Typing takes the Favourites' place; emptying the field brings them back, as in Safari.
        if addressField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { showFavouritesDropdown() } else { madeDropdown?.hide() }
    }
    func controlTextDidEndEditing(_ obj: Notification) { suggestions.hide(); madeDropdown?.hide() }   // (not made just to be hidden)
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if suggestions.handle(commandSelector) { return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)), favouritesDropdown.isShown {
            favouritesDropdown.hide()
            return true
        }
        // Escape with no list open puts the page's address back, selected, as Safari does.
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)),
              textView.string != addressField.fullAddress else { return false }
        textView.string = addressField.fullAddress
        textView.selectAll(nil)
        return true
    }
}

extension BrowserWindowController {
    /// Clicking in (or ⌘L) shows your Favourites under the field; a new tab or window, which puts you there by itself,
    /// doesn't. Leaving the field puts them away (controlTextDidEndEditing).
    func askedForFavourites() {
        // After the click that focused it has selected the address, so the panel opens on a settled field.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.addressField.isEditing else { return }
            self.showFavouritesDropdown()
        }
    }

    /// Not over the start page, which shows them already.
    func showFavouritesDropdown() {
        guard !startPageShown else { madeDropdown?.hide(); return }
        favouritesDropdown.show()
    }
}

extension NSWindow {
    /// The view AppKit drew for a toolbar item (items made from a symbol have no view of their own).
    func drawnView(of item: NSToolbarItem) -> NSView? {
        let itemSelector = NSSelectorFromString("item")
        var stack = [contentView?.superview].compactMap { $0 }
        while let view = stack.popLast() {
            if view.responds(to: itemSelector), (view.perform(itemSelector)?.takeUnretainedValue() as? NSToolbarItem) === item { return view }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }
}

// MARK: Commands (menu and toolbar)

extension BrowserWindowController {
    @objc func goBack(_ sender: Any?) { frontWebView?.goBack() }
    @objc func goForward(_ sender: Any?) { frontWebView?.goForward() }
    @objc func reloadPage(_ sender: Any?) { frontWebView?.reload() }
    /// Bookmarks › Add Bookmark (⌘D): the page goes in Favourites (move it from History & Bookmarks).
    @objc func addBookmark(_ sender: Any?) {
        guard let webView = selectedWebView, let url = shownURL(webView), ["http", "https"].contains(url.scheme ?? "") else { NSSound.beep(); return }
        // Already a bookmark: a beep, rather than nothing happening at all.
        // Never the title of Ufolio's own "can't open this page" page: the bookmark was named after the error.
        let named = webView.title.flatMap { $0.isEmpty || PageError.isShowing(webView) ? nil : $0 }
        if !space.bookmarks.add(url: url, title: named ?? (url.host ?? url.absoluteString)) {
            NSSound.beep()
        }
    }

    /// A new tab is ready to type in, whatever it opens with (the homepage's address is selected,
    /// so typing replaces it).
    @objc func newTab(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)   // typing goes here, not to the window that was in front
        openTab(Self.newPage(Prefs.newTabPage), select: true)
        focusAddressField()
    }
    @objc func closeCurrentTab(_ sender: Any?) { if shownGlance != nil { closeGlance() } else if let id = tabs.selectedID { closeTabByUser(id) } else { window?.close() } }
    @objc func openLocation(_ sender: Any?) { focusAddressField(); askedForFavourites() }
    @objc func nextTab(_ sender: Any?) { selectTab(offset: 1) }
    @objc func previousTab(_ sender: Any?) { selectTab(offset: -1) }
    @objc func selectTabByNumber(_ sender: NSMenuItem) { selectTab(number: sender.tag) }
}

/// The capsule behind the sidebar's address field: Liquid Glass on macOS 26, the system's field
/// fill on 15. Softly rounded at whatever height the sidebar gives it, like the toolbar's.
final class AddressCapsule: NSView {
    private var content: NSView?
    private var radius: CGFloat { Design.Radius.control(bounds.height) }
    override func layout() {
        super.layout()
        if #available(macOS 26.0, *), let glass = subviews.first as? NSGlassEffectView { glass.cornerRadius = radius }
        else { layer?.cornerRadius = radius }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if #unavailable(macOS 26.0) { updateFill() }
    }
    private func updateFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor }
    }
    func setContent(_ view: NSView) {
        content?.removeFromSuperview()
        content = view
        let host: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            glass.contentView = view
            host = glass
        } else {
            wantsLayer = true
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
            updateFill()
            host = view
        }
        subviews.forEach { $0.removeFromSuperview() }
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }
}

extension BrowserWindowController {
    static func addressCapsule() -> AddressCapsule { AddressCapsule() }
}

/// A toolbar button's pop-up. A transient pop-up closes itself as the mouse goes down outside it,
/// its own button included, and the button's click then opened it straight back up: a click on the
/// button now closes it, as in Safari.
///
/// It also tells its content when it has finished opening (`settle`, see PopoverSettle), so
/// nothing in it animates while it grows, and nothing draws once it's closed.
@MainActor
final class ToolbarPopover: NSPopover {
    private var closedAt = Date.distantPast
    private var watches: [NSObjectProtocol] = []
    /// Open (its opening animation done), for the content's own animations.
    let settle = PopoverSettle(settled: false)
    /// What the timing log calls it (its content's type).
    var traceName = "pop-up"
    private var showStarted: CFTimeInterval = 0
    /// Timing log only: the screen's frames from the click until half a second after it's open
    /// (when the content's own animations start), to count any that were late.
    private var frameLink: CADisplayLink?
    private var frames: [CFTimeInterval] = []

    override init() {
        super.init()
        behavior = .transient
        let center = NotificationCenter.default
        watches = [
            center.addObserver(forName: NSPopover.willShowNotification, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.willShow() }
            },
            center.addObserver(forName: NSPopover.didShowNotification, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didShow() }
            },
            center.addObserver(forName: NSPopover.didCloseNotification, object: self, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.closedAt = Date()
                    self?.settle.set(false)
                    // Timing log: closed before it said it was open (no didShow), its frame counter ran on for good.
                    self?.frameLink?.invalidate()
                    self?.frameLink = nil
                }
            },
        ]
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { watches.forEach(NotificationCenter.default.removeObserver) }

    private func willShow() {
        showStarted = CACurrentMediaTime()
        settle.set(false)
        if PopoverTrace.isOn, let view = contentViewController?.view {
            frames = []
            frameLink?.invalidate()
            frameLink = view.displayLink(target: self, selector: #selector(frameDrawn(_:)))
            frameLink?.add(to: .main, forMode: .common)
        }
        // didShow is AppKit's word that it's open; if it never comes, the content moves anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.isShown, !self.settle.settled else { return }
            self.settle.set(true)
            PopoverTrace.log("\(self.traceName): open (fallback, no didShow) after 350 ms")
        }
    }

    private func didShow() {
        settle.set(true)
        PopoverTrace.log("\(traceName): opening animation took \(PopoverTrace.ms(since: showStarted))")
        guard frameLink != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.reportFrames() }
    }

    @objc private func frameDrawn(_ link: CADisplayLink) { frames.append(link.timestamp) }

    /// Frames more than 1.5 refreshes apart were dropped: that's a stutter you can see.
    private func reportFrames() {
        guard let link = frameLink else { return }
        let refresh = link.duration > 0 ? link.duration : 1.0 / 60
        link.invalidate()
        frameLink = nil
        let gaps = zip(frames.dropFirst(), frames).map { $0 - $1 }
        let longest = (gaps.max() ?? 0) * 1000
        let late = gaps.filter { $0 > refresh * 1.5 }.count
        PopoverTrace.log(String(format: "%@: %d frames from opening to 0.5 s after, longest gap %.1f ms, %d late (refresh %.1f ms)",
                                traceName, frames.count, longest, late, refresh * 1000))
    }

    /// True when this click is for closing: it's open, or it closed itself a moment ago on this same click.
    func closeIfOpen() -> Bool {
        if isShown { performClose(nil); return true }
        return Date().timeIntervalSince(closedAt) < 0.3
    }
}

/// Timings for Project Butter, only when asked for: UFOLIO_POPOVER_TRACE=1 on a test build
/// (UFOLIO_TESTS=1 ./scripts/build-app.sh). Written to the system log as "Ufolio pop-up: …".
enum PopoverTrace {
    static let isOn = TestHooks.value("UFOLIO_POPOVER_TRACE") != nil
    static func log(_ message: @autoclosure () -> String) {
        if isOn { NSLog("Ufolio pop-up: %@", message()) }
    }
    static func ms(since start: CFTimeInterval) -> String { String(format: "%.1f ms", (CACurrentMediaTime() - start) * 1000) }

    /// The view's own name from its type: "ForceFieldPanel" from ModifiedContent<IDView<ForceFieldPanel, …>, …>.
    static func name<T>(of type: T.Type) -> String {
        let skip: Set<Substring> = ["ModifiedContent", "IDView", "SwiftUI", "String", "Bool", "Optional", "Swift"]
        return "\(type)".split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .first { !skip.contains($0) && !$0.hasPrefix("_") }.map(String.init) ?? "pop-up"
    }
}

extension NSPopover {
    /// SwiftUI content, measured before the pop-up opens. A pop-up is placed against the size it
    /// opens at: left at the standard 320 × 320 and then shrunk to fit, it shrank away from its
    /// button and hung in mid-air. Later changes in size (a section opening) still follow, from the
    /// right place, because the pop-up tracks the content's preferred size.
    ///
    /// The views are made once and then updated: a click on the button used to build the whole
    /// pop-up from nothing (every view, its layout, its first drawing) before it could appear.
    ///
    /// In a ToolbarPopover the content also learns when the pop-up has finished opening
    /// (`\.popoverSettle`), so its own animations wait for that.
    func setSwiftUI<Content: View>(_ view: Content) {
        let start = CACurrentMediaTime()
        let toolbar = self as? ToolbarPopover
        let name = PopoverTrace.isOn ? PopoverTrace.name(of: Content.self) : ""
        toolbar?.traceName = name
        install(view.brandTint().environment(\.popoverSettle, toolbar?.settle))
        PopoverTrace.log("\(name): content made and measured in \(PopoverTrace.ms(since: start))")
    }

    private func install<Root: View>(_ root: Root) {
        let host: NSHostingController<Root>
        if let made = contentViewController as? NSHostingController<Root> {
            made.rootView = root
            host = made
        } else {
            host = NSHostingController(rootView: root)
            host.sizingOptions = [.preferredContentSize]
            contentViewController = host
        }
        let size = host.view.fittingSize
        if size.width > 0, size.height > 0 { contentSize = size }
    }
}
