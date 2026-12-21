import AppKit
import WebKit
import Combine

/// "Forget this site when it's closed": a while after a site's last tab closes (or moves on to
/// another site), its cookies and website data are cleared, so you're signed out next time. On for
/// every site from Settings › Force Field, or for single sites from the Force Field popup. History,
/// bookmarks and passwords aren't touched. (From Ufolio2; v5 had the switch but not this.)
///
/// It waits (Settings › Force Field, 10 minutes unless chosen), so closing a tab by mistake, or
/// coming back to a site a moment later, doesn't sign you out. Sites you keep are never cleared,
/// nor are the sign-in sites (Google, Apple, Microsoft…) that keep them signed in (ForgetPolicy).
@MainActor
enum ForgetOnClose {
    /// The sites open at the last look.
    private static var lastOpen: Set<String> = []
    private static var pending: DispatchWorkItem?
    /// Clears planned for closed sites, by site, each waiting for its time.
    private static var waiting: [String: DispatchWorkItem] = [:]
    /// Clears owed for the next launch: sites still open when Ufolio quit (they count as closed),
    /// and clears that were still waiting. Kept up to date as clears are planned, so a crash
    /// doesn't lose them either.
    private static let quitKey = "forgetOnClose.atQuit"
    /// Last run's clears, still under way: written down with the clears waiting. A tab closed meanwhile wrote down only
    /// its own (and quitting only what was open or waiting), so a clear owed from last time that hadn't finished was
    /// forgotten, the site left signed in for good.
    private static var clearing: Set<String> = []

    /// At launch, before any page loads: clears the sites owed from the last run, then watches
    /// for Ufolio quitting.
    static func start() {
        watchTurningOn()
        if let left = UserDefaults.standard.stringArray(forKey: quitKey) {
            // Asked again: a site kept since (from another Mac, by Sync) stays.
            // Quietly: they were owed from last time, and a notice as Ufolio opens would be news of nothing you just did.
            // Each is crossed off once it's cleared: all were as Ufolio opened, so quitting or a crash meanwhile left
            // them uncleared and forgotten about.
            let owed = left.filter { shouldForget($0) && mayClear($0) }
            clearing = Set(owed)
            saveOwed()
            for site in owed {
                clear(site, announce: false) {
                    clearing.remove(site)
                    saveOwed()
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                // Sites still open come back with the session next time, so they aren't closed:
                // clearing them at launch would sign you out of the tabs being restored. They're
                // owed only when the session won't be reopened. Restart to Update reopens it whatever Ufolio opens
                // with (see restoreLastSession): every open tab of a site to forget came back signed out.
                let reopens = (Prefs.string(Prefs.opensWith) == "lastSession" || UserDefaults.standard.bool(forKey: Updater.restoreOnceKey))
                    && !Prefs.bool(Prefs.autoShredOnQuit)
                // Tabs closed or opened in the last two seconds too (check() hasn't looked yet): a site closed just before
                // quitting was never forgotten, and one you'd just gone back to came back with the session signed out.
                let open = openSites()
                let closed = Set(waiting.keys).union(lastOpen).subtracting(open).union(clearing)
                let owed = ForgetPolicy.owedAtQuit(open: reopens ? [] : open, waiting: closed) { shouldForget($0) && mayClear($0) }
                if owed.isEmpty { UserDefaults.standard.removeObject(forKey: quitKey) } else { UserDefaults.standard.set(owed, forKey: quitKey) }
            }
        }
    }

    /// A tab or window closed, or a page moved to another site: looks again once things settle
    /// (a page passing through a sign-in site and back mustn't lose its sign-in on the way).
    static func noteChange() {
        // Not on anywhere (the usual case): nothing to look at on every page you open, and any
        // clear still waiting from before it was turned off is called off.
        guard inUse else { lastOpen = []; callOffAll(); return }
        lastOpen.formUnion(openSites())   // a site opened and closed within the pause still counts
        pending?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { check() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private static func check() {
        let now = openSites()
        let changes = ForgetPolicy.changes(wasOpen: lastOpen, open: now, waiting: Set(waiting.keys)) { shouldForget($0) && mayClear($0) }
        lastOpen = now
        for site in changes.callOff { waiting.removeValue(forKey: site)?.cancel() }   // you went back to it
        for site in changes.plan { plan(site) }
        if !changes.plan.isEmpty || !changes.callOff.isEmpty { saveOwed() }
    }

    /// The site's clear, after the chosen wait. "When Ufolio quits" plans nothing to run now: the
    /// site is only written down, and cleared at the next launch.
    private static func plan(_ site: String) {
        switch ForgetPolicy.when(Prefs.double(Prefs.forgetAfter)) {
        case .atQuit:
            waiting[site] = DispatchWorkItem {}   // never run; it's here to be owed at quit
        case .after(let seconds):
            let work = DispatchWorkItem {
                MainActor.assumeIsolated {
                    waiting[site] = nil
                    // Asked again at the time: the site may have been opened, kept or let off since.
                    guard !openSites().contains(site), shouldForget(site), mayClear(site) else { saveOwed(); return }
                    // Crossed off once it's cleared, as at launch: quitting meanwhile left it uncleared and forgotten about.
                    clearing.insert(site)
                    saveOwed()
                    clear(site) { clearing.remove(site); saveOwed() }
                }
            }
            waiting[site] = work
            // By the clock on the wall: the Mac asleep overnight left you signed in for the whole wait after waking.
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + seconds, execute: work)
        }
    }

    private static func callOffAll() {
        guard !waiting.isEmpty else { return }
        waiting.values.forEach { $0.cancel() }
        waiting = [:]
        saveOwed()
    }

    /// The clears waiting, written down for the next launch in case Ufolio doesn't get to them.
    private static func saveOwed() {
        let owed = Set(waiting.keys).union(clearing)
        if owed.isEmpty { UserDefaults.standard.removeObject(forKey: quitKey) } else { UserDefaults.standard.set(owed.sorted(), forKey: quitKey) }
    }

    /// Every site open in a window, sleeping tabs included. Private windows are left out: their
    /// data goes with them anyway, and their sites must never be written down (as at quit).
    private static func openSites() -> Set<String> {
        var result: Set<String> = []
        for window in AppDelegate.shared?.allWindows ?? [] where !window.isPrivate {
            for tab in window.tabs.tabs {
                guard let url = tab.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host else { continue }
                let site = Domains.site(host)
                if !site.isEmpty { result.insert(site) }
            }
        }
        return result
    }

    /// Turned on (in Settings, or for a site from its own tab): what's open now is noted at once. Noted only at the next
    /// change, a site set to be forgotten from its own tab and then closed was missing from it, and never cleared. (Not
    /// noted on every page while it's off: that walked every tab of every window on each page load.)
    private static var wasInUse = false
    private static var watches: [NSObjectProtocol] = []
    private static var shieldWatch: Any?
    private static func watchTurningOn() {
        wasInUse = inUse
        let look = {
            // After the change is made (objectWillChange comes before it).
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let now = inUse
                    if now, !wasInUse { lastOpen.formUnion(openSites()) }
                    wasInUse = now
                }
            }
        }
        // Every write to settings anywhere says so: only the one switch is read (a bool) before anything more is looked at.
        var global = Prefs.bool(Prefs.forgetOnClose)
        watches.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let now = Prefs.bool(Prefs.forgetOnClose)
                guard now != global else { return }
                global = now
                look()
            }
        })
        shieldWatch = ShieldSettings.shared.objectWillChange.sink { _ in look() }
    }

    private static var inUse: Bool {
        Prefs.bool(Prefs.forgetOnClose) || ShieldSettings.shared.sites.values.contains { $0.forgetOnClose == "on" }
    }

    static func shouldForget(_ site: String) -> Bool { ShieldSettings.shared.effective(for: site).forgetOnClose }

    /// Never a site you keep, nor a sign-in site while you keep any (see ForgetPolicy).
    static func mayClear(_ site: String) -> Bool {
        ForgetPolicy.mayClear(site, kept: KeptSites.all(), chosenForSite: ShieldSettings.shared.overrides(for: site).forgetOnClose == "on")
    }

    /// The site's cookies and website data, and any page of it loaded ahead.
    /// `announce`: tell you once it's done, if there was anything to clear (SiteForgottenNotice).
    private static func clear(_ site: String, announce: Bool = true, done: (@MainActor () -> Void)? = nil) {
        AppDelegate.shared?.allWindows.forEach { $0.headStart.discard() }
        Shredder.remove(where: { $0 == site }, includingPrivate: false, reporting: { found in
            MainActor.assumeIsolated {
                if found && announce { SiteForgottenNotice.cleared(site) }
                done?()
            }
        })
    }
}
