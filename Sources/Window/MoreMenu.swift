import AppKit
import WebKit

/// The ⋯ toolbar button: quick ways into Ufolio's features. A new private window, the page's
/// zoom, Print and Share, Bookmarks, History and Downloads, Compact Mode (tabs along the top),
/// Software Update and Settings. Filled as it opens, so it always shows how things are now.
extension BrowserWindowController {
    func makeMoreItem() -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: .more)
        item.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More")
        item.label = "More"
        item.toolTip = "More"
        item.showsIndicator = false
        item.isBordered = true
        let menu = NSMenu(title: "More")
        menu.delegate = moreMenuFiller
        moreMenuFiller.window = self
        item.menu = menu
        return item
    }

    fileprivate func fillMoreMenu(_ menu: NSMenu) {
        menu.removeAllItems()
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

        // A toolbar menu button takes the first item as its own and never shows it in the menu.
        menu.addItem(NSMenuItem())
        _ = add("New Private Window", "eyeglasses", #selector(AppDelegate.newPrivateWindow(_:)), app, key: "n", modifiers: [.command, .shift])
        menu.addItem(.separator())

        let zoom = NSMenuItem()
        zoom.view = ZoomRow(controller: self)
        menu.addItem(zoom)
        menu.addItem(.separator())

        _ = add("Print…", "printer", #selector(printPage(_:)), self, key: "p")
        if let url = selectedWebView?.url, ["http", "https"].contains(url.scheme ?? "") {
            let share = NSSharingServicePicker(items: [url]).standardShareMenuItem
            share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            menu.addItem(share)
        }
        menu.addItem(.separator())

        _ = add("Bookmarks", "book", #selector(AppDelegate.showAllBookmarks(_:)), app, key: "b", modifiers: [.command, .option])
        _ = add("History", "clock", #selector(AppDelegate.showAllHistory(_:)), app, key: "y")
        _ = add("Downloads", "arrow.down.circle", #selector(showDownloads(_:)), self, key: "l", modifiers: [.command, .option])

        if TabLayout.current() == .top {
            menu.addItem(.separator())
            let compact = add("Compact Mode", "rectangle.compress.vertical", #selector(toggleCompactMode(_:)), self)
            compact.state = Prefs.bool(Prefs.compactMode) ? .on : .off
        }

        menu.addItem(.separator())
        let update = add("Software Update…", "arrow.down.app", #selector(AppDelegate.checkForUpdates(_:)), app)
        switch Updater.shared.state {
        case .available, .downloading, .ready: update.badge = NSMenuItemBadge(string: "New")
        default: break
        }
        _ = add("Settings…", "gearshape", #selector(AppDelegate.showSettings(_:)), app, key: ",")
    }
}

/// Fills a window's ⋯ menu each time it opens.
@MainActor
final class MoreMenuFiller: NSObject, NSMenuDelegate {
    weak var window: BrowserWindowController?
    func menuNeedsUpdate(_ menu: NSMenu) { window?.fillMoreMenu(menu) }
}

/// Zoom inside the ⋯ menu: − and + step the page's zoom (remembered for the site) and the
/// percentage between them sets it back to normal. The menu stays open while you click.
@MainActor
private final class ZoomRow: NSView {
    private weak var controller: BrowserWindowController?
    private let percent = NSButton(title: "100%", target: nil, action: nil)

    init(controller: BrowserWindowController) {
        self.controller = controller
        super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 30))
        let label = NSTextField(labelWithString: "Zoom")
        label.font = .menuFont(ofSize: 0)
        let icon = NSImageView(image: NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .labelColor
        let out = Self.button("minus", "Zoom Out", #selector(zoomOut))
        let into = Self.button("plus", "Zoom In", #selector(zoomIn))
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
        // Lined up with the menu's own icon and title columns (measured against Print… below).
        row.spacing = 6
        row.setCustomSpacing(9.5, after: icon)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 15, bottom: 0, right: 12)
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

    private func update() {
        let zoom = controller?.selectedWebView?.pageZoom ?? 1
        percent.title = "\(Int((zoom * 100).rounded()))%"
        let hasPage = controller?.selectedWebView != nil
        subviews.first?.subviews.last?.subviews.forEach { ($0 as? NSButton)?.isEnabled = hasPage }
    }
}
