import AppKit
import ObjectiveC
import WebKit

/// A browser window: an ordinary NSWindow, plus two Settings › Tabs choices that only the window
/// can make, as it's the one that answers Undo and Esc: ⌘Z reopens the last closed tab when
/// there's nothing to undo, and Esc can leave full screen alone.
final class BrowserWindow: NSWindow {
    /// When you last clicked or typed in this window: a frame inside a page may only start a download soon after.
    /// By the Mac's own running time, not the clock: with the clock set back, "seconds since" came out negative for as
    /// long as it had gone back, and every check of "only just after a click" passed (hidden frames' downloads, a
    /// script's ⌘-clicks and other apps opened unasked).
    private(set) var lastInput: TimeInterval = -.greatestFiniteMagnitude
    /// Seconds since you last clicked or typed in this window (very many if never).
    var sinceInput: TimeInterval { ProcessInfo.processInfo.systemUptime - lastInput }
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: lastInput = ProcessInfo.processInfo.systemUptime
        // A key held down repeats some 30 times a second: each counted as a new press, holding the space bar or an arrow
        // to scroll let a page's script open a new tab, a download or another app for every repeat.
        case .keyDown where !event.isARepeat: lastInput = ProcessInfo.processInfo.systemUptime
        default: break
        }
        super.sendEvent(event)
    }

    private static let undoSelector = Selector(("undo:"))
    private var browser: BrowserWindowController? { windowController as? BrowserWindowController }

    /// Esc that nothing on the page or in a field took: NSWindow's own leaves full screen.
    override func cancelOperation(_ sender: Any?) {
        if styleMask.contains(.fullScreen), Prefs.bool(Prefs.escapeKeepsFullScreen) { return }
        super.cancelOperation(sender)
    }

    /// Edit › Undo (⌘Z). Typing and anything left to undo go to NSWindow's own Undo, as ever.
    @objc(undo:) func undoOrReopenTab(_ sender: Any?) {
        guard undoChoice() == .reopenTab, let browser else { return systemUndo(sender) }
        // A page doesn't say whether you're typing in it: asked first, so ⌘Z in an empty box
        // on a page never brings a tab back.
        guard let webView = firstResponder as? WKWebView else { return browser.reopenClosedTab(sender) }
        let ask = """
            (() => { let e = document.activeElement;
              // Into web components: their box is inside the component, not the component itself.
              while (e && e.shadowRoot && e.shadowRoot.activeElement) e = e.shadowRoot.activeElement;
              return !!e && (e.isContentEditable || /^(INPUT|TEXTAREA|SELECT|IFRAME)$/.test(e.tagName)); })()
            """
        webView.evaluateJavaScript(ask, in: nil, in: .defaultClient) { [weak self, weak browser] result in
            MainActor.assumeIsolated {
                if case .success(let typing) = result, typing as? Bool == false { browser?.reopenClosedTab(sender) }
                else { self?.systemUndo(sender) }
            }
        }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let usual = super.validateMenuItem(item)
        guard item.action == Self.undoSelector, undoChoice() == .reopenTab else { return usual }
        item.title = "Undo Close Tab"   // as Safari names it
        return true
    }

    private func undoChoice() -> TabHabits.Undo {
        let responder = firstResponder
        return TabHabits.commandZ(enabled: Prefs.bool(Prefs.commandZReopensTab),
                                  editingText: responder is NSText,
                                  canUndo: (responder?.undoManager ?? undoManager)?.canUndo == true,
                                  // A tab closed since Ufolio opened: ⌘Z with nothing to undo reopened one from days ago.
                                  hasClosedTab: (browser?.recentlyClosedTabs.first?.closed ?? .distantPast) > Self.opened)
    }
    /// When Ufolio opened (set at launch).
    static var opened = Date.distantPast

    /// NSWindow's own undo: (it isn't in AppKit's headers, so it's called by its selector).
    private func systemUndo(_ sender: Any?) {
        guard let imp = class_getMethodImplementation(NSWindow.self, Self.undoSelector) else { return }
        typealias Undo = @convention(c) (NSWindow, Selector, AnyObject?) -> Void
        unsafeBitCast(imp, to: Undo.self)(self, Self.undoSelector, sender as AnyObject?)
    }
}

// MARK: Settings › Tabs in the window

extension BrowserWindowController {
    /// A bookmark or favourite: in this tab, or a new one when you asked for one (⌘) or Settings
    /// › Tabs opens bookmarks in new tabs (then it comes to the front, unless this tab is empty).
    func openBookmark(_ url: URL, inNewTab asked: Bool, selectNewTab: Bool) {
        if asked { openTab(url, select: selectNewTab) }
        else if TabHabits.bookmarkInNewTab(asked: false), !selectedTabIsEmpty { openTab(url, select: true) }
        else { go(to: url.absoluteString) }
    }

    /// Bookmarks › Favourites: a favourite picked from the menu (⌘ for a new tab).
    @objc func openBookmarkFromMenu(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        comeForward()
        openBookmark(url, inNewTab: NSEvent.modifierFlags.contains(.command), selectNewTab: true)
    }

    /// ⌥⌘1 to ⌥⌘9: that favourite, in the order of the Favourites bar.
    @objc func openFavouriteByNumber(_ sender: NSMenuItem) {
        let marks = space.bookmarks.favourites
        guard Prefs.bool(Prefs.commandOptionNumberFavourites), marks.indices.contains(sender.tag - 1) else { NSSound.beep(); return }
        comeForward()
        openBookmark(marks[sender.tag - 1].url, inNewTab: false, selectNewTab: true)
    }

    /// Closing a tab you'd lose something by: a pinned tab (if Settings asks) or one whose video
    /// is in Picture in Picture. Returns true when it asked; the answer closes it.
    func askBeforeClosing(_ id: TabID) -> Bool {
        guard let window else { return false }
        if askingToClose.contains(id) { return true }
        let pinned = tab(id)?.pinnedPage != nil && !isPrivate
        let floating = webView(for: id).map(WebKitExtras.isPictureInPictureActive) ?? false
        let alert = UfolioAlert()
        if pinned && Prefs.bool(Prefs.confirmClosePinned) {
            alert.symbol = "pin.fill"
            alert.messageText = "Close pinned tab?"
            alert.informativeText = "It stays pinned, and its page loads again when you click it."
            alert.showsSuppressionButton = true
        } else if floating && Prefs.bool(Prefs.confirmClosePictureInPicture) {
            alert.symbol = "pip"
            alert.messageText = "Close tab playing Picture in Picture?"
            alert.informativeText = "Its video stops playing."
        } else { return false }
        // The page's title made plain, as the tab's own row: its marks that turn text round read as another site's name
        // in Ufolio's own box (and a title of only spaces named nothing).
        alert.subtitle = tab(id).map { StartPageModel.named($0.title, or: $0.url?.host ?? "") }.flatMap { $0.isEmpty ? nil : $0 }
        alert.addButton(withTitle: "Close Tab")
        alert.addButton(withTitle: "Cancel")
        askingToClose.insert(id)
        alert.beginSheetModal(for: window) { [weak self] answer in
            MainActor.assumeIsolated {
                self?.askingToClose.remove(id)
                // "Don't ask again" turns the setting off, whichever button was clicked.
                if alert.showsSuppressionButton, alert.suppressionButton?.state == .on {
                    UserDefaults.standard.set(false, forKey: Prefs.confirmClosePinned)
                }
                guard answer == .alertFirstButtonReturn, let self, self.tab(id) != nil else { return }
                self.closeTabByUser(id, confirmed: true)
            }
        }
        return true
    }

    /// Closing the window while one of its videos is in Picture in Picture asks first.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard Prefs.bool(Prefs.confirmClosePictureInPicture),
              container.webViews.values.contains(where: WebKitExtras.isPictureInPictureActive) else { return true }
        guard askingToClose.insert(nil).inserted else { return false }
        let alert = UfolioAlert()
        alert.symbol = "pip"
        alert.messageText = "Close window playing Picture in Picture?"
        alert.informativeText = "Its video stops playing, and its tabs close."
        alert.addButton(withTitle: "Close Window")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self, weak sender] answer in
            MainActor.assumeIsolated { self?.askingToClose.remove(nil); if answer == .alertFirstButtonReturn { sender?.close() } }
        }
        return false
    }
}

/// Settings › Advanced › Spelling, for web pages. WebKit keeps one setting for all its pages, read
/// from the Edit menu's toggles: so it's set once, with the first page, and again when changed in
/// Settings (the Edit › Spelling and Grammar items can still change it until then).
@MainActor
enum SpellingSettings {
    private static weak var lastPage: WKWebView?
    private static var applied = false

    /// A new page: the first one puts Settings' choice in place.
    static func adopt(_ webView: WKWebView) {
        lastPage = webView
        if !applied { apply() }
    }

    /// Settings changed: open pages follow (any page will do, the setting is shared).
    static func apply() {
        // Any open page will do when the last one made has closed (the change waited for the next new page).
        let page = lastPage ?? AppDelegate.shared?.allWindows.lazy.compactMap { $0.selectedWebView }.first
        guard let page else { applied = false; return }
        lastPage = page
        applied = true
        set("toggleContinuousSpellChecking:", Prefs.bool(Prefs.checkSpellingWhileTyping), on: page)
        set("toggleAutomaticSpellingCorrection:", Prefs.bool(Prefs.correctSpellingAutomatically), on: page)
    }

    /// The toggle's menu state says whether it's on; toggled only when that's not what's wanted.
    private static func set(_ toggle: String, _ on: Bool, on page: WKWebView) {
        let probe = NSMenuItem(title: "", action: Selector((toggle)), keyEquivalent: "")
        guard page.validateUserInterfaceItem(probe), (probe.state == .on) != on else { return }
        page.perform(probe.action, with: nil)
    }
}
