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
    /// The ⋯ button: a menu of Ufolio's features (it took the Share button's place; Share is in it).
    static let more = Self("more")
    static let downloads = Self("downloads")
    static let sync = Self("sync")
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
        addressField.alignment = .center
        suggestions.onPick = { [weak self] in self?.go(to: $0) }
        suggestions.onPreload = { [weak self] url in
            guard let self else { return }
            if let url { self.headStart.preload(url, size: self.container.bounds.size) } else { self.headStart.discard() }
        }
        addressField.setAccessibilityLabel("Address and search")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // Force Field and Sync side by side in one capsule; a space starts the next group.
        [.profile, .orbit, .backForward, .flexibleSpace, .address, .flexibleSpace, .shield, .sync, .space, .extensions, .downloads, .newTab, .more]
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
            item.toolTip = "Show history and bookmarks in the sidebar"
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
                addressField.focusRingType = .none   // the capsule shows the focus instead, as Safari's
                addressField.capsuleDrawsFocus = true
                let holder = NSView()
                holder.addSubview(addressField)
                // Focus: a soft accent ring round the whole capsule, not a box round the text.
                let ring = FocusRing()
                ring.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(ring)
                addressField.onEditingChange = { [weak self, weak ring] editing in
                    ring?.show(editing)
                    self?.updateReloadButton()
                }
                reloadButton.removeFromSuperview()
                reloadButton.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(reloadButton)
                captureCapsule.removeFromSuperview()
                holder.addSubview(captureCapsule)
                let glass = NSGlassEffectView()
                glass.contentView = holder
                glass.cornerRadius = Design.Radius.capsule(Design.Size.addressHeight)
                NSLayoutConstraint.activate([
                    // Balanced: as much room on the left as the reload button takes on the right,
                    // so the site's name stays centred in the capsule.
                    addressField.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 36),
                    addressField.trailingAnchor.constraint(equalTo: captureCapsule.leadingAnchor, constant: -4),
                    captureCapsule.trailingAnchor.constraint(equalTo: reloadButton.leadingAnchor, constant: -2),
                    captureCapsule.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    reloadButton.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -Design.Space.s),
                    reloadButton.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    reloadButton.widthAnchor.constraint(equalToConstant: 24),
                    reloadButton.heightAnchor.constraint(equalTo: reloadButton.widthAnchor),
                    addressField.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                    glass.heightAnchor.constraint(equalToConstant: Design.Size.addressHeight),
                    ring.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                    ring.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                    ring.topAnchor.constraint(equalTo: holder.topAnchor),
                    ring.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                ])
                shape = glass
            } else {
                // macOS 15: the field with the camera and microphone capsule after it.
                let holder = NSView()
                addressField.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(addressField)
                captureCapsule.removeFromSuperview()
                holder.addSubview(captureCapsule)
                NSLayoutConstraint.activate([
                    addressField.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                    addressField.topAnchor.constraint(equalTo: holder.topAnchor),
                    addressField.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                    addressField.trailingAnchor.constraint(equalTo: captureCapsule.leadingAnchor, constant: -4),
                    captureCapsule.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                    captureCapsule.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                ])
                shape = holder
            }
            addressField.centredWhenResting = true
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
            // Shown once you have an extension (straight away when you add your first).
            item.isHidden = ExtensionStore.shared.installed.isEmpty
            extensionsWatch = ExtensionStore.shared.$installed.receive(on: DispatchQueue.main)
                .sink { [weak item] list in item?.isHidden = list.isEmpty }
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
        case .sync:
            let item = symbolItem(id.rawValue, Self.syncSymbol(UfolioSync.shared.status), "Sync", #selector(showSync(_:)))
            item.toolTip = "Ufolio Sync"
            // The cloud says how Sync is doing: arrows while it syncs, a mark when it needs you.
            syncWatch = UfolioSync.shared.$status.receive(on: DispatchQueue.main)
                .sink { [weak item] status in
                    item?.image = NSImage(systemSymbolName: Self.syncSymbol(status), accessibilityDescription: "Sync")
                }
            return item
        case .downloads:
            let item = NSToolbarItem(itemIdentifier: id)
            let button = DownloadsButton()
            button.target = self
            button.action = #selector(showDownloads(_:))
            item.view = button
            item.label = "Downloads"
            item.toolTip = "Downloads"
            // Appears with your first download, as Safari's; gone again when the list is cleared.
            let data = websiteData
            item.isHidden = !DownloadCenter.shared.items.contains { $0.belongs(to: data) }
            downloadsWatch = DownloadCenter.shared.$items.receive(on: DispatchQueue.main)
                .sink { [weak item] list in item?.isHidden = !list.contains { $0.belongs(to: data) } }
            return item
        case .newTab:
            return symbolItem(id.rawValue, "plus", "New Tab", #selector(newTab(_:)))
        case .more:
            return makeMoreItem()
        default:
            return nil
        }
    }

    /// The address field for the top of the sidebar (tabs down the side): left-aligned after a
    /// magnifying glass, in the same glass capsule (the standard rounded field on macOS 15).
    func makeSidebarAddress() -> NSView {
        addressField.removeFromSuperview()
        addressField.centredWhenResting = false
        addressField.translatesAutoresizingMaskIntoConstraints = false
        let glass = Self.addressCapsule()
        let holder = NSView()
        let magnifier = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        magnifier.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        magnifier.contentTintColor = .secondaryLabelColor
        let ring = FocusRing()
        reloadButton.removeFromSuperview()
        for v in [magnifier, addressField, reloadButton, ring] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; holder.addSubview(v) }
        // Plain text in the capsule on every macOS (15's bezel drew a second border inside it).
        addressField.isBezeled = false
        addressField.drawsBackground = false
        addressField.focusRingType = .none
        addressField.capsuleDrawsFocus = true
        addressField.onEditingChange = { [weak self, weak ring] editing in
            ring?.show(editing)
            self?.updateReloadButton()
        }
        NSLayoutConstraint.activate([
            magnifier.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: Design.Space.m),
            magnifier.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            addressField.leadingAnchor.constraint(equalTo: magnifier.trailingAnchor, constant: Design.Space.xs),
            addressField.trailingAnchor.constraint(equalTo: reloadButton.leadingAnchor, constant: -2),
            reloadButton.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -Design.Space.s),
            reloadButton.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            reloadButton.widthAnchor.constraint(equalToConstant: 24),
            reloadButton.heightAnchor.constraint(equalToConstant: 24),
            addressField.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
            ring.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            ring.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            ring.topAnchor.constraint(equalTo: holder.topAnchor),
            ring.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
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

    static func syncSymbol(_ status: UfolioSync.Status) -> String {
        switch status {
        case .off, .upToDate: "arrow.triangle.2.circlepath.icloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud.fill"
        default: "exclamationmark.icloud"
        }
    }

    /// The Sync pop-up, under its button beside Force Field.
    @objc func showSync(_ sender: Any?) {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == .sync }) else { return }
        if syncPopover.closeIfOpen() { return }
        prepareSyncPanel()
        syncPopover.show(relativeTo: item)
    }

    /// The Sync pop-up's views, made once (it follows Sync by itself from then on).
    func prepareSyncPanel() {
        guard syncPopover.contentViewController == nil else { return }
        syncPopover.setSwiftUI(SyncPanel(onSettings: { [weak self] in
            self?.syncPopover.performClose(nil)
            SettingsWindow.show(.sync)
        }))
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
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc func runExtension(_ sender: NSMenuItem) {
        guard #available(macOS 15.4, *), let id = sender.representedObject as? String else { return }
        ExtensionManager.shared.performAction(id)
    }

    @objc func manageExtensions(_ sender: Any?) { SettingsWindow.show(.extensions) }
}

extension BrowserWindowController: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) { suggestions.update(addressField.stringValue) }
    func controlTextDidEndEditing(_ obj: Notification) { suggestions.hide() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if suggestions.handle(commandSelector) { return true }
        // Escape with no list open puts the page's address back, selected, as Safari does.
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)),
              textView.string != addressField.fullAddress else { return false }
        textView.string = addressField.fullAddress
        textView.selectAll(nil)
        return true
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
    @objc func goBack(_ sender: Any?) { selectedWebView?.goBack() }
    @objc func goForward(_ sender: Any?) { selectedWebView?.goForward() }
    @objc func reloadPage(_ sender: Any?) { selectedWebView?.reload() }
    /// Bookmarks › Add Bookmark (⌘D): the page goes in Favourites (move it from History & Bookmarks).
    @objc func addBookmark(_ sender: Any?) {
        guard let webView = selectedWebView, let url = webView.url, ["http", "https"].contains(url.scheme ?? "") else { NSSound.beep(); return }
        // Already a bookmark: a beep, rather than nothing happening at all.
        if !space.bookmarks.add(url: url, title: webView.title?.isEmpty == false ? webView.title! : (url.host ?? url.absoluteString)) {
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
    @objc func closeCurrentTab(_ sender: Any?) { if let id = tabs.selectedID { closeTabByUser(id) } else { window?.close() } }
    @objc func openLocation(_ sender: Any?) { focusAddressField() }
    @objc func nextTab(_ sender: Any?) { selectTab(offset: 1) }
    @objc func previousTab(_ sender: Any?) { selectTab(offset: -1) }
    @objc func selectTabByNumber(_ sender: NSMenuItem) { selectTab(number: sender.tag) }
}

/// The capsule behind the sidebar's address field: Liquid Glass on macOS 26, the system's field
/// fill on 15. Round-ended at whatever height the sidebar gives it, like the toolbar's.
final class AddressCapsule: NSView {
    private var content: NSView?
    private var radius: CGFloat { Design.Radius.capsule(bounds.height) }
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

/// The ring round the address capsule while you type. As typing starts, a band of colour sweeps
/// once round the inside of the capsule with a soft glow, the way Siri lights the edge of an
/// iPhone, then settles into a thin, calm accent ring for as long as you type. Nothing moves
/// after that (no cost while typing), and with Reduce Motion only the calm ring fades in.
/// Only drawn: clicks go through it to the field underneath (it lay on top and took them, so a
/// right-click gave the toolbar's menu instead of Cut, Copy, Paste and Paste and Go).
final class FocusRing: NSView {
    /// Thin, as Safari's: the old 3-point ring looked heavy round a slim capsule.
    private static let width: CGFloat = 1.5
    private static let sweepTime: CFTimeInterval = 1.1

    private let calm = CAShapeLayer()
    private let band = CALayer(), bandColours = CAGradientLayer(), bandMask = CAShapeLayer()
    private let glow = CALayer(), glowBand = CALayer(), glowColours = CAGradientLayer(), glowMask = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerUsesCoreImageFilters = true   // the glow's blur
        alphaValue = 0
        guard let root = layer else { return }
        calm.fillColor = nil
        calm.lineWidth = Self.width
        calm.opacity = 0
        for (holder, colours, mask, width) in [(band, bandColours, bandMask, Self.width * 1.6), (glowBand, glowColours, glowMask, 12)] {
            colours.type = .conic
            colours.startPoint = CGPoint(x: 0.5, y: 0.5)
            colours.endPoint = CGPoint(x: 0.5, y: 0)
            holder.addSublayer(colours)
            mask.fillColor = nil
            mask.strokeColor = NSColor.black.cgColor
            mask.lineWidth = width
            holder.mask = mask
        }
        // Blurred after it's cut to the edge, so it melts inwards from the rim.
        glow.addSublayer(glowBand)
        glow.filters = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 5]).map { [$0] }
        for l in [glow, band] { l.opacity = 0 }
        root.addSublayer(glow)
        root.addSublayer(band)
        root.addSublayer(calm)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Round-ended like the capsule it circles, at whatever height that is.
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        calm.frame = b
        calm.path = Self.capsule(b, inset: Self.width / 2)
        for l in [band, glow, glowBand] { l.frame = b }
        bandMask.frame = b
        bandMask.path = Self.capsule(b, inset: 0)
        glowMask.frame = b
        glowMask.path = Self.capsule(b, inset: 0)
        // A square the width of the capsule, centred, so turning it never shows a corner.
        let side = hypot(b.width, b.height)
        for colours in [bandColours, glowColours] {
            colours.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            colours.position = CGPoint(x: b.midX, y: b.midY)
        }
        CATransaction.commit()
    }

    private static func capsule(_ rect: CGRect, inset: CGFloat) -> CGPath {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 0, r.height > 0 else { return CGPath(rect: .zero, transform: nil) }
        let radius = max(0, Design.Radius.capsule(rect.height) - inset)
        return CGPath(roundedRect: r, cornerWidth: min(radius, r.height / 2), cornerHeight: min(radius, r.height / 2), transform: nil)
    }

    /// Siri's warm-to-cool spectrum, starting and ending on Ufolio's own accent.
    private func colours() -> [CGColor] {
        var list: [CGColor] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            list = [Brand.focusRing, .systemTeal, .systemBlue, .systemPurple, .systemPink, .systemOrange, Brand.focusRing].map(\.cgColor)
        }
        return list
    }

    func show(_ shown: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance { calm.strokeColor = Brand.focusRing.cgColor }
        guard shown else {
            Motion.animate(Motion.quick) { [self] in animator().alphaValue = 0 }
            return
        }
        alphaValue = 1
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let calmIn = CABasicAnimation(keyPath: "opacity")
        calmIn.fromValue = 0
        calmIn.toValue = 1
        calmIn.duration = reduce ? 0.15 : 0.35
        calmIn.beginTime = reduce ? 0 : CACurrentMediaTime() + Self.sweepTime * 0.62
        calmIn.fillMode = .backwards
        calm.opacity = 1
        calm.add(calmIn, forKey: "in")
        guard !reduce else { return }

        let list = colours()
        bandColours.colors = list
        glowColours.colors = list
        let ease = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        for colours in [bandColours, glowColours] {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = -CGFloat.pi * 1.5   // clockwise, three-quarters of the way round
            turn.duration = Self.sweepTime
            turn.timingFunction = ease
            colours.add(turn, forKey: "turn")
        }
        // The band shows the colours, then gives way to the calm ring; the glow blooms with it.
        func pulse(_ layer: CALayer, peak: Float) {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, peak, peak, 0]
            fade.keyTimes = [0, 0.14, 0.58, 1]
            fade.duration = Self.sweepTime
            fade.timingFunctions = [ease, ease, ease]
            layer.add(fade, forKey: "pulse")
        }
        pulse(band, peak: 1)
        pulse(glow, peak: 0.75)
    }
}

/// A toolbar button's pop-up. A transient pop-up closes itself as the mouse goes down outside it,
/// its own button included, and the button's click then opened it straight back up: a click on the
/// button now closes it, as in Safari.
@MainActor
final class ToolbarPopover: NSPopover {
    private var closedAt = Date.distantPast
    private var watch: NSObjectProtocol?

    override init() {
        super.init()
        behavior = .transient
        watch = NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closedAt = Date() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// True when this click is for closing: it's open, or it closed itself a moment ago on this same click.
    func closeIfOpen() -> Bool {
        if isShown { performClose(nil); return true }
        return Date().timeIntervalSince(closedAt) < 0.3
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
    func setSwiftUI<Content: View>(_ view: Content) { install(view.brandTint()) }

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
