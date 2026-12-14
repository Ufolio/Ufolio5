import AppKit
import WebKit

@main
enum UfolioApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [BrowserWindowController] = []
    static var shared: AppDelegate? { NSApp.delegate as? AppDelegate }
    var allWindows: [BrowserWindowController] { windows }
    /// The frontmost browser window, even when Settings or the Library is in front of it.
    var frontWindow: BrowserWindowController? { frontmost { _ in true } ?? windows.last }
    /// The front normal window: where links from other apps, Sync's tabs and the Library open
    /// (never into Private Browsing, as in Safari). The windows list runs oldest first.
    var frontNormalWindow: BrowserWindowController? {
        frontmost { !$0.isPrivate } ?? windows.last { !$0.isPrivate }
    }
    /// Browser windows in screen order (front first), the first that fits.
    private func frontmost(where fits: (BrowserWindowController) -> Bool) -> BrowserWindowController? {
        for window in NSApp.orderedWindows {
            if let match = windows.first(where: { $0.window === window && fits($0) }) { return match }
        }
        return nil
    }
    /// Settings › Performance › Sleep Background Tabs.
    func sleepBackgroundTabs() { windows.forEach { $0.sleepTabs(keepRecent: 0, idleAfter: 0) } }
    private var launched = false
    private var pendingURLs: [URL] = []
    private var memoryWatch: DispatchSourceMemoryPressure?
    private var memoryLimitTimer: Timer?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before anything opens: links that launch Ufolio arrive before didFinishLaunching.
        Prefs.register()
        // Ufolio follows the Mac's light or dark look; it has no setting of its own any more.
        UserDefaults.standard.removeObject(forKey: "appearance")
        Rollback.checkAtLaunch()   // before any window: if this version failed to start twice, offer the previous one
        ContentBlocker.shared.prepare()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        HaGeZi.retireHushlist()
        ContentBlocker.shared.startListUpdates()
        YouTubeAds.startUpdates()
        RemoteRules.shared.startUpdates()   // Force Field's rules pack from GitHub
        NSApp.mainMenu = MainMenu.make()
        #if UFOLIO_TESTS
        if let i = CommandLine.arguments.firstIndex(of: "--measure-scroll"), i + 1 < CommandLine.arguments.count,
           let url = URL(string: CommandLine.arguments[i + 1]) {
            measureScroll(url)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--measure-glide"), i + 1 < CommandLine.arguments.count,
           let url = URL(string: CommandLine.arguments[i + 1]) {
            let meter = GlideMeter(url: url, outPath: i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : nil)
            glideMeter = meter
            meter.start()
            return
        }
        #endif
        launched = true
        watchMemory()
        watchLeaving()
        LivePack.shared.startUpdates()   // PushQuick (see LivePack.swift)
        _ = HistoryStore.shared           // read in the background now, ready for Sync and suggestions
        ForgetOnClose.start()   // sites left open at the last quit are cleared first
        UfolioSync.shared.start()
        Updater.shared.start()
        UpdateGate.shared.start()
        ExtensionEvents.launch()
        AutofillCenter.launch()   // Passwords & AutoFill: the vault read ahead, in the background
        let restored = restoreLastSession()
        if !pendingURLs.isEmpty { application(NSApp, open: pendingURLs); pendingURLs = [] } else if !restored { newWindow(nil) }
        SetupGuide.showIfNeeded()   // over the first window, the first time Ufolio opens
        keepSessionSaved()
        CacheWarmer.warmAtLaunch()   // Head Start: Favourites and most-visited sites into the cache
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Only Settings or the Library open counts as none: a browser window opens.
        if !flag || windows.isEmpty { newWindow(nil) }
        return true
    }

    /// Links opened from other apps (and `open -a Ufolio url`) open in a new tab of the front
    /// normal window (a private window is left alone, as in Safari).
    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else { pendingURLs += urls; return }   // opened once launch has finished
        guard let front = frontNormalWindow else {
            openWindow(urls)
            return
        }
        // Several links at once (from Finder, or another app; macOS often hands them over one by
        // one, a moment apart): the first is shown, the rest go in behind it in their order, the
        // next few loading ready and the others waiting asleep until you get to them.
        let now = Date()
        var burst = linkBurst.flatMap { $0.window === front && now.timeIntervalSince($0.at) < TabSleepPolicy.burstWindow ? $0 : nil }
        var rest = urls[...]
        // A link from another app goes into an empty New Tab rather than leaving one behind, as Safari does.
        if burst == nil, let first = rest.first, ["http", "https"].contains(first.scheme?.lowercased() ?? ""),
           front.selectedTabIsEmpty, let shown = front.tabs.selectedID {
            front.go(to: first.absoluteString)
            rest = rest.dropFirst()
            burst = LinkBurst(window: front, last: shown, behind: 0, at: now)
        }
        for url in rest {
            if let b = burst {
                let id = front.openTab(url, select: false, after: b.last, asleep: b.behind >= TabSleepPolicy.batchAwake)
                burst = LinkBurst(window: front, last: id, behind: b.behind + 1, at: now)
            } else {
                burst = LinkBurst(window: front, last: front.openTab(url, select: true), behind: 0, at: now)
            }
        }
        linkBurst = burst
    }

    /// Links arriving together: the window, the last tab opened, how many are behind the one shown.
    private struct LinkBurst {
        weak var window: BrowserWindowController?
        var last: TabID
        var behind: Int
        var at: Date
    }
    private var linkBurst: LinkBurst?

    /// Picture in Picture when you leave Ufolio (another app, or the window minimised), and back
    /// when you return.
    // MARK: Last session

    private var savedSession: SavedSession?
    private var sessionTimer: Timer?
    /// Session.json is there but couldn't be opened (locked, iCloud not ready…). It isn't saved
    /// this run, or the fresh window opened instead would be written over your real session.
    private var sessionUnreadable = false

    /// Settings › General › Ufolio opens with: All windows from last session.
    private func restoreLastSession() -> Bool {
        bringUfolio2Tabs()
        // Read whatever the setting, so a session that couldn't be opened is never saved over.
        let read = SavedSession.read()
        if case .unreadable = read {
            sessionUnreadable = true
            NSLog("Ufolio: the last session couldn't be opened; it won't be saved over until Ufolio is opened again")
        }
        guard Prefs.string(Prefs.opensWith) == "lastSession", !Prefs.bool(Prefs.autoShredOnQuit),
              case .found(let session) = read, !session.windows.isEmpty else { return false }
        savedSession = session
        for saved in session.windows {
            let profile = Prefs.bool(Prefs.profilesEnabled) ? saved.profile : Profiles.personalID
            openWindow([], profile: profile).restore(saved)
        }
        return true
    }

    /// The first launch after updating from Ufolio2: its pinned tabs become the first Orbit's
    /// pinned pages, and its other tabs (if it brought them back) become the saved session.
    private func bringUfolio2Tabs() {
        guard !FileManager.default.fileExists(atPath: SavedSession.file.path) else { return }
        let old = SavedSession.takeUfolio2Tabs(from: .standard)
        let orbits = ProfileSpace.personal.orbits
        let already = Set(orbits.resolve(OrbitStore.firstID).pinned.map(\.url))
        // An Orbit holds 24 pinned pages (and none are saved if Orbits.json couldn't be opened):
        // the rest come back as ordinary tabs, as the old keys are gone after this.
        var unpinned: [SavedSession.Tab] = []
        for page in old.pinned where !already.contains(page.url) {
            if orbits.unreadable || orbits.pin(page.url, title: page.title, to: OrbitStore.firstID) == nil {
                unpinned.append(SavedSession.Tab(url: page.url, title: page.title))
            }
        }
        var session = old.session
        if !unpinned.isEmpty {
            if session == nil || session!.windows.isEmpty {
                session = SavedSession(windows: [SavedSession.Window(profile: Profiles.personalID, tabs: unpinned, selected: 0, frame: "")])
            } else {
                session!.windows[0].tabs = unpinned + session!.windows[0].tabs
                session!.windows[0].selected += unpinned.count
            }
        }
        session?.save(waiting: true)
    }

    /// Your windows and tabs, written when they change (checked every half minute, and when you
    /// leave Ufolio), so even a crash loses little. Never while Shred on Quit is on.
    private func keepSessionSaved() {
        sessionTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        sessionTimer?.tolerance = 10
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSession() }
        }
    }

    private func saveSession(waiting: Bool = false) {
        guard launched else { return }
        if Prefs.bool(Prefs.autoShredOnQuit) {
            if savedSession != nil || FileManager.default.fileExists(atPath: SavedSession.file.path) {
                SavedSession.erase(waiting: waiting)
                savedSession = nil
            }
            return
        }
        guard !sessionUnreadable else { return }
        let session = SavedSession(windows: windows.compactMap(\.savedWindow))
        guard session != savedSession else { return }
        savedSession = session
        session.save(waiting: waiting)
    }

    private func watchLeaving() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windows.first { $0.window?.isMainWindow == true }?.appLeft() ?? self?.windows.last?.appLeft() }
        }
        center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.windows.first { $0.window === note.object as? NSWindow }?.appLeft() }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windows.filter { $0.window?.isMiniaturized == false }.forEach { $0.appReturned() } }
        }
        center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.windows.first { $0.window === note.object as? NSWindow }?.appReturned() }
        }
    }

    /// Settings › Performance › Clear page cache when Ufolio quits (sign-ins and cookies stay).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Rollback.launchSucceeded()   // quitting normally isn't a failed launch
        BookmarkStore.shared.saveNow(waiting: true)
        HistoryStore.shared.save(waiting: true)
        saveSession(waiting: true)
        PrivacyLog.shared.saveNow(waiting: true)
        BlockStats.shared.save()   // its counts save every 30 s; quitting would lose the rest
        let shred = Prefs.bool(Prefs.autoShredOnQuit), clearCache = Prefs.bool(Prefs.clearCacheOnQuit)
        guard shred || clearCache else { return .terminateNow }
        let once = QuitReply()
        let finish: @MainActor @Sendable () -> Void = { if !once.sent { once.sent = true; NSApp.reply(toApplicationShouldTerminate: true) } }
        // Never held up for long: quitting goes ahead after 4 seconds whatever is left.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: finish)
        let clearCacheThenFinish = {
            guard clearCache else { finish(); return }
            let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache]
            WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { finish() }
        }
        // Auto-shred: every site's data but the sites you keep.
        if shred { let keep = Shredder.kept; Shredder.remove(where: { !keep.contains($0) }, then: clearCacheThenFinish) }
        else { clearCacheThenFinish() }
        return .terminateLater
    }

    /// Short of memory: every window keeps only its last few tabs awake.
    private func watchMemory() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                let critical = source.data.contains(.critical)
                self?.windows.forEach { $0.memoryPressure(critical: critical) }
                // Critical: WebKit's in-memory cache of images and files goes too (pages reload them from disk).
                if critical { WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast) {} }
            }
        }
        source.resume()
        memoryWatch = source
        memoryLimitTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepWithinMemoryLimit() }
        }
        memoryLimitTimer?.tolerance = 10
    }

    /// Memory Saver, every 30 seconds: over the limit, background tabs sleep until Ufolio is back
    /// under it (see MemoryLimit). A tab sharing its page process with others counts a share of it.
    private func keepWithinMemoryLimit() {
        guard Prefs.bool(Prefs.memorySaver) else { return }
        let limit = MemoryLimit.bytes(chosenGB: Prefs.double(Prefs.memoryLimitGB), installed: ProcessInfo.processInfo.physicalMemory,
                                      share: PerformanceMode.current.memoryShare)
        let total = UInt64(max(0, MemoryUsage.now().bytes))
        guard total > limit else { return }
        windows.forEach { $0.headStart.discard() }   // a page loaded ahead is the first thing to go
        var owner: [TabID: BrowserWindowController] = [:]
        var entries: [(id: TabID, pid: pid_t, idle: TimeInterval)] = []
        for window in windows {
            for entry in window.memorySaverCandidates() { owner[entry.id] = window; entries.append(entry) }
        }
        var sharing: [pid_t: Int] = [:]
        for window in windows {
            for webView in window.container.webViews.values { sharing[WebKitExtras.processID(webView), default: 0] += 1 }
        }
        var footprints: [pid_t: Int64] = [:]
        let tabs = entries.map { entry -> (id: TabID, bytes: UInt64, idle: TimeInterval) in
            let process = footprints[entry.pid] ?? MemoryUsage.footprint(entry.pid)
            footprints[entry.pid] = process
            return (entry.id, UInt64(max(0, process)) / UInt64(max(1, sharing[entry.pid] ?? 1)), entry.idle)
        }
        let chosen = MemoryLimit.toSleep(tabs, total: total, limit: limit)
        for window in windows { window.sleepNow(chosen.filter { owner[$0] === window }) }
    }

    /// Show or Hide Favourites Bar, as Safari words it.
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAlwaysShowTabBar(_:)) {
            item.state = Prefs.bool(Prefs.alwaysShowTabBar) ? .on : .off
            return TabLayout.current() != .side   // tabs down the side have no tab bar
        }
        if item.action == #selector(toggleFavouritesBar(_:)) {
            item.title = Prefs.bool(Prefs.showBookmarkBar) ? "Hide Favourites Bar" : "Show Favourites Bar"
        }
        return true
    }
    @objc func toggleAlwaysShowTabBar(_ sender: Any?) {
        UserDefaults.standard.set(!Prefs.bool(Prefs.alwaysShowTabBar), forKey: Prefs.alwaysShowTabBar)
    }
    @objc func toggleFavouritesBar(_ sender: Any?) {
        UserDefaults.standard.set(!Prefs.bool(Prefs.showBookmarkBar), forKey: Prefs.showBookmarkBar)
    }
    @objc func showAllHistory(_ sender: Any?) { LibraryWindow.show(.history) }
    /// History › Clear History…: the Library's History with its Clear sheet open.
    @objc func clearHistory(_ sender: Any?) {
        LibraryWindow.show(.history)
        LibraryWindow.model.clearingHistory = true
    }
    /// Window › Merge All Windows: every tab of the other windows (same kind: private with
    /// private, same profile) moves into the front one.
    @objc func mergeAllWindows(_ sender: Any?) {
        guard let front = frontWindow else { return }
        for other in windows where other !== front && other.isPrivate == front.isPrivate && other.space.id == front.space.id {
            // In their order, after the tab you're on; pinned tabs are already in every window.
            var after = front.tabs.selectedID
            for url in other.unpinnedTabURLs { after = front.openTab(url, select: false, after: after) }
            other.window?.close()
        }
    }
    @objc func showAllBookmarks(_ sender: Any?) { LibraryWindow.show(.favourites) }
    /// A new window is in the front window's profile (Personal when Profiles is off).
    @objc func newWindow(_ sender: Any?) {
        let profile = Prefs.bool(Prefs.profilesEnabled) ? (frontWindow?.space.id ?? Profiles.personalID) : Profiles.personalID
        openWindow([BrowserWindowController.newPage(Prefs.newWindowPage)], profile: profile)
    }
    @objc func newPrivateWindow(_ sender: Any?) { openWindow([nil], isPrivate: true) }
    /// ⌘T from a window that isn't a browser window (Settings, the Library): the tab opens in the
    /// frontmost browser window, which comes forward, as in Safari. With none open, a new window.
    @objc func newTab(_ sender: Any?) {
        guard let front = frontmost(where: { _ in true }) else { newWindow(sender); return }
        front.newTab(sender)
    }
    /// File › New Window in Profile, and the profile button's menu.
    @objc func newProfileWindow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        openWindow([BrowserWindowController.newPage(Prefs.newWindowPage)], profile: id)
    }
    @objc func manageProfiles(_ sender: Any?) { SettingsWindow.show(.profiles) }

    /// A profile is being deleted: its windows close first (WebKit can only remove a data store
    /// no page is using), then its files and website data go.
    func deleteProfile(_ id: UUID) {
        guard id != Profiles.personalID else { return }
        for controller in windows where controller.space.id == id { controller.window?.close() }
        Profiles.remove(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { ProfileSpace.erase(id) }
    }

    /// `isPrivate`: a Private Browsing window. Windows a private page opens are private too.
    @discardableResult
    func openWindow(_ urls: [URL?], inFront: Bool = true, isPrivate: Bool = false, profile: UUID = Profiles.personalID) -> BrowserWindowController {
        let controller = BrowserWindowController(open: urls, isPrivate: isPrivate, profile: profile)
        // Windows a page opens stay in its profile (and private, if it is).
        controller.onNewWindow = { [weak self] url, front in self?.openWindow([url], inFront: front, isPrivate: isPrivate, profile: profile) }
        controller.onWindowFromPage = { [weak self] configuration in
            self?.openWindow([], isPrivate: isPrivate, profile: profile).openTabFromPage(configuration: configuration) ?? WKWebView()
        }
        controller.onClose = { [weak self] closed in self?.windows.removeAll { $0 === closed } }
        windows.append(controller)
        if inFront { controller.showWindow(nil) } else { controller.window?.orderBack(nil) }
        return controller
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindow.show() }

    @objc func checkForUpdates(_ sender: Any?) {
        SettingsWindow.show(.updates)
        Task { await Updater.shared.check(userInitiated: true) }
    }

    #if UFOLIO_TESTS
    private var glideMeter: GlideMeter?

    /// For scripts/measure-scroll.sh: loads the page in a visible window, scrolls it smoothly
    /// down and back for 20 seconds (as a trackpad would, one step a frame), then quits.
    private func measureScroll(_ url: URL) {
        let controller = BrowserWindowController(open: [url])
        windows.append(controller)
        controller.showWindow(nil)
        NSApp.activate()
        let scroller = """
            (() => { let dir = 1; const step = () => {
              window.scrollBy(0, 8 * dir);
              if (window.scrollY + innerHeight >= document.body.scrollHeight - 2) dir = -1;
              if (window.scrollY <= 0) dir = 1;
              requestAnimationFrame(step); }; requestAnimationFrame(step); })();
            """
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            controller.selectedWebView?.evaluateJavaScript(scroller) { _, _ in }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 26) { NSApp.terminate(nil) }
    }
    #endif
}

/// Quitting is answered once: by whichever finishes first, the clearing or the time limit.
@MainActor private final class QuitReply { var sent = false }
