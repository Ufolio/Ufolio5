import AppKit
import WebKit

/// Tells running extensions what the browser is doing. Safe to call on any macOS: before 15.4
/// (no WebKit extension system) every call does nothing.
@MainActor
enum ExtensionEvents {
    private static var active: Bool { !ExtensionStore.shared.installed.isEmpty && Live.isOn("extensions") }

    static func attach(_ config: WKWebViewConfiguration) {
        guard active, #available(macOS 15.4, *) else { return }
        config.webExtensionController = ExtensionManager.shared.controller
    }
    static func launch() {
        guard active, #available(macOS 15.4, *) else { return }
        ExtensionManager.shared.loadAll()
    }
    static func windowOpened(_ window: BrowserWindowController) {
        guard active, window.isPersonalWindow, #available(macOS 15.4, *) else { return }
        ExtensionManager.shared.windowOpened(window)
    }
    static func windowClosed(_ window: BrowserWindowController) {
        guard window.isPersonalWindow, #available(macOS 15.4, *) else { return }
        if active { ExtensionManager.shared.windowClosed(window) }
        // Extensions off for now: WebKit isn't told, but the window is still forgotten, or a new
        // window at the same address would be taken for it and never announced.
        else if ExtensionManager.isCreated { ExtensionManager.shared.forget(window) }
    }
    static func tabOpened(_ id: TabID, in window: BrowserWindowController) {
        guard active, window.isPersonalWindow, #available(macOS 15.4, *) else { return }
        ExtensionManager.shared.controller.didOpenTab(window.extensionTab(id))
    }
    static func tabClosed(_ id: TabID, in window: BrowserWindowController) {
        guard active, window.isPersonalWindow, #available(macOS 15.4, *) else { return }
        ExtensionManager.shared.controller.didCloseTab(window.extensionTab(id), windowIsClosing: false)
    }
    static func tabActivated(_ id: TabID, previous: TabID?, in window: BrowserWindowController) {
        guard active, window.isPersonalWindow, #available(macOS 15.4, *) else { return }
        ExtensionManager.shared.controller.didActivateTab(window.extensionTab(id), previousActiveTab: previous.map(window.extensionTab))
    }
    static func tabChanged(_ id: TabID, in window: BrowserWindowController) {
        guard active, window.isPersonalWindow, #available(macOS 15.4, *) else { return }
        ExtensionManager.shared.controller.didChangeTabProperties([.URL, .title, .loading], for: window.extensionTab(id))
    }
}

/// A tab as extensions see it (v5's tabs are plain values, so each gets a small stand-in object).
@MainActor
final class ExtensionTab: NSObject {
    let id: TabID
    weak var window: BrowserWindowController?
    init(id: TabID, window: BrowserWindowController) { self.id = id; self.window = window }
}

/// Runs extensions with WebKit's own extension system (as Safari) and connects them to Ufolio's
/// windows, tabs, toolbar and pop-ups.
@available(macOS 15.4, *)
@MainActor
final class ExtensionManager: NSObject, ObservableObject, WKWebExtensionControllerDelegate {
    static let shared = ExtensionManager()

    let controller = WKWebExtensionController()
    @Published private(set) var contexts: [String: WKWebExtensionContext] = [:]
    /// Why an extension that's switched on isn't running, for Settings (it was only in the log).
    @Published private(set) var problems: [String: String] = [:]
    private var announced: Set<ObjectIdentifier> = []
    /// Extensions part-way through loading (a second load of the same one used to fail).
    private var loading: Set<String> = []
    /// Loading ones unloaded meanwhile (an update replaced their files), and the copy to load instead.
    private var staleLoads: Set<String> = []
    private var reloadAfter: [String: InstalledExtension] = [:]
    /// What an extension asks for beyond what you agreed to when you added it (an update of its
    /// app can quietly ask for more): not granted, and you're asked when you next use it.
    private var unapproved: [String: (permissions: Set<WKWebExtension.Permission>, patterns: Set<WKWebExtension.MatchPattern>)] = [:]

    /// Whether extensions have been started this run (nothing to forget if not).
    private(set) static var isCreated = false

    private override init() {
        super.init()
        controller.delegate = self
        Self.isCreated = true
    }

    /// Only Personal windows that aren't private are shown to extensions.
    private var windows: [BrowserWindowController] { (AppDelegate.shared?.allWindows ?? []).filter(\.isPersonalWindow) }
    /// The front window, if extensions see it; else the last one they do. (Any front window, a
    /// Work profile's say, got an extension's new tabs and options page in another profile.)
    private var front: BrowserWindowController? {
        AppDelegate.shared?.frontNormalWindow.flatMap { $0.isPersonalWindow ? $0 : nil } ?? windows.last
    }

    func loadAll() {
        for ext in ExtensionStore.shared.installed where ext.enabled { Task { await load(ext) } }
    }

    func load(_ record: InstalledExtension) async {
        guard contexts[record.id] == nil else { return }
        guard loading.insert(record.id).inserted else {
            // An update arriving while the old copy is still loading: loaded once that finishes.
            if staleLoads.contains(record.id) { reloadAfter[record.id] = record }
            return
        }
        defer {
            loading.remove(record.id)
            // Unloaded (updated) while it loaded: the copy just loaded is the old one. It used to
            // keep running, and the update only took effect after a relaunch.
            if staleLoads.remove(record.id) != nil {
                unload(record.id)
                if let next = reloadAfter.removeValue(forKey: record.id) { Task { await self.load(next) } }
            }
        }
        do {
            let ext: WKWebExtension
            if let appex = record.safariBundleURL {
                guard let bundle = Bundle(url: appex) else { throw ExtensionError("Its app is no longer installed.") }
                ext = try await WKWebExtension(appExtensionBundle: bundle)
            } else {
                ext = try await WKWebExtension(resourceBaseURL: ExtensionStore.shared.directory(for: record))
            }
            let context = WKWebExtensionContext(for: ext)
            context.uniqueIdentifier = record.id
            // Only what you saw and accepted when you added it. Anything more it asks for now (after
            // an update) waits until you say yes.
            let approved = ExtensionStore.shared.grantedAccess(for: record.id, requested: (
                ext.requestedPermissions.map(\.rawValue), ext.allRequestedMatchPatterns.map(\.string)))
            let extraPermissions = ext.requestedPermissions.filter { !approved.permissions.contains($0.rawValue) }
            let extraPatterns = ext.allRequestedMatchPatterns.filter { !approved.patterns.contains($0.string) }
            for permission in ext.requestedPermissions.subtracting(extraPermissions) { context.setPermissionStatus(.grantedExplicitly, for: permission) }
            for pattern in ext.allRequestedMatchPatterns.subtracting(extraPatterns) { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
            // Optional access you allowed when it asked while running: it had to ask again after every relaunch.
            for permission in ext.optionalPermissions where approved.permissions.contains(permission.rawValue) {
                context.setPermissionStatus(.grantedExplicitly, for: permission)
            }
            // Sites you allowed it on when it asked (optional access, or "Allow on this site?") too.
            let required = Set(ext.allRequestedMatchPatterns.map(\.string))
            for text in approved.patterns where !required.contains(text) {
                if let pattern = try? WKWebExtension.MatchPattern(string: text) { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
            }
            if extraPermissions.isEmpty && extraPatterns.isEmpty {
                unapproved[record.id] = nil
            } else {
                unapproved[record.id] = (extraPermissions, extraPatterns)
                // As an argument, not the format: a "%" in the extension's name or a site pattern was read as one, and could crash.
                NSLog("%@", "Ufolio: \(record.name) now asks for more access than you agreed to; not granted until you allow it: \((extraPermissions.map(\.rawValue) + extraPatterns.map(\.string)).sorted())")
            }
            // Turned off or removed while it was loading: it stays off (it used to run until relaunch).
            guard ExtensionStore.shared.installed.contains(where: { $0.id == record.id && $0.enabled }) else { return }
            try controller.load(context)
            contexts[record.id] = context
            if problems[record.id] != nil { problems[record.id] = nil }
            for window in windows {
                window.rebuildForExtensions()
                if announced.contains(ObjectIdentifier(window)) {
                    // Only the new extension hears about tabs already open: the others were told before.
                    for tab in window.tabs.tabs { context.didOpenTab(window.extensionTab(tab.id)) }
                } else {
                    windowOpened(window)
                }
            }
        } catch {
            NSLog("%@", "Ufolio: couldn't load extension \(record.name): \(error)")   // as an argument: a "%" in its name was read as a format
            problems[record.id] = error.localizedDescription
        }
    }

    func unload(_ id: String) {
        unapproved[id] = nil
        if problems[id] != nil { problems[id] = nil }
        if loading.contains(id) { staleLoads.insert(id) }
        guard let context = contexts.removeValue(forKey: id) else { return }
        try? controller.unload(context)
    }

    /// An extension removed: what it saved goes too (kept by its id, it came back if the extension was added again).
    func forgetData(of id: String) {
        let types: Set<WKWebExtension.DataType> = [.local, .session, .synchronized]
        controller.fetchDataRecords(ofTypes: types) { [controller] records in
            let mine = records.filter { $0.uniqueIdentifier == id }
            if !mine.isEmpty { controller.removeData(ofTypes: types, from: mine) {} }
        }
    }

    /// Shows what an extension wants before it's added, as Safari and Chrome do.
    func confirmInstall(_ ext: WKWebExtension, name raw: String) async -> Bool {
        let name = ExtensionName.shown(raw, or: "Extension")
        let lines = accessLines(permissions: ext.requestedPermissions, patterns: ext.allRequestedMatchPatterns)
        let message = lines.isEmpty ? "This extension doesn’t ask for any special access."
            : "It will be able to:\n" + lines.map { "• " + $0 }.joined(separator: "\n")
        return ask(title: Live.text("extensions.add.title", "Add “\(name)” to Ufolio?", ["name": name]), message: message,
                   yes: Live.text("extensions.add.button", "Add Extension"), icon: ext.icon(for: CGSize(width: 64, height: 64)))
    }

    /// What access means, in words (for adding an extension, and for an update that wants more).
    private func accessLines(permissions: Set<WKWebExtension.Permission>, patterns matchPatterns: Set<WKWebExtension.MatchPattern>) -> [String] {
        var lines: [String] = []
        let patterns = matchPatterns.map(\.string).sorted()
        if patterns.contains(where: { $0 == "<all_urls>" || $0.hasPrefix("*://*/") || $0.hasPrefix("http://*/") || $0.hasPrefix("https://*/") }) {
            lines.append("Read and change all your data on all websites")
        } else if !patterns.isEmpty {
            let hosts = patterns.prefix(4).map { $0.replacingOccurrences(of: "*://", with: "").replacingOccurrences(of: "/*", with: "") }
            lines.append("Read and change your data on " + hosts.joined(separator: ", ") + (patterns.count > 4 ? " and more" : ""))
        }
        let readable: [String: String] = [
            "tabs": "Read your browsing activity", "history": "Read and change your browsing history",
            "bookmarks": "Read and change your bookmarks", "cookies": "Read and change cookies",
            "downloads": "Manage your downloads", "clipboardRead": "Read what you copy",
            "clipboardWrite": "Change what you copy", "webNavigation": "See the pages you visit",
            "nativeMessaging": "Talk to other apps on your Mac", "notifications": "Show notifications",
            // Neither needs any site's access: one asking for nothing else was added as asking for no special access.
            "declarativeNetRequest": "Block content on any page", "declarativeNetRequestFeedback": "Read your browsing history",
        ]
        for permission in permissions.map(\.rawValue).sorted() {
            if let text = readable[permission] { lines.append(text) }
        }
        return lines
    }

    /// An extension that now wants more than you agreed to (see `unapproved`): asked when you use
    /// it. Yes grants it and remembers; no leaves it without, and it asks again after a relaunch.
    private func askForMoreAccess(_ id: String, context: WKWebExtensionContext) {
        guard let extra = unapproved.removeValue(forKey: id) else { return }
        let name = ExtensionName.shown(context.webExtension.displayName, or: "This extension")
        var lines = accessLines(permissions: extra.permissions, patterns: extra.patterns)
        if lines.isEmpty { lines = (extra.permissions.map(\.rawValue) + extra.patterns.map(\.string)).sorted() }
        guard ask(title: "“\(name)” wants more access since it was updated",
                  message: "It’s now asking to:\n" + lines.map { "• " + $0 }.joined(separator: "\n"),
                  yes: "Allow", icon: context.webExtension.icon(for: CGSize(width: 64, height: 64))) else { return }
        for permission in extra.permissions { context.setPermissionStatus(.grantedExplicitly, for: permission) }
        for pattern in extra.patterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
        ExtensionStore.shared.addGrantedAccess(for: id, permissions: extra.permissions.map(\.rawValue), patterns: extra.patterns.map(\.string))
    }

    /// A native alert (on the front window when there is one).
    private func ask(title: String, message: String, yes: String, icon: NSImage?) -> Bool {
        let alert = UfolioAlert()
        alert.messageText = title
        alert.informativeText = message
        if let icon { alert.icon = icon }
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// The toolbar's Extensions button: the extension's pop-up, or its action.
    func performAction(_ id: String) {
        guard let context = contexts[id], let window = front else { return }
        askForMoreAccess(id, context: context)
        context.performAction(for: window.tabs.selectedID.map(window.extensionTab))
    }

    func windowOpened(_ window: BrowserWindowController) {
        guard announced.insert(ObjectIdentifier(window)).inserted else { return }
        controller.didOpenWindow(window)
        for tab in window.tabs.tabs { controller.didOpenTab(window.extensionTab(tab.id)) }
        if let selected = window.tabs.selectedID { controller.didActivateTab(window.extensionTab(selected), previousActiveTab: nil) }
    }

    func forget(_ window: BrowserWindowController) { announced.remove(ObjectIdentifier(window)) }

    func windowClosed(_ window: BrowserWindowController) {
        guard announced.remove(ObjectIdentifier(window)) != nil else { return }
        for tab in window.tabs.tabs { controller.didCloseTab(window.extensionTab(tab.id), windowIsClosing: true) }
        controller.didCloseWindow(window)
    }

    /// The only addresses an extension may open or load: web pages and extension pages.
    static func allowedToOpen(_ url: URL) -> Bool {
        ["http", "https", "webkit-extension"].contains(url.scheme?.lowercased() ?? "")
    }

    // MARK: WKWebExtensionControllerDelegate

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        let front = self.front
        // Minimised ones too: they're still open (windows.getAll left them out, and their tabs with them).
        return (front.map { [$0] } ?? []) + windows.filter { $0 !== front && ($0.window?.isVisible == true || $0.window?.isMiniaturized == true) }
    }

    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        front
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        // A javascript: or file: address is refused, as tabs.update does: it got a blank tab and was told it had worked.
        if let address = configuration.url, !Self.allowedToOpen(address) {
            completionHandler(nil, ExtensionError("That address can’t be opened by an extension."))
            return
        }
        let url = configuration.url
        // No window open: one opens with it (the extension was told nothing, and no tab came).
        // The window it asked for, while it's still open: a tab for another window opened in the front one.
        let asked = configuration.window as? BrowserWindowController
        guard let window = windows.first(where: { $0 === asked }) ?? front else {
            let made = AppDelegate.shared?.openWindow([url])
            completionHandler(made.flatMap { made in made.tabs.selectedID.map(made.extensionTab) }, nil)
            return
        }
        let id = window.openTab(url, select: configuration.shouldBeActive)
        completionHandler(window.extensionTab(id), nil)
    }

    /// windows.create: a new window with the pages (web and extension pages only), in Personal.
    func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        // A private window asked for ("open in incognito"): extensions don't run in those, and it opened as an ordinary
        // one, with its pages kept in History.
        guard !configuration.shouldBePrivate else {
            completionHandler(nil, ExtensionError("Extensions can’t open private windows in Ufolio."))
            return
        }
        let urls = configuration.tabURLs.filter(Self.allowedToOpen).prefix(20)
        // Only javascript: or file: addresses asked for: refused like a tab's, not an empty window said to have worked.
        if urls.isEmpty && !configuration.tabURLs.isEmpty {
            completionHandler(nil, ExtensionError("That address can’t be opened by an extension."))
            return
        }
        let window = AppDelegate.shared?.openWindow(urls.isEmpty ? [nil] : Array(urls))
        completionHandler(window, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        // In a new window if none is open (Settings… in its menu did nothing then).
        if let url = extensionContext.optionsPageURL {
            if let front { front.openTab(url, select: true) } else { AppDelegate.shared?.openWindow([url]) }
        }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        let name = ExtensionName.shown(extensionContext.webExtension.displayName, or: "An extension")
        // In the same words as adding it. Patterns with no plain host (file pages, say) left the
        // question ending "access to:" and nothing after it.
        var lines = accessLines(permissions: [], patterns: matchPatterns)
        if lines.isEmpty { lines = ["Read and change your data on " + matchPatterns.map(\.string).sorted().prefix(4).joined(separator: ", ")] }
        let yes = ask(title: "“\(name)” wants access to more sites",
                      message: "It’s asking to:\n" + lines.map { "• " + $0 }.joined(separator: "\n"),
                      yes: "Allow", icon: extensionContext.webExtension.icon(for: CGSize(width: 64, height: 64)))
        // Kept, so it's still allowed after a relaunch.
        if yes { let id = extensionContext.uniqueIdentifier
            ExtensionStore.shared.addGrantedAccess(for: id, permissions: [], patterns: matchPatterns.map(\.string))
        }
        completionHandler(yes ? matchPatterns : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let name = ExtensionName.shown(extensionContext.webExtension.displayName, or: "An extension")
        // In words, as when it was added: it listed WebKit's own names ("webNavigation, clipboardRead").
        let described = permissions.filter { !accessLines(permissions: [$0], patterns: []).isEmpty }
        let lines = accessLines(permissions: described, patterns: []) + permissions.subtracting(described).map { "Use “\($0.rawValue)”" }.sorted()
        let yes = ask(title: "“\(name)” wants more access",
                      message: "It’s asking to:\n" + lines.map { "• " + $0 }.joined(separator: "\n"),
                      yes: "Allow", icon: extensionContext.webExtension.icon(for: CGSize(width: 64, height: 64)))
        if yes { let id = extensionContext.uniqueIdentifier
            ExtensionStore.shared.addGrantedAccess(for: id, permissions: permissions.map(\.rawValue), patterns: [])
        }
        completionHandler(yes ? permissions : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        let name = ExtensionName.shown(extensionContext.webExtension.displayName, or: "An extension")
        let hosts = Set(urls.compactMap { $0.host?.lowercased() })
        // Addresses with no host (a file on your Mac) are named in full: the question had nothing under it to say where.
        let places = hosts.isEmpty ? urls.map(\.absoluteString).sorted().prefix(4).map { String($0.prefix(120)) } : hosts.sorted()
        let yes = ask(title: "Allow “\(name)” on this site?", message: places.joined(separator: ", "),
                      yes: "Allow", icon: extensionContext.webExtension.icon(for: CGSize(width: 64, height: 64)))
        // Kept, as the other answers are: it was asked again after every relaunch.
        if yes, !hosts.isEmpty {
            ExtensionStore.shared.addGrantedAccess(for: extensionContext.uniqueIdentifier, permissions: [],
                                                   patterns: hosts.sorted().map { "*://\($0)/*" })
        }
        completionHandler(yes ? urls : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        objectWillChange.send()
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let popover = action.popupPopover else { completionHandler(nil); return }
        if let anchor = front?.extensionsButtonView, anchor.window != nil {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else if let view = front?.window?.contentView {
            popover.show(relativeTo: NSRect(x: view.bounds.maxX - 60, y: view.bounds.maxY - 10, width: 1, height: 1), of: view, preferredEdge: .minY)
        }
        completionHandler(nil)
    }
}

// MARK: Ufolio's windows and tabs, as extensions see them

@available(macOS 15.4, *)
extension BrowserWindowController: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs.tabs.map { extensionTab($0.id) } }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { tabs.selectedID.map(extensionTab) }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    /// Minimised or full screen as it is (every window said "normal").
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        if window?.isMiniaturized == true { return .minimized }
        if window?.styleMask.contains(.fullScreen) == true { return .fullscreen }
        return .normal
    }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect { window?.frame ?? .zero }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { window?.screen?.frame ?? .zero }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.makeKeyAndOrderFront(nil)
        completionHandler(nil)
    }
}

@available(macOS 15.4, *)
extension ExtensionTab: WKWebExtensionTab {
    private var state: TabState? { window?.tabs.tabs.first { $0.id == id } }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { window }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { window?.tabs.index(of: id) ?? 0 }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { window?.webView(for: id) }
    func title(for context: WKWebExtensionContext) -> String? { state?.title }
    func url(for context: WKWebExtensionContext) -> URL? { state?.url }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(window?.webView(for: id)?.isLoading ?? false) }
    /// Pinned, playing and muted as they are: every tab was told as none of them, so one that closes all but pinned
    /// tabs closed those too.
    func isPinned(for context: WKWebExtensionContext) -> Bool { state?.pinnedPage != nil }
    func isPlayingAudio(for context: WKWebExtensionContext) -> Bool { state?.audio == .playing }
    func isMuted(for context: WKWebExtensionContext) -> Bool { state?.audio == .muted }
    func isSelected(for context: WKWebExtensionContext) -> Bool { window?.tabs.selectedID == id }
    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.select(id)
        completionHandler(nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.closeTab(id)
        completionHandler(nil)
    }
    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        // Web and extension pages only: a javascript: address would run in the page.
        guard ExtensionManager.allowedToOpen(url) else {
            completionHandler(ExtensionError("That address can’t be opened by an extension."))
            return
        }
        // tabs.update loads in place; a sleeping tab is woken to load, staying in the background.
        if let window {
            if window.webView(for: id) == nil { window.wakeInBackground(id) }
            window.webView(for: id, going: url)?.load(URLRequest(url: url))
        }
        completionHandler(nil)
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if let webView = window?.webView(for: id) {
            if fromOrigin, webView.backForwardList.currentItem != nil { webView.reloadFromOrigin() } else { window?.reloadTab(id) }
        } else { window?.wakeInBackground(id) }
        completionHandler(nil)
    }
}
