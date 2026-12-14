import AppKit
import WebKit

/// "Forget this site when it's closed": once a site's last tab closes (or moves on to another
/// site), its cookies and website data are cleared, so you're signed out next time. On for every
/// site from Settings › Force Field, or for single sites from the Force Field popup. History,
/// bookmarks and passwords aren't touched. (From Ufolio2; v5 had the switch but not this.)
@MainActor
enum ForgetOnClose {
    /// The sites open at the last look.
    private static var lastOpen: Set<String> = []
    private static var pending: DispatchWorkItem?
    /// Sites still open when Ufolio quit: they count as closed, and are cleared at the next launch.
    private static let quitKey = "forgetOnClose.atQuit"

    /// At launch, before any page loads: clears the sites left open at the last quit, then
    /// watches for Ufolio quitting.
    static func start() {
        if let left = UserDefaults.standard.stringArray(forKey: quitKey) {
            UserDefaults.standard.removeObject(forKey: quitKey)
            left.forEach(clear)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let open = openSites().filter(shouldForget)
                if !open.isEmpty { UserDefaults.standard.set(open.sorted(), forKey: quitKey) }
            }
        }
    }

    /// A tab or window closed, or a page moved to another site: looks again once things settle
    /// (a page passing through a sign-in site and back mustn't lose its sign-in on the way).
    static func noteChange() {
        // Not on anywhere (the usual case): nothing to look at on every page you open.
        guard inUse else { lastOpen = []; return }
        lastOpen.formUnion(openSites())   // a site opened and closed within the pause still counts
        pending?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { check() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private static func check() {
        let now = openSites()
        let closed = lastOpen.subtracting(now)
        lastOpen = now
        for site in closed where shouldForget(site) { clear(site) }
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

    private static var inUse: Bool {
        Prefs.bool(Prefs.forgetOnClose) || ShieldSettings.shared.sites.values.contains { $0.forgetOnClose == "on" }
    }

    static func shouldForget(_ site: String) -> Bool { ShieldSettings.shared.effective(for: site).forgetOnClose }

    /// The site's cookies and website data, and any page of it loaded ahead.
    private static func clear(_ site: String) {
        AppDelegate.shared?.allWindows.forEach { $0.headStart.discard() }
        Shredder.remove(where: { $0 == site }) {}
    }
}
