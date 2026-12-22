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
    /// The front non-private window of one profile.
    func frontNormalWindow(in profile: UUID) -> BrowserWindowController? {
        frontmost { !$0.isPrivate && $0.space.id == profile } ?? windows.last { !$0.isPrivate && $0.space.id == profile }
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
        // Another Ufolio is already open: this copy hands its links to it and quits (two copies
        // would write over each other's history, session and settings). Nothing else starts here.
        if let other = Self.findOtherCopy() { otherCopy = other; return }
        prepareLaunch()
    }

    /// Before anything opens: links that launch Ufolio arrive before didFinishLaunching.
    private func prepareLaunch() {
        Prefs.register()
        Rollback.checkAtLaunch()   // before any window: if this version failed to start twice, offer the previous one
        ContentBlocker.shared.prepare()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let other = otherCopy { handOver(to: other); return }
        finishLaunch()
    }

    private func finishLaunch() {
        AppAppearance.start()   // Settings › Appearance: System, Light or Dark
        ProfileSpace.removeOrphanedStores()
        BrowserWindow.opened = Date()
        HaGeZi.retireHushlist()
        RemoteRules.shared.startUpdates()   // Force Field's rules pack, as saved
        UBlockOrigin.shared.load()   // uBlock Origin's scriptlets, as last downloaded
        UpdateCenter.shared.start()   // and everything kept up to date from here (see UpdateCenter)
        NSApp.mainMenu = MainMenu.make()
        #if UFOLIO_TESTS
        if let i = CommandLine.arguments.firstIndex(of: "--measure-scroll"), i + 1 < CommandLine.arguments.count,
           let url = URL(string: CommandLine.arguments[i + 1]) {
            measureScroll(url, outPath: i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : nil)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--measure-glide"), i + 1 < CommandLine.arguments.count,
           let url = URL(string: CommandLine.arguments[i + 1]) {
            let meter = GlideMeter(url: url, outPath: i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : nil)
            glideMeter = meter
            meter.start()
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--stress"), i + 1 < CommandLine.arguments.count,
           let list = try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8) {
            let urls = list.split(whereSeparator: \.isNewline).compactMap { URL(string: String($0)) }
            let meter = StressMeter(urls: urls, outPath: i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : nil)
            stressMeter = meter
            meter.start()
            return
        }
        #endif
        watchMemory()
        AutoOptimiser.shared.start()   // keeps Ufolio in good condition while you browse
        watchLeaving()
        _ = HistoryStore.shared           // read in the background now, ready for Sync and suggestions
        // The Privacy Report's 30 days are read off the main thread now, not on the first page load.
        DispatchQueue.global(qos: .utility).async { _ = PrivacyLog.shared }
        ForgetOnClose.start()   // sites left open at the last quit are cleared first
        BusyPageWatch.start()
        // The windows wait for it too: opened first, their pages loaded with the cookies it was clearing.
        var shredding = true, whenShredded: (() -> Void)?
        finishShredFromLastQuit { shredding = false; whenShredded?(); whenShredded = nil }
        UfolioSync.shared.start()
        Updater.shared.start()
        UpdateGate.shared.start()
        Announcements.start()   // PushQuick's messages, each shown once
        ExtensionEvents.launch()
        ArrivalSoundPlayer.playAtLaunch()   // the arrival sound (Settings › Appearance)
        AutofillCenter.launch()   // Passwords & AutoFill: the vault read ahead, in the background
        Lookalike.prepare()   // look-alike warnings: the sites you use, worked out before the first page
        // The windows open once Force Field's lists are in place (a few milliseconds; at most a second), so the
        // pages they restore are protected from their very first request.
        // Launch counts as finished only then: until the windows are back, the session isn't saved (switching to
        // another app meanwhile would save an empty one over yours) and links opened meanwhile wait their turn.
        ContentBlocker.shared.whenReady { [self] in
            let open = { [self] in
                // The first time Ufolio opens: the setup guide alone, and the window once it's done.
                if SetupGuide.isNeeded { SetupGuide.showAlone { [self] in openFirstWindows() } } else { openFirstWindows() }
            }
            if shredding { whenShredded = open } else { open() }
        }
        keepSessionSaved()
        CacheWarmer.warmAtLaunch()   // Head Start: Favourites and most-visited sites into the cache
    }

    private func openFirstWindows() {
        launched = true
        let restored = restoreLastSession()
        if !pendingURLs.isEmpty { application(NSApp, open: pendingURLs); pendingURLs = [] } else if !restored { newWindow(nil) }
        DueClock.shared.start()   // Boomerangs on their way back, and reminders
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard otherCopy == nil, launched else { return false }   // still opening: its windows are on their way
        // No browser window on screen but one in the Dock: that one comes back (the last opened).
        let onScreen = windows.contains { $0.window?.isVisible == true && $0.window?.isMiniaturized == false }
        if !onScreen, let minimised = windows.last(where: { $0.window?.isMiniaturized == true }) {
            minimised.window?.deminiaturize(nil)
            return false
        }
        // Only Settings or the Library open counts as none: a browser window opens.
        if windows.isEmpty { newWindow(nil) }
        return true
    }

    // MARK: One copy at a time

    /// Another Ufolio already open (same bundle ID, so test copies are never counted), if any.
    /// One that has already quit doesn't count: the updater and Rollback reopen Ufolio only after
    /// the old copy has gone.
    private var otherCopy: NSRunningApplication?
    private var handOverTicks = 0

    private static func findOtherCopy() -> NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        // Only a copy that started before this one (the lower process number if at the same moment): two copies opened
        // together each found the other, both handed their links over and both quit, leaving no Ufolio open at all.
        let mine = NSRunningApplication.current.launchDate ?? Date()
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { other in
                guard other.processIdentifier != me, !other.isTerminated else { return false }
                let theirs = other.launchDate ?? .distantPast
                return theirs < mine || (theirs == mine && other.processIdentifier < me)
            }
    }

    /// Waits a second, gathering the links this copy was opened with. If the other copy quits
    /// meanwhile (it was quitting as this one opened), this one carries on as usual; otherwise
    /// the links go to the other copy, it comes forward and this one quits.
    private func handOver(to other: NSRunningApplication) {
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.handOverTicks += 1
                if other.isTerminated || (kill(other.processIdentifier, 0) != 0 && errno == ESRCH) {
                    timer.invalidate()
                    self.otherCopy = nil
                    self.prepareLaunch()
                    self.finishLaunch()
                    return
                }
                guard self.handOverTicks >= 10 else { return }
                timer.invalidate()
                let urls = self.pendingURLs
                self.pendingURLs = []
                other.activate(from: .current, options: [])
                guard !urls.isEmpty, let app = other.bundleURL else { NSApp.terminate(nil); return }
                NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    if let error { NSLog("Ufolio: couldn't pass links to the Ufolio already open: \(error)") }
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                }
            }
        }
    }

    /// Links opened from other apps (and `open -a Ufolio url`) open in a new tab of the front
    /// normal window (a private window is left alone, as in Safari).
    func application(_ application: NSApplication, open urls: [URL]) {
        // Opened once launch has finished (or, in a second copy, handed to the first: none are
        // taken once that's done, so a link can never come back to this copy and go round).
        guard launched else { if otherCopy == nil || handOverTicks < 10 { pendingURLs += urls }; return }
        let now = Date()
        var rest = urls[...]
        var burst: LinkBurst?
        let front: BrowserWindowController
        if let open = frontNormalWindow {
            front = open
            burst = linkBurst.flatMap { $0.window === front && now.timeIntervalSince($0.at) < TabSleepPolicy.burstWindow ? $0 : nil }
        } else {
            // No window to open them in: one opens with the first, and the rest go in behind it as below. Every link
            // was given to the new window, which loaded them all at once (a hundred links, a hundred pages loading).
            guard let first = rest.popFirst() else { return }
            front = openWindow([first])
            if let shown = front.tabs.selectedID { burst = LinkBurst(window: front, last: shown, behind: 0, at: now) }
        }
        defer { bringForward(front) }
        // Several links at once (from Finder, or another app; macOS often hands them over one by
        // one, a moment apart): the first is shown, the rest go in behind it in their order, the
        // next few loading ready and the others waiting asleep until you get to them.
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

    /// A link never opens in a window you can't see: it comes out of the Dock and forward.
    private func bringForward(_ controller: BrowserWindowController) {
        guard let window = controller.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Links arriving together: the window, the last tab opened, how many are behind the one shown.
    private struct LinkBurst {
        weak var window: BrowserWindowController?
        var last: TabID
        var behind: Int
        var at: Date
    }
    private var linkBurst: LinkBurst?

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
        // Restarted to update: your windows come back whatever Ufolio opens with (the restart wasn't your quit,
        // and opening with a new window lost every tab you had open).
        let afterUpdate = UserDefaults.standard.bool(forKey: Updater.restoreOnceKey)
        UserDefaults.standard.removeObject(forKey: Updater.restoreOnceKey)
        guard case .found(let session) = read, !session.windows.isEmpty else { return false }
        guard Prefs.string(Prefs.opensWith) == "lastSession" || afterUpdate, !Prefs.bool(Prefs.autoShredOnQuit) else {
            // History › Reopen All Windows from Last Session (not when quitting shreds what you did).
            if !Prefs.bool(Prefs.autoShredOnQuit) { MenuFiller.shared.lastSession = session }
            return false
        }
        savedSession = session
        // A window of a profile that's gone comes back in Personal (as Reopen All Windows does): it made
        // the deleted profile's folders and website data afresh.
        let profiles = Set(Profiles.all().map(\.id))
        for saved in session.windows {
            let profile = Prefs.bool(Prefs.profilesEnabled) && profiles.contains(saved.profile) ? saved.profile : Profiles.personalID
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

    func saveSession(waiting: Bool = false) {
        guard launched else { return }
        if Prefs.bool(Prefs.autoShredOnQuit) {
            if savedSession != nil || FileManager.default.fileExists(atPath: SavedSession.file.path) {
                SavedSession.erase(waiting: waiting)
                savedSession = nil
            }
            return
        }
        guard !sessionUnreadable else { return }
        // Back to front: restored one after another, the last opened is in front, so the window you were using
        // comes back in front (it was the newest one, whichever you'd used last).
        let depth = Dictionary(NSApp.orderedWindows.enumerated().map { (ObjectIdentifier($0.element), $0.offset) }, uniquingKeysWith: { a, _ in a })
        let ordered = windows.sorted { a, b in
            (a.window.flatMap { depth[ObjectIdentifier($0)] } ?? Int.max) > (b.window.flatMap { depth[ObjectIdentifier($0)] } ?? Int.max)
        }
        let session = SavedSession(windows: ordered.compactMap(\.savedWindow))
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
            MainActor.assumeIsolated {
                guard let self else { return }
                self.windows.filter { $0.window?.isMiniaturized == false }.forEach { $0.appReturned() }
                if !self.windows.isEmpty { SpareWindow.appReturned() }
            }
        }
        center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.windows.first { $0.window === note.object as? NSWindow }?.appReturned() }
        }
    }

    /// Settings › Performance › Clear page cache when Ufolio quits (sign-ins and cookies stay).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The window in front is the size Ufolio opens at next time.
        (windows.first { $0.window?.isMainWindow == true } ?? windows.last)?.rememberSize()
        // A second copy handing over to the one already open: it read nothing and saves nothing,
        // or it would write over the other copy's history and session.
        guard otherCopy == nil else { return .terminateNow }
        // Downloads under way would stop, so ask first, as Safari does (not for Restart to Update,
        // which you've just asked for). Before anything is saved, shredded or cleared.
        let downloading = DownloadCenter.shared.items.filter { $0.state == .running }.count
        if downloading > 0, !Updater.shared.isRestartingToUpdate {
            let alert = UfolioAlert()
            alert.messageText = "Are you sure you want to quit Ufolio?"
            alert.informativeText = downloading == 1 ? "1 download is in progress. Quitting will stop it."
                : "\(downloading) downloads are in progress. Quitting will stop them."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        Rollback.launchSucceeded()   // quitting normally isn't a failed launch
        ProfileSpace.saveAll()   // every profile's history, bookmarks and closed tabs, Personal's included
        saveSession(waiting: true)
        PrivacyLog.shared.saveNow(waiting: true)
        Boomerang.shared.flush()   // a tab just back, or a reminder just seen to: its write lost, it came round again
        Reminders.shared.flush()
        BlockStats.shared.save()   // its counts save every 30 s; quitting would lose the rest
        PendingWrites.wait(seconds: 5)   // a page just saved (Save As, Export as PDF) still being written: it was lost
        let shred = Prefs.bool(Prefs.autoShredOnQuit), clearCache = Prefs.bool(Prefs.clearCacheOnQuit)
        guard shred || clearCache else { return .terminateNow }
        let once = QuitReply()
        let finish: @MainActor @Sendable () -> Void = { if !once.sent { once.sent = true; NSApp.reply(toApplicationShouldTerminate: true) } }
        // Never held up for long: quitting goes ahead after 4 seconds whatever is left. A run loop timer, not the main
        // queue: told to quit from inside a main-queue block (Restart to Update from a task, say), the main queue can't
        // run anything until that block ends, and it waits on the quit. The backstop (and the clearing's replies) never
        // came, and Ufolio hung, never quitting (found by the stress test, 19 December 2026).
        let backstop = Timer(timeInterval: 4, repeats: false) { _ in MainActor.assumeIsolated { finish() } }
        RunLoop.main.add(backstop, forMode: .common)
        // The page cache only once it's over 1 GB, and only the cache (never sign-ins, cookies,
        // passwords or AutoFill), from every profile. Measured off the main thread.
        let clearCacheThenFinish = {
            guard clearCache else { finish(); return }
            DispatchQueue.global(qos: .userInitiated).async {
                let over = PageCache.needsClearing(bytes: PageCache.size(of: PageCache.folders))
                DispatchQueue.main.async {
                    guard over else { finish(); return }
                    let stores = ProfileSpace.allDataStores()
                    guard !stores.isEmpty else { finish(); return }
                    var left = stores.count
                    for store in stores {
                        store.removeData(ofTypes: PageCache.types, modifiedSince: .distantPast) {
                            left -= 1
                            if left == 0 { finish() }
                        }
                    }
                }
            }
        }
        // Auto-shred: every site's data but the sites you keep. Marked as unfinished until it's
        // done: if the time limit cuts it short, the next launch finishes it.
        if shred {
            UserDefaults.standard.set(true, forKey: Self.shredPendingKey)
            UserDefaults.standard.synchronize()
            Self.shredAllButKept {
                UserDefaults.standard.removeObject(forKey: Self.shredPendingKey)
                UserDefaults.standard.synchronize()
                clearCacheThenFinish()
            }
        } else { clearCacheThenFinish() }
        return .terminateLater
    }

    /// Set while Shred on Quit runs; still set at launch means quitting didn't let it finish.
    private static let shredPendingKey = "shred.pending"

    private static func shredAllButKept(then done: @escaping () -> Void) {
        let keep = Shredder.kept
        Shredder.remove(where: { !Shredder.isKept($0, keep) }, then: done)
    }

    /// At launch, before any window opens: what Shred on Quit didn't get to (as at quit, the
    /// sites you keep stay).
    /// `done` runs once it has finished (at once if there's nothing to do; after ten seconds at most, so
    /// the windows always open).
    private func finishShredFromLastQuit(then done: @escaping () -> Void) {
        guard UserDefaults.standard.bool(forKey: Self.shredPendingKey) else { done(); return }
        var finished = false
        let finish = { if !finished { finished = true; done() } }
        Self.shredAllButKept { UserDefaults.standard.removeObject(forKey: Self.shredPendingKey); finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { finish() }
    }

    /// Short of memory: every window keeps only its last few tabs awake.
    private func watchMemory() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                let critical = source.data.contains(.critical)
                self?.windows.forEach { $0.memoryPressure(critical: critical) }
                SpareWindow.letGo()
                PagePool.letGo()
                LibraryWindow.letGoClosed()
                // Critical: WebKit's in-memory cache of images and files goes too (pages reload them from disk).
                // Every open window's store, not only Personal's: other profiles' and private windows' caches stayed put.
                if critical {
                    var stores: [WKWebsiteDataStore] = [.default()]
                    for window in self?.allWindows ?? [] where !stores.contains(where: { $0 === window.websiteData }) { stores.append(window.websiteData) }
                    for store in stores { store.removeData(ofTypes: [WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast) {} }
                }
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
        guard total > limit else {
            if MemoryLimit.isNear(total: total, limit: limit), Prefs.bool(Prefs.freeMemoryAutomatically) {
                windows.forEach { $0.lightSleepIdleTabs(after: MemoryLimit.earlyLightSleep) }
            }
            return
        }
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
        // Greyed with no other window of the same kind to merge, as Safari does (it did nothing).
        if item.action == #selector(mergeAllWindows(_:)) {
            guard let front = frontWindow else { return false }
            return windows.contains { $0 !== front && $0.isPrivate == front.isPrivate && $0.space.id == front.space.id }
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
        LibraryWindow.show(.history).clearingHistory = true
    }
    /// Window › Merge All Windows: every tab of the other windows (same kind: private with
    /// private, same profile) moves into the front one.
    @objc func mergeAllWindows(_ sender: Any?) {
        guard let front = frontWindow else { return }
        for other in windows where other !== front && other.isPrivate == front.isPrivate && other.space.id == front.space.id {
            // In their order, after the tab you're on; pinned tabs are already in every window.
            var after = front.tabs.selectedID
            // Each keeps its Orbit and title (they all landed in the Orbit in front, untitled).
            for state in other.tabs.tabs where state.pinnedPage == nil && state.id != other.tabs.glance?.tab {
                guard let url = other.webView(for: state.id)?.url ?? state.url else { continue }
                // A sleeping tab stays asleep: merging used to load every one of them at once.
                let id = front.openTab(url, select: false, after: after, asleep: other.webView(for: state.id) == nil,
                                       history: other.history(of: state.id))   // Back and Forward come too (given after, the page loaded twice)
                if other.mutedTabs.contains(state.id) { front.toggleMute(id) }   // still muted (it played aloud)
                // When it was last seen too, and how far down a sleeping one was: each counted as just seen, and woke at the top.
                // Its title as the tab had it: the page's own is empty while it wakes, and an error page's is the error.
                // An awake one counts as seen now: it's loaded again here, so what kept it open (music, a call) has stopped, and
                // Automatically close tabs took it a minute later.
                let seen = other.tabs.isOnScreen(state.id) || other.webView(for: state.id) != nil ? Date() : state.lastSelected
                front.tabs.update(id) {
                    $0.orbit = state.orbit
                    $0.lastSelected = seen
                    if state.isSuspended { $0.scrollY = state.scrollY }
                    if !state.title.isEmpty { $0.title = state.title }
                }
                after = id
            }
            front.reloadTabBar()   // the last one in kept its old place and no title
            front.refreshOrbitUI()
            other.mergedAway = true   // not offered by Reopen Last Closed Window: its tabs are all still open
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
        Boomerang.shared.forget(profile: id)   // its pages stayed listed, and came back in Personal
        MenuFiller.shared.forgetWindows(of: id)   // after closing: each closed window was just listed
        LibraryWindow.forget(profile: id)   // its History & Bookmarks window stayed open, listing what was being deleted
        Profiles.remove(id)
        ProfileSpace.deleting.insert(id)   // quitting before it's erased takes its files too
        PagePool.letGo()   // WebKit can't remove website data a kept page process is using
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { ProfileSpace.erase(id) }
    }

    /// `isPrivate`: a Private Browsing window. Windows a private page opens are private too.
    @discardableResult
    func openWindow(_ urls: [URL?], inFront: Bool = true, isPrivate: Bool = false, profile: UUID = Profiles.personalID,
                    privateStore: WKWebsiteDataStore? = nil) -> BrowserWindowController {
        let spare = !isPrivate && profile == Profiles.personalID && privateStore == nil ? SpareWindow.take() : nil
        let controller = spare ?? BrowserWindowController(open: urls, isPrivate: isPrivate, profile: profile, privateStore: privateStore)
        spare?.begin(urls)
        // Windows a page opens stay in its profile (and private, if it is). A private one keeps its opener's private
        // session: a sign-in pop-up's window used to get a store of its own, so ⌘T there, or the tab moved back, was
        // signed out.
        let shared = isPrivate ? controller.websiteData : nil
        controller.onNewWindow = { [weak self] url, front in
            self?.openWindow([url], inFront: front, isPrivate: isPrivate, profile: profile, privateStore: shared)
        }
        controller.onWindowFromPage = { [weak self] configuration in
            self?.openWindow([], isPrivate: isPrivate, profile: profile, privateStore: shared).openTabFromPage(configuration: configuration) ?? WKWebView()
        }
        controller.onClose = { [weak self] closed in
            guard let self else { return }
            self.windows.removeAll { $0 === closed }
            // The last private window closed: what was chosen in them (Force Field off for a site,
            // its settings, companies allowed, look-alikes visited) goes with them, as promised.
            // Nothing called these, so those choices lasted until quit, in normal windows too.
            if closed.isPrivate, !self.windows.contains(where: \.isPrivate) {
                ContentBlocker.shared.stealthEnded()
                ShieldSettings.shared.stealthEnded()
                Lookalike.stealthEnded()
                BrowserWindowController.privateZooms = [:]
            }
        }
        windows.append(controller)
        if inFront { controller.showWindow(nil) } else { controller.window?.orderBack(nil) }
        SpareWindow.prepareWhenIdle()
        return controller
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindow.show() }

    @objc func checkForUpdates(_ sender: Any?) {
        SettingsWindow.show(.updates)
        Task { await Updater.shared.check(userInitiated: true) }
    }

    #if UFOLIO_TESTS
    private var glideMeter: GlideMeter?
    private var stressMeter: StressMeter?

    /// For scripts/measure-scroll.sh: loads the page in a visible 1200 × 800 window and scrolls it for 20 seconds with
    /// trackpad scroll events (so WebKit scrolls it as it would under your fingers, off the page's main thread), down
    /// and back, while the page counts its own frames. Writes "frames dropped worst" to `outPath`, then quits.
    private func measureScroll(_ url: URL, outPath: String?) {
        let controller = BrowserWindowController(open: [url])
        windows.append(controller)
        controller.showWindow(nil)
        controller.window?.setFrame(NSRect(x: 80, y: 80, width: 1200, height: 800), display: true)
        NSApp.activate()
        scrollDriver = ScrollDriver(controller: controller, outPath: outPath)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.scrollDriver?.start() }
    }
    private var scrollDriver: ScrollDriver?
    #endif
}

/// Quitting is answered once: by whichever finishes first, the clearing or the time limit.
@MainActor private final class QuitReply { var sent = false }
