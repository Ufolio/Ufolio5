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
        func menu(_ title: String, _ items: [NSMenuItem], filled: MenuFiller.Kind? = nil) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = filled.map { MenuFiller.menu(title, $0) } ?? NSMenu(title: title)
            items.forEach(sub.addItem)
            item.submenu = sub
            main.addItem(item)
        }
        /// A command of the menu bar's own (not the window's): it goes to MenuFiller.
        func own(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = item(title, action, key, mods)
            i.target = MenuFiller.shared
            return i
        }
        /// A submenu of standard text commands (they go to the text or page you're typing in).
        func textMenu(_ title: String, _ entries: [(String, String, NSEvent.ModifierFlags)?]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let sub = NSMenu(title: title)
            for entry in entries {
                guard let (name, selector, mods) = entry else { sub.addItem(.separator()); continue }
                let key = name == "Show Spelling and Grammar" ? ":" : name == "Check Document Now" ? ";" : ""
                sub.addItem(Self.item(name, NSSelectorFromString(selector), key, mods))
            }
            item.submenu = sub
            return item
        }
        /// A submenu filled as it opens.
        func filledMenu(_ title: String, _ kind: MenuFiller.Kind) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = MenuFiller.menu(title, kind)
            return item
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            Self.item(title, action, key, mods, tag: tag)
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
            own("Close All Windows", #selector(MenuFiller.closeAllWindows(_:)), "w", [.command, .shift, .option]),
            .separator(),
            item("Save As…", #selector(BrowserWindowController.savePage(_:)), "s"),
            item("Share…", #selector(BrowserWindowController.sharePage(_:))),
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
            // ⌥⇧⌘V is Paste and Match Style everywhere on the Mac; Paste and Go has no key, as in Safari.
            item("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .shift, .option]),
            item("Paste and Go", #selector(BrowserWindowController.pasteAndGo(_:))),
            item("Delete", #selector(NSText.delete(_:))),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("AutoFill Form", #selector(BrowserWindowController.autofillForm(_:)), "a", [.command, .shift]),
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
            textMenu("Spelling and Grammar", [("Show Spelling and Grammar", "showGuessPanel:", .command),
                                              ("Check Document Now", "checkSpelling:", .command), nil,
                                              ("Check Spelling While Typing", "toggleContinuousSpellChecking:", []),
                                              ("Check Grammar With Spelling", "toggleGrammarChecking:", []),
                                              ("Correct Spelling Automatically", "toggleAutomaticSpellingCorrection:", [])]),
            textMenu("Substitutions", [("Show Substitutions", "orderFrontSubstitutionsPanel:", []), nil,
                                       ("Smart Copy/Paste", "toggleSmartInsertDelete:", []),
                                       ("Smart Quotes", "toggleAutomaticQuoteSubstitution:", []),
                                       ("Smart Dashes", "toggleAutomaticDashSubstitution:", []),
                                       ("Smart Links", "toggleAutomaticLinkDetection:", []),
                                       ("Text Replacement", "toggleAutomaticTextReplacement:", [])]),
            textMenu("Transformations", [("Make Upper Case", "uppercaseWord:", []), ("Make Lower Case", "lowercaseWord:", []),
                                         ("Capitalise", "capitalizeWord:", [])]),
            textMenu("Speech", [("Start Speaking", "startSpeaking:", []), ("Stop Speaking", "stopSpeaking:", [])]),
        ])
        menu("View", [
            item("Stop", #selector(BrowserWindowController.stopLoading(_:)), "."),
            item("Reload Page", #selector(BrowserWindowController.reloadPage(_:)), "r"),
            .separator(),
            item("Actual Size", #selector(BrowserWindowController.actualSize(_:)), "0"),
            item("Zoom In", #selector(BrowserWindowController.zoomIn(_:)), "+"),
            hiddenShortcut(item("Zoom In", #selector(BrowserWindowController.zoomIn(_:)), "=")),   // ⌘= too, as in Safari
            item("Zoom Out", #selector(BrowserWindowController.zoomOut(_:)), "-"),
            .separator(),
            item("Hide Sidebar", #selector(BrowserWindowController.toggleTabSidebar(_:)), "l", [.command, .shift]),
            item("Compact Mode", #selector(BrowserWindowController.toggleCompactMode(_:)), "c", [.command, .control]),
            item("Split View", #selector(BrowserWindowController.toggleSplitView(_:)), "s", [.command, .control]),
            filledMenu("Tab Layout", .tabLayout),
            item("Always Show Tab Bar", #selector(AppDelegate.toggleAlwaysShowTabBar(_:))),
            item("Show Favourites Bar", #selector(AppDelegate.toggleFavouritesBar(_:)), "b", [.command, .shift]),
            item("Show Reader", #selector(BrowserWindowController.toggleReader(_:)), "r", [.command, .shift]),
            item("Translate Page", #selector(BrowserWindowController.translatePage(_:))),
            item("Hide an Element…", #selector(BrowserWindowController.hideElement(_:))),
            item("Show Downloads", #selector(BrowserWindowController.showDownloads(_:)), "l", [.command, .option]),
            item("Show Web Inspector", #selector(BrowserWindowController.showWebInspector(_:)), "i", [.command, .option]),
            .separator(),
            own("Always Show Toolbar in Full Screen", #selector(MenuFiller.toggleToolbarInFullScreen(_:))),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        menu("History", [
            item("Show All History", #selector(AppDelegate.showAllHistory(_:)), "y"),
            .separator(),
            item("Back", #selector(BrowserWindowController.goBack(_:)), "["),
            item("Forward", #selector(BrowserWindowController.goForward(_:)), "]"),
            item("Home", #selector(BrowserWindowController.goHome(_:)), "h", [.command, .shift]),
            .separator(),
            filledMenu("Recently Closed", .recentlyClosed),
            item("Reopen Last Closed Tab", #selector(BrowserWindowController.reopenClosedTab(_:)), "t", [.command, .shift]),
            own("Reopen Last Closed Window", #selector(MenuFiller.reopenLastClosedWindow(_:))),
            own("Reopen All Windows from Last Session", #selector(MenuFiller.reopenLastSession(_:))),
            {
                // Today's pages and the days before go in after this, as the menu opens.
                let mark = NSMenuItem.separator()
                mark.tag = MenuFiller.historyMarkTag
                return mark
            }(),
            item("Shred Site Data…", #selector(BrowserWindowController.shredSiteData(_:)), "\u{8}", [.command, .shift]),
            item("Clear History…", #selector(AppDelegate.clearHistory(_:))),
        ], filled: .history)
        menu("Bookmarks", [
            item("Show Start Page", #selector(BrowserWindowController.showStartPage(_:))),
            .separator(),
            item("Show Bookmarks", #selector(BrowserWindowController.toggleSidebarLibrary(_:))),
            item("Edit Bookmarks", #selector(AppDelegate.showAllBookmarks(_:)), "b", [.command, .option]),
            .separator(),
            item("Add Bookmark", #selector(BrowserWindowController.addBookmark(_:)), "d"),
            item("Add Bookmarks for Open Tabs…", #selector(BrowserWindowController.addBookmarksForOpenTabs(_:))),
            item("Add Bookmark Folder…", #selector(BrowserWindowController.addBookmarkFolder(_:))),
            .separator(),
            item("Add to Save4Later", #selector(BrowserWindowController.addToSave4Later(_:)), "d", [.command, .shift]),
            item("Show Save4Later", #selector(BrowserWindowController.showSave4Later(_:)), "2", [.command, .control]),
            .separator(),
            filledMenu("Favourites", .favourites),
        ] + (1...9).map { n in   // ⌥⌘1–⌥⌘9 open that favourite (Settings › Tabs)
            hiddenShortcut(item("Favourite \(n)", #selector(BrowserWindowController.openFavouriteByNumber(_:)), "\(n)", [.command, .option], tag: n))
        })
        var windowItems: [NSMenuItem] = [
            item("Minimise", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("The Vault", #selector(AppDelegate.showTheVault(_:)), "v", [.command, .option]),
            item("Add a Trial Reminder…", #selector(BrowserWindowController.addTrialReminder(_:))),
            item("Keep a Receipt…", #selector(BrowserWindowController.addReceiptByHand(_:))),
            .separator(),
            item("Show Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "[", [.command, .shift]),
            item("Show Next Tab", #selector(BrowserWindowController.nextTab(_:)), "]", [.command, .shift]),
            // ⌃Tab and ⌃⇧Tab as in Safari: they work without cluttering the menu.
            hiddenShortcut(item("Show Next Tab", #selector(BrowserWindowController.nextTab(_:)), "\t", .control)),
            // ⇧Tab arrives as the back-tab character; plain Tab too, in case a keyboard sends that.
            hiddenShortcut(item("Show Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "\u{19}", [.control, .shift])),
            hiddenShortcut(item("Show Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "\t", [.control, .shift])),
            item("Duplicate Tab", #selector(BrowserWindowController.duplicateTab(_:))),
            item("Pin Tab", #selector(BrowserWindowController.togglePinTab(_:)), "p", [.command, .control]),
            item("New Folder…", #selector(BrowserWindowController.newTabFolder(_:))),
            item("Mute Tab", #selector(BrowserWindowController.toggleMuteTab(_:))),
            {
                // Throw this tab until a time, and what's away (filled as it opens).
                let item = NSMenuItem(title: "Boomerang", action: nil, keyEquivalent: "")
                let sub = NSMenu(title: "Boomerang")
                sub.delegate = BoomerangMenuFiller.shared
                item.submenu = sub
                return item
            }(),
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
        menu("Help", [own("Ufolio Browser Help", #selector(MenuFiller.showHelp(_:)), "?")])
        NSApp.helpMenu = main.items.last?.submenu   // macOS adds its search of every menu
        if #available(macOS 26.0, *) { addSymbols(to: main) }
        return main
    }

    static func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.tag = tag
        return i
    }

    /// A symbol beside each command, as macOS 26's own menus have (earlier, menus have none).
    private static func addSymbols(to menu: NSMenu) {
        for item in menu.items {
            if item.image == nil, let name = symbols[item.title] {
                item.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            }
            // Pages filled in as a menu opens bring their own icons.
            if let sub = item.submenu { addSymbols(to: sub) }
        }
    }

    private static let symbols: [String: String] = [
        "About Ufolio Browser": "info.circle", "Check for Updates…": "arrow.triangle.2.circlepath", "Settings…": "gearshape",
        "Hide Ufolio Browser": "eye.slash", "Quit Ufolio Browser": "power",
        "New Window": "plus", "New Private Window": "eyeglasses", "New Window in Profile": "person.crop.rectangle.stack",
        "New Tab": "plus.square", "Open File…": "doc", "Open Location…": "globe", "Import from Arc…": "square.and.arrow.down",
        "Close Tab": "xmark.square", "Close Window": "xmark", "Close All Windows": "xmark.rectangle",
        "Save As…": "square.and.arrow.down.on.square", "Share…": "square.and.arrow.up", "Export as PDF…": "doc.richtext", "Print…": "printer",
        "Undo": "arrow.uturn.backward", "Redo": "arrow.uturn.forward", "Cut": "scissors", "Copy": "doc.on.doc", "Paste": "doc.on.clipboard",
        "Paste and Match Style": "doc.on.clipboard.fill", "Paste and Go": "arrow.right.doc.on.clipboard", "Delete": "trash",
        "Select All": "character.textbox", "AutoFill Form": "rectangle.and.pencil.and.ellipsis", "Find": "magnifyingglass",
        "Spelling and Grammar": "textformat.abc", "Substitutions": "arrow.2.squarepath", "Transformations": "textformat.size",
        "Speech": "waveform",
        "Stop": "xmark", "Reload Page": "arrow.clockwise", "Actual Size": "1.magnifyingglass", "Zoom In": "plus.magnifyingglass",
        "Zoom Out": "minus.magnifyingglass", "Hide Sidebar": "sidebar.left", "Compact Mode": "rectangle.compress.vertical",
        "Split View": "rectangle.split.2x1", "Tab Layout": "rectangle.3.group", "Always Show Tab Bar": "menubar.rectangle",
        "Show Favourites Bar": "star", "Hide an Element…": "eye.slash", "Show Downloads": "arrow.down.circle", "The Vault": "lock.shield",
        "Show Web Inspector": "hammer", "Always Show Toolbar in Full Screen": "menubar.dock.rectangle",
        "Enter Full Screen": "arrow.up.left.and.arrow.down.right",
        "Show All History": "clock", "Back": "chevron.left", "Forward": "chevron.right", "Home": "house",
        "Recently Closed": "clock.arrow.circlepath", "Reopen Last Closed Tab": "arrow.uturn.backward.square",
        "Reopen Last Closed Window": "macwindow", "Reopen All Windows from Last Session": "macwindow.on.rectangle",
        "Shred Site Data…": "flame", "Clear History…": "trash",
        "Show Start Page": "square.grid.3x3", "Show Bookmarks": "book", "Edit Bookmarks": "pencil",
        "Show Reader": "doc.plaintext", "Translate Page": "translate", "Add to Save4Later": "tray.and.arrow.down",
        "Show Save4Later": "tray.full", "Add Bookmark": "book.badge.plus", "Add Bookmarks for Open Tabs…": "rectangle.stack.badge.plus",
        "Add Bookmark Folder…": "folder.badge.plus", "Favourites": "star",
        "Minimise": "minus", "Zoom": "square.resize", "Show Previous Tab": "chevron.backward.square", "Show Next Tab": "chevron.forward.square",
        "Duplicate Tab": "plus.square.on.square", "Mute Tab": "speaker.slash", "Boomerang": "arrow.uturn.left", "Add a Trial Reminder…": "bell", "Keep a Receipt…": "bag", "Move Tab to New Window": "macwindow.badge.plus",
        "Merge All Windows": "rectangle.stack", "Orbits": "circle.hexagongrid", "Pin Tab": "pin", "New Folder…": "folder.badge.plus", "Bring All to Front": "square.2.layers.3d",
        "Ufolio Browser Help": "questionmark.circle",
    ]
}
