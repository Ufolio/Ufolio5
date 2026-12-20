import AppKit
import WebKit

/// The ⋯ toolbar button: quick ways into Ufolio's features. A new private window, the page's
/// zoom, Print and Share, Bookmarks, History, Downloads and The Vault, Compact Mode (tabs along the top),
/// Software Update and Settings. Built as it opens, so it always shows how things are now, and
/// shown as a gliding menu out of its button.
extension BrowserWindowController {
    func makeMoreItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .more)
        item.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More")
        item.label = "More"
        item.toolTip = "More"
        item.isBordered = true
        item.target = self
        item.action = #selector(showMoreMenu(_:))
        return item
    }

    @objc func showMoreMenu(_ sender: Any?) {
        guard let item = sender as? NSToolbarItem else { return }
        let menu = NSMenu(title: "More")
        let anchor = toolbarView(for: item)
        fillMoreMenu(menu, from: anchor ?? window?.contentView ?? NSView())
        showToolbarMenu(menu, for: item)
    }

    /// A toolbar button's menu, gliding out of its button; the system's menu under the pointer
    /// when the button has none to glide from (moved into the toolbar's » in a narrow window).
    func showToolbarMenu(_ menu: NSMenu, for item: NSToolbarItem) {
        if let anchor = toolbarView(for: item) { GlideMenu.show(menu, from: anchor); return }
        guard let view = window?.contentView, let window else { return }
        menu.popUp(positioning: nil, at: view.convert(window.mouseLocationOutsideOfEventStream, from: nil), in: view)
    }

    /// The button the toolbar drew for an item (it gives no view of its own to hang a menu from),
    /// whether it was clicked, pressed from the keyboard or by VoiceOver. In full screen the
    /// toolbar sits in a window of its own, so every window is looked through.
    func toolbarView(for item: NSToolbarItem) -> NSView? {
        window?.drawnView(of: item) ?? NSApp.windows.lazy.compactMap { $0.drawnView(of: item) }.first
    }

    private func fillMoreMenu(_ menu: NSMenu, from anchor: NSView) {
        let app = AppDelegate.shared
        func add(_ title: String, _ symbol: String, _ action: Selector, _ target: AnyObject?, key: String = "",
                 modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = target
            menu.addItem(item)
            return item
        }

        _ = add("New Private Window", "eyeglasses", #selector(AppDelegate.newPrivateWindow(_:)), app, key: "n", modifiers: [.command, .shift])
        menu.addItem(.separator())

        let zoom = NSMenuItem(title: "Zoom", action: nil, keyEquivalent: "")
        zoom.view = ZoomRow(controller: self)
        menu.addItem(zoom)
        menu.addItem(.separator())

        _ = add("Print…", "printer", #selector(printPage(_:)), self, key: "p")
        if let url = selectedWebView?.url, ["http", "https"].contains(url.scheme ?? "") {
            // The system's picker, from the ⋯ button (its ready-made Share item only works inside a system menu).
            let share = ActionMenuItem(title: "Share…") { [weak anchor] in
                guard let anchor else { return }
                NSSharingServicePicker(items: [url]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            }
            share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            menu.addItem(share)
        }
        menu.addItem(.separator())

        _ = add("Bookmarks", "book", #selector(AppDelegate.showAllBookmarks(_:)), app, key: "b", modifiers: [.command, .option])
        _ = add("History", "clock", #selector(AppDelegate.showAllHistory(_:)), app, key: "y")
        _ = add("Downloads", "arrow.down.circle", #selector(showDownloads(_:)), self, key: "l", modifiers: [.command, .option])
        _ = add("The Vault", "lock.shield", #selector(AppDelegate.showTheVault(_:)), app, key: "v", modifiers: [.command, .option])
        // Its own slide-out: its addresses and inboxes, with nothing to unlock.
        _ = add(ThrowawayEmailPanel.title, ThrowawayEmailPanel.symbol, #selector(showThrowawayEmail(_:)), self)

        menu.addItem(.separator())
        let split = add(tabs.shownSplit != nil ? "Close Split View" : "Split View", "rectangle.split.2x1",
                        #selector(toggleSplitView(_:)), self, key: "s", modifiers: [.command, .control])
        split.isEnabled = tabs.selectedID != nil
        if TabLayout.current() == .top {
            let compact = add("Compact Mode", "rectangle.compress.vertical", #selector(toggleCompactMode(_:)), self)
            compact.state = Prefs.bool(Prefs.compactMode) ? .on : .off
        }

        menu.addItem(.separator())
        let update = add("Updates…", "arrow.down.app", #selector(AppDelegate.checkForUpdates(_:)), app)
        switch Updater.shared.state {
        case .available, .downloading, .ready: update.badge = NSMenuItemBadge(string: "New")
        default: break
        }
        _ = add("Settings…", "gearshape", #selector(AppDelegate.showSettings(_:)), app, key: ",")
    }
}

/// Zoom inside the ⋯ menu: − and + step the page's zoom (remembered for the site) and the
/// percentage between them sets it back to normal. The menu stays open while you click.
@MainActor
private final class ZoomRow: NSView, GlideAdjustable {
    private weak var controller: BrowserWindowController?
    private let out = ZoomRow.button("minus", "Zoom Out", #selector(ZoomRow.zoomOut))
    private let into = ZoomRow.button("plus", "Zoom In", #selector(ZoomRow.zoomIn))
    private let percent = NSButton(title: "100%", target: nil, action: nil)

    init(controller: BrowserWindowController) {
        self.controller = controller
        super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 30))
        let label = NSTextField(labelWithString: "Zoom")
        label.font = .menuFont(ofSize: 0)
        let icon = NSImageView(image: NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .labelColor
        out.target = self; into.target = self
        percent.target = self
        percent.action = #selector(actualSize)
        percent.bezelStyle = .accessoryBarAction
        percent.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        percent.toolTip = "Actual Size"
        percent.setAccessibilityLabel("Actual Size")
        let controls = NSStackView(views: [out, percent, into])
        controls.spacing = 2
        let row = NSStackView(views: [icon, label, NSView(), controls])
        // Lined up with the gliding menu's icon and title columns (GlideRow: icon at 10, title at 34).
        row.spacing = 6
        row.setCustomSpacing(8, after: icon)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 6)
        row.frame = bounds
        row.autoresizingMask = [.width, .height]
        addSubview(row)
        percent.widthAnchor.constraint(equalToConstant: 52).isActive = true
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(), target: nil, action: action)
        button.bezelStyle = .accessoryBarAction
        button.toolTip = label
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    @objc private func zoomOut() { controller?.zoomOut(nil); update() }
    @objc private func zoomIn() { controller?.zoomIn(nil); update() }
    @objc private func actualSize() { controller?.actualSize(nil); update() }

    // From the keyboard: ← and → zoom out and in, Return sets it back to normal.
    func glideStep(_ by: Int) {
        guard (by > 0 ? into : out).isEnabled else { NSSound.beep(); return }
        if by > 0 { zoomIn() } else { zoomOut() }
    }
    func glidePress() { if percent.isEnabled { actualSize() } else { NSSound.beep() } }
    var glideSpoken: String { "Zoom, \(percent.title)" }

    private func update() {
        // In Reader the buttons change its text size (as ⌘+ does), so the figure is Reader's: it stood still at
        // the hidden page's zoom. Each button is greyed as its menu item is (at the ends, or with no page).
        if controller?.showsReader == true {
            percent.title = "\(Int((Double(ReaderStyle.shared.size) / 19 * 100).rounded()))%"
        } else {
            let zoom = controller?.frontWebView?.pageZoom ?? 1
            percent.title = "\(Int((zoom * 100).rounded()))%"
        }
        percent.setAccessibilityValue(percent.title)   // its label is "Actual Size": VoiceOver reads the zoom too
        let hasPage = controller?.showsReader == true || controller?.frontWebView?.url != nil
        for button in subviews.first?.subviews.last?.subviews.compactMap({ $0 as? NSButton }) ?? [] {
            // The figure stays readable (it's greyed only with no page); − and + as their menu items.
            guard button !== percent else { button.isEnabled = hasPage; continue }
            let action = button.action == #selector(zoomIn) ? #selector(BrowserWindowController.zoomIn(_:)) : #selector(BrowserWindowController.zoomOut(_:))
            button.isEnabled = hasPage && controller?.validatePageCommand(NSMenuItem(title: "", action: action, keyEquivalent: "")) != false
        }
    }
}
