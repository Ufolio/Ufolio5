import AppKit
import WebKit

/// Every page's web view. Its right-click menu is Safari's: Open Link in New Tab first, and
/// Open Link in New Window opening a window (WebKit's own item asks the page's window for a new
/// view, which Settings › Tabs would otherwise turn into a tab).
final class BrowserWebView: WKWebView {
    enum Opening { case tab, window }
    private var menuOpening: (Opening, Date)?

    /// How the page the menu just asked for should open; read once, and only straight after.
    func takeMenuOpening() -> Opening? {
        defer { menuOpening = nil }
        guard let (opening, at) = menuOpening, Date().timeIntervalSince(at) < 3 else { return nil }
        return opening
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menuOpening = nil
        for (window, tabTitle) in [("WKMenuItemIdentifierOpenLinkInNewWindow", "Open Link in New Tab"),
                                   ("WKMenuItemIdentifierOpenImageInNewWindow", "Open Image in New Tab"),
                                   ("WKMenuItemIdentifierOpenMediaInNewWindow", "Open Video in New Tab")] {
            guard let i = menu.items.firstIndex(where: { $0.identifier?.rawValue == window }) else { continue }
            let original = menu.items[i]
            let asWindow = NSMenuItem(title: original.title, action: #selector(openFromMenu(_:)), keyEquivalent: "")
            asWindow.target = self
            asWindow.representedObject = (original, Opening.window)
            let asTab = NSMenuItem(title: tabTitle, action: #selector(openFromMenu(_:)), keyEquivalent: "")
            asTab.target = self
            asTab.representedObject = (original, Opening.tab)
            menu.removeItem(at: i)
            menu.insertItem(asWindow, at: i)
            menu.insertItem(asTab, at: i)
        }
    }

    @objc private func openFromMenu(_ sender: NSMenuItem) {
        guard let (original, opening) = sender.representedObject as? (NSMenuItem, Opening), let action = original.action else { return }
        menuOpening = (opening, Date())
        NSApp.sendAction(action, to: original.target, from: original)
    }
}
