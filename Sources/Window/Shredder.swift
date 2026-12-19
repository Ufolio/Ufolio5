import AppKit
import WebKit

/// Shred: clears sites' cookies and website data (sign-ins, storage, caches), so they forget you.
/// One site at once from the Force Field popup, or every site but the ones you keep (History ›
/// Shred Site Data…), and automatically when Ufolio quits if you choose. History and bookmarks
/// stay; sites you keep are never shredded, except one at a time when you ask.
@MainActor
enum Shredder {
    // MARK: Sites you keep

    static var kept: Set<String> { KeptSites.all() }

    // MARK: Shredding

    /// One site's data, then its open pages load again, signed out.
    static func shred(site: String, then done: @escaping () -> Void = {}) {
        guard !site.isEmpty else { done(); return }
        letGoOfPagesLoadedAhead()
        ProfileSpace.forgetPermissions(site: site)   // Shred All keeps them: they're your choices, not a site's data
        for window in AppDelegate.shared?.allWindows ?? [] where window.isPrivate { _ = window.permissionStore.forget(site: site) }
        remove(where: { $0 == site }) {
            for window in AppDelegate.shared?.allWindows ?? [] {
                for webView in window.container.webViews.values
                where webView.url?.host.map({ Domains.site($0) == site }) == true {
                    webView.reload()
                }
            }
            done()
        }
    }

    /// Every site's data except the sites you keep; with `closeTabs`, each window starts again
    /// with one new tab.
    static func shredAll(closeTabs: Bool, then done: @escaping () -> Void = {}) {
        letGoOfPagesLoadedAhead()
        let keep = kept
        if closeTabs { AppDelegate.shared?.allWindows.forEach { $0.closeAllTabsForShred() } }
        remove(where: { !keep.contains($0) }, then: done)
    }

    private static func letGoOfPagesLoadedAhead() {
        AppDelegate.shared?.allWindows.forEach { $0.headStart.discard() }
        CacheWarmer.stop()
    }

    /// Removes the data records of the sites `matches` picks (by site: example.com), in every
    /// profile's website data: shredding a site means every profile forgets it.
    static func remove(where matches: @escaping (String) -> Bool, then done: @escaping () -> Void) {
        remove(where: matches, reporting: { _ in done() })
    }

    /// The same, saying whether there was anything to remove (a site forgotten with nothing
    /// stored needn't be announced).
    /// `includingPrivate` false: Private windows' data is left alone (Forget on Close, for a site
    /// whose tab closed elsewhere, signed you out of it in a Private window still open).
    static func remove(where matches: @escaping (String) -> Bool, includingPrivate: Bool = true, reporting done: @escaping (Bool) -> Void) {
        PagePool.letGo()   // a page of it kept ready would still be signed in
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let group = DispatchGroup()
        var found = false   // the stores answer on the main thread
        // Private windows' own data too: shredding a site there left you signed in to it.
        var stores = ProfileSpace.allDataStores()
        for window in AppDelegate.shared?.allWindows ?? [] where includingPrivate && window.isPrivate
            && !stores.contains(where: { $0 === window.websiteData }) { stores.append(window.websiteData) }
        for store in stores {
            group.enter()
            store.fetchDataRecords(ofTypes: types) { records in
                let picked = records.filter { matches(Domains.site($0.displayName)) }
                guard !picked.isEmpty else { group.leave(); return }
                found = true
                store.removeData(ofTypes: types, for: picked) { group.leave() }
            }
        }
        group.notify(queue: .main) { done(found) }
    }

    // MARK: History › Shred Site Data…

    static func confirmShredAll(in window: NSWindow?) {
        let alert = UfolioAlert()
        alert.symbol = "flame.fill"
        alert.messageText = "Shred site data?"
        let keptCount = kept.count
        alert.informativeText = "Clears cookies and website data, so every site signs you out and forgets you. "
            + (keptCount == 0 ? "" : "The \(keptCount) \(keptCount == 1 ? "site" : "sites") you keep aren’t touched. ")
            + "History and bookmarks stay."
        alert.addButton(withTitle: "Shred")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let close = NSButton(checkboxWithTitle: "Also close all tabs", target: nil, action: nil)
        close.state = .on
        alert.accessoryView = close
        let run: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            shredAll(closeTabs: close.state == .on) { ShredZap.play(in: window ?? NSApp.keyWindow) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: run) } else { run(alert.runModal()) }
    }
}
