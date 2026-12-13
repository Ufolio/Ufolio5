import AppKit

/// The menu bar, with Safari's shortcuts. Browser commands travel the responder chain to the
/// front window's BrowserWindowController.
@MainActor
enum MainMenu {
    static let profileMenuTag = 5150

    /// File › New Window in Profile shows only while Profiles is on.
    static func refreshProfileItem() {
        guard let file = NSApp.mainMenu?.item(withTitle: "File")?.submenu,
              let item = file.item(withTag: profileMenuTag) else { return }
        let hidden = !Prefs.bool(Prefs.profilesEnabled)
        if item.isHidden != hidden { item.isHidden = hidden }
    }
    static func make() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: title)
            items.forEach(sub.addItem)
            item.submenu = sub
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            return i
        }

        func hiddenShortcut(_ item: NSMenuItem) -> NSMenuItem {
            item.isHidden = true
            item.allowsKeyEquivalentWhenHidden = true
            return item
        }

        menu("Ufolio Browser", [
            item("About Ufolio Browser", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            item("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:))),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
            .separator(),
            item("Hide Ufolio Browser", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Ufolio Browser", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("File", [
            item("New Window", #selector(AppDelegate.newWindow(_:)), "n"),
            item("New Private Window", #selector(AppDelegate.newPrivateWindow(_:)), "n", [.command, .shift]),
            {
                // Shown when Profiles is on (Settings › Profiles).
                let item = NSMenuItem(title: "New Window in Profile", action: nil, keyEquivalent: "")
                let sub = NSMenu(title: "New Window in Profile")
                sub.delegate = ProfileMenuFiller.shared
                item.submenu = sub
                item.tag = MainMenu.profileMenuTag
                item.isHidden = !Prefs.bool(Prefs.profilesEnabled)
                return item
            }(),
            item("New Tab", #selector(BrowserWindowController.newTab(_:)), "t"),
            item("Open File…", #selector(BrowserWindowController.openFile(_:)), "o"),
            item("Open Location…", #selector(BrowserWindowController.openLocation(_:)), "l"),
            item("Import from Arc…", #selector(BrowserWindowController.importFromArc(_:))),
            .separator(),
            item("Close Tab", #selector(BrowserWindowController.closeCurrentTab(_:)), "w"),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
            .separator(),
            item("Save As…", #selector(BrowserWindowController.savePage(_:)), "s"),
            item("Export as PDF…", #selector(BrowserWindowController.exportPDF(_:))),
            .separator(),
            item("Print…", #selector(BrowserWindowController.printPage(_:)), "p"),
        ])
        menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Paste and Go", #selector(BrowserWindowController.pasteAndGo(_:)), "v", [.command, .shift, .option]),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            {
                let item = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
                let sub = NSMenu(title: "Find")
                let find = #selector(BrowserWindowController.performFindAction(_:))
                for (title, key, mods, action) in [("Find…", "f", NSEvent.ModifierFlags.command, NSTextFinder.Action.showFindInterface),
                                                   ("Find Next", "g", .command, .nextMatch),
                                                   ("Find Previous", "g", [.command, .shift], .previousMatch),
                                                   ("Use Selection for Find", "e", .command, .setSearchString)] {
                    let i = NSMenuItem(title: title, action: find, keyEquivalent: key)
                    i.keyEquivalentModifierMask = mods
                    i.tag = action.rawValue
                    sub.addItem(i)
                }
                item.submenu = sub
                return item
            }(),
        ])
        menu("View", [
            item("Stop", #selector(BrowserWindowController.stopLoading(_:)), "."),
            item("Reload Page", #selector(BrowserWindowController.reloadPage(_:)), "r"),
            .separator(),
            item("Actual Size", #selector(BrowserWindowController.actualSize(_:)), "0"),
            item("Zoom In", #selector(BrowserWindowController.zoomIn(_:)), "+"),
            item("Zoom Out", #selector(BrowserWindowController.zoomOut(_:)), "-"),
            .separator(),
            item("Hide Sidebar", #selector(BrowserWindowController.toggleTabSidebar(_:)), "l", [.command, .shift]),
            item("Compact Mode", #selector(BrowserWindowController.toggleCompactMode(_:)), "c", [.command, .control]),
            item("Split View", #selector(BrowserWindowController.toggleSplitView(_:)), "s", [.command, .control]),
            item("Always Show Tab Bar", #selector(AppDelegate.toggleAlwaysShowTabBar(_:))),
            item("Show Favourites Bar", #selector(AppDelegate.toggleFavouritesBar(_:)), "b", [.command, .shift]),
            item("Hide an Element…", #selector(BrowserWindowController.hideElement(_:))),
            item("Show Downloads", #selector(BrowserWindowController.showDownloads(_:)), "l", [.command, .option]),
            item("Show Web Inspector", #selector(BrowserWindowController.showWebInspector(_:)), "i", [.command, .option]),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        menu("History", [
            item("Back", #selector(BrowserWindowController.goBack(_:)), "["),
            item("Forward", #selector(BrowserWindowController.goForward(_:)), "]"),
            item("Home", #selector(BrowserWindowController.goHome(_:)), "h", [.command, .shift]),
            .separator(),
            item("Reopen Last Closed Tab", #selector(BrowserWindowController.reopenClosedTab(_:)), "t", [.command, .shift]),
            item("Shred Site Data…", #selector(BrowserWindowController.shredSiteData(_:)), "\u{8}", [.command, .shift]),
            item("Show All History", #selector(AppDelegate.showAllHistory(_:)), "y"),
            item("Clear History…", #selector(AppDelegate.clearHistory(_:))),
        ])
        menu("Bookmarks", [
            item("Add Bookmark", #selector(BrowserWindowController.addBookmark(_:)), "d"),
            .separator(),
            item("Show All Bookmarks", #selector(AppDelegate.showAllBookmarks(_:)), "b", [.command, .option]),
        ])
        var windowItems: [NSMenuItem] = [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Show Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "[", [.command, .shift]),
            item("Show Next Tab", #selector(BrowserWindowController.nextTab(_:)), "]", [.command, .shift]),
            // ⌃Tab and ⌃⇧Tab as in Safari: they work without cluttering the menu.
            hiddenShortcut(item("Show Next Tab", #selector(BrowserWindowController.nextTab(_:)), "\t", .control)),
            // ⇧Tab arrives as the back-tab character; plain Tab too, in case a keyboard sends that.
            hiddenShortcut(item("Show Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "\u{19}", [.control, .shift])),
            hiddenShortcut(item("Show Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "\t", [.control, .shift])),
            item("Duplicate Tab", #selector(BrowserWindowController.duplicateTab(_:))),
            item("Mute Tab", #selector(BrowserWindowController.toggleMuteTab(_:))),
            item("Move Tab to New Window", #selector(BrowserWindowController.moveTabToNewWindow(_:))),
            item("Merge All Windows", #selector(AppDelegate.mergeAllWindows(_:))),
            .separator(),
            {
                // Each Orbit (⌃1–⌃9), next and previous, New Orbit… (filled as it opens).
                let item = NSMenuItem(title: "Orbits", action: nil, keyEquivalent: "")
                let sub = NSMenu(title: "Orbits")
                sub.delegate = OrbitMenuFiller.shared
                item.submenu = sub
                return item
            }(),
            .separator(),
        ]
        for n in 1...9 {
            windowItems.append(item(n == 9 ? "Last Tab" : "Tab \(n)", #selector(BrowserWindowController.selectTabByNumber(_:)), "\(n)", tag: n))
        }
        windowItems += [.separator(), item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))]
        menu("Window", windowItems)
        NSApp.windowsMenu = main.items.last?.submenu
        return main
    }
}
