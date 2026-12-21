import AppKit
import WebKit

/// Every page's web view. Its right-click menu is Safari's: Open Link in New Tab first, and
/// Open Link in New Window opening a window (WebKit's own item asks the page's window for a new
/// view, which Settings › Tabs would otherwise turn into a tab).
final class BrowserWebView: WKWebView {
    enum Opening { case tab, window }
    /// When: the Mac's running time, not the clock (set back, "straight after" lasted as long as it had gone back, and a
    /// page's own pop-up much later was taken for the one you'd picked, its address shown at once).
    private var menuOpening: (Opening, TimeInterval)?

    /// How the page the menu just asked for should open; read once, and only straight after.
    func takeMenuOpening() -> Opening? {
        defer { menuOpening = nil }
        guard let (opening, at) = menuOpening, ProcessInfo.processInfo.systemUptime - at < 3 else { return nil }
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
        // Force Field's Hide This Element, for what you right-clicked: last, after the page's own items.
        menuPoint = convert(event.locationInWindow, from: nil)
        if let scheme = url?.scheme?.lowercased(), scheme == "http" || scheme == "https", !PageError.isShowingOrArriving(self) {
            if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
            let hide = NSMenuItem(title: "Hide This Element", action: #selector(hideFromMenu(_:)), keyEquivalent: "")
            hide.target = self
            hide.toolTip = "Hides it on this site from now on. Force Field lists what’s hidden, to show it again."
            menu.addItem(hide)
        }
    }

    /// Where the menu was opened, in this view's coordinates.
    private var menuPoint: NSPoint?

    @objc private func hideFromMenu(_ sender: NSMenuItem) {
        guard let point = menuPoint, let browser = BrowserWindowController.owning(self) else { return NSSound.beep() }
        ElementHider.hide(at: point, in: self, into: browser.hiddenElements)
    }

    @objc private func openFromMenu(_ sender: NSMenuItem) {
        guard let (original, opening) = sender.representedObject as? (NSMenuItem, Opening), let action = original.action else { return }
        menuOpening = (opening, ProcessInfo.processInfo.systemUptime)
        NSApp.sendAction(action, to: original.target, from: original)
    }

    // MARK: Split View

    enum SplitDrag { case entered, updated, exited, drop }
    /// While this page is a side of Split View: whether it takes a drag (only a link from the
    /// other side), and what to do with it. Set and cleared by the page area (WebContainer).
    var onSplitDrag: ((SplitDrag, NSDraggingInfo) -> Bool)?
    /// While this page is a side of Split View: you clicked or tabbed into it.
    var onFocus: (() -> Void)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onSplitDrag?(.entered, sender) == true { return .copy }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onSplitDrag?(.updated, sender) == true { return .copy }
        return super.draggingUpdated(sender)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        if let sender { _ = onSplitDrag?(.exited, sender) }
        super.draggingExited(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if onSplitDrag?(.drop, sender) == true { return true }
        return super.performDragOperation(sender)
    }
    /// A drag that ends any way at all (dropped elsewhere, or cancelled with Esc over this side)
    /// clears the highlight, which could otherwise stay on.
    override func draggingEnded(_ sender: NSDraggingInfo) {
        _ = onSplitDrag?(.exited, sender)
        super.draggingEnded(sender)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }
}
